import Foundation
import PulseKit

/// Live link between your own Da Barre devices (Supabase Realtime, a private broadcast channel per account).
/// Each device announces what it's playing; any device can control another (play/pause, next, previous, seek,
/// start a list there) or move playback across with the same queue and spot.
@MainActor @Observable
final class RemoteControl {
    static let shared = RemoteControl()

    struct Device: Identifiable, Equatable {
        var id: String
        var name: String
        var kind: String
        var title: String
        var artist: String
        var playing: Bool
        var position: Double
        var duration: Double
        var at: Double
        var fp: String?
        var next: [String]
        var source: String
        var seen: Date
        /// Where the song is now, counting time since the last update.
        var livePosition: Double { playing ? min(duration > 0 ? duration : .infinity, position + max(0, Date().timeIntervalSince1970 - at)) : position }
    }

    private(set) var devices: [Device] = []
    private(set) var connected = false
    /// Off switch (Settings › Account › Control from other devices).
    var enabled: Bool = !UserDefaults.standard.bool(forKey: "remote.off") {
        didSet { UserDefaults.standard.set(!enabled, forKey: "remote.off"); enabled ? connect() : close() }
    }

    @ObservationIgnored private var task: URLSessionWebSocketTask?
    @ObservationIgnored private var topic = ""
    @ObservationIgnored private var ref = 0
    @ObservationIgnored private var joinRef = ""
    @ObservationIgnored private var heartbeat: Task<Void, Never>?
    @ObservationIgnored private var retryDelay = 5.0
    @ObservationIgnored private var lastAnnounce = Date.distantPast
    private var services: AppServices { .shared }

    // MARK: Connection

    func connect() {
        guard task == nil, enabled, Account.shared.signedIn, CloudSync.shared.accountSync else { return }
        Task {
            guard let s = await Account.shared.liveSession(),
                  let base = Bundle.main.object(forInfoDictionaryKey: "DaBarreSupabaseURL") as? String,
                  let key = Bundle.main.object(forInfoDictionaryKey: "DaBarreSupabaseKey") as? String else { return }
            let ws = base.trimmingCharacters(in: CharacterSet(charactersIn: "/ ")).replacingOccurrences(of: "https://", with: "wss://")
            guard task == nil, let url = URL(string: "\(ws)/realtime/v1/websocket?apikey=\(key)&vsn=1.0.0") else { return }
            topic = "realtime:user:" + s.userID
            let t = URLSession.shared.webSocketTask(with: url)
            task = t
            t.resume()
            ref += 1; joinRef = String(ref)
            send(["topic": topic, "event": "phx_join", "ref": joinRef,
                  "payload": ["config": ["broadcast": ["self": false, "ack": false], "presence": ["key": ""], "postgres_changes": [], "private": true],
                              "access_token": s.access]])
            receive(t)
            heartbeat?.cancel()
            heartbeat = Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(25))
                    guard let self else { return }
                    self.send(["topic": "phoenix", "event": "heartbeat", "payload": [:], "ref": self.nextRef()])
                    if let s = await Account.shared.liveSession() { self.send(["topic": self.topic, "event": "access_token", "payload": ["access_token": s.access], "ref": self.nextRef()]) }
                    self.prune()
                    if self.services.player.isPlaying { self.announce(force: false) }
                }
            }
        }
    }

    func close() {
        if connected { broadcast("bye", ["device": CloudSync.shared.deviceID]) }
        heartbeat?.cancel(); heartbeat = nil
        task?.cancel(with: .goingAway, reason: nil); task = nil
        connected = false; devices = []
    }

    private func nextRef() -> String { ref += 1; return String(ref) }

    private func send(_ obj: [String: Any]) {
        guard let task, let d = try? JSONSerialization.data(withJSONObject: obj), let s = String(data: d, encoding: .utf8) else { return }
        task.send(.string(s)) { _ in }
    }

    private func broadcast(_ event: String, _ payload: [String: Any]) {
        guard connected else { return }
        send(["topic": topic, "event": "broadcast", "ref": nextRef(), "payload": ["type": "broadcast", "event": event, "payload": payload]])
    }

    private func receive(_ t: URLSessionWebSocketTask) {
        t.receive { [weak self] result in
            Task { @MainActor in
                guard let self, self.task === t else { return }
                switch result {
                case .failure:
                    self.task = nil; self.connected = false; self.heartbeat?.cancel()
                    // offline: wait longer each time instead of trying every 5 seconds all day
                    try? await Task.sleep(for: .seconds(self.retryDelay))
                    self.retryDelay = min(120, self.retryDelay * 2)
                    self.connect()
                case .success(let m):
                    if case .string(let s) = m, let d = s.data(using: .utf8),
                       let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any] { self.handle(j) }
                    self.receive(t)
                }
            }
        }
    }

    private func handle(_ m: [String: Any]) {
        let event = m["event"] as? String
        if event == "phx_reply", m["ref"] as? String == joinRef {
            connected = ((m["payload"] as? [String: Any])?["status"] as? String) == "ok"
            if connected { retryDelay = 5; announce(); broadcast("hello", ["device": CloudSync.shared.deviceID]) }
            return
        }
        guard event == "broadcast", let outer = m["payload"] as? [String: Any],
              let ev = outer["event"] as? String, let p = outer["payload"] as? [String: Any] else { return }
        let me = CloudSync.shared.deviceID
        switch ev {
        case "hello": announce()
        case "state":
            guard let id = p["device"] as? String, id != me else { return }
            let d = Device(id: id, name: p["deviceName"] as? String ?? "Device", kind: p["kind"] as? String ?? "",
                           title: p["title"] as? String ?? "", artist: p["artist"] as? String ?? "",
                           playing: p["playing"] as? Bool ?? false, position: num(p["position"]), duration: num(p["duration"]),
                           at: num(p["at"]), fp: p["fp"] as? String, next: p["next"] as? [String] ?? [], source: p["source"] as? String ?? "", seen: Date())
            if let i = devices.firstIndex(where: { $0.id == id }) { devices[i] = d } else { devices.append(d) }
        case "bye":
            devices.removeAll { $0.id == p["device"] as? String }
        case "cmd":
            guard p["to"] as? String == me else { return }
            run(p)
        default: break
        }
    }

    private func num(_ v: Any?) -> Double { (v as? Double) ?? (v as? NSNumber)?.doubleValue ?? 0 }

    private func prune() {
        devices.removeAll { Date().timeIntervalSince($0.seen) > 90 }
    }

    // MARK: Announce / commands

    /// Tell your other devices what's playing here (on track/play changes, and every ~15 s while playing).
    func announce(force: Bool = true) {
        guard connected else { return }
        if !force && Date().timeIntervalSince(lastAnnounce) < 15 { return }
        lastAnnounce = Date()
        broadcast("state", Account.nowPlayingState(services.player))
    }

    private func run(_ p: [String: Any]) {
        let player = services.player
        switch p["action"] as? String {
        case "toggle": player.togglePlayPause()
        case "play": player.play()
        case "pause": player.pause()
        case "next": player.next()
        case "prev": player.previous()
        case "seek": player.seek(to: num(p["value"]))
        case "playList":
            Account.play(fingerprints: p["fps"] as? [String] ?? [], position: num(p["position"]),
                         label: p["label"] as? String ?? "", services: services)
        default: break
        }
        Task { try? await Task.sleep(for: .milliseconds(400)); self.announce() }
    }

    /// Control another device: play/pause, next, previous, seek.
    func command(_ action: String, to device: String, value: Double? = nil) {
        var p: [String: Any] = ["to": device, "from": CloudSync.shared.deviceID, "action": action]
        if let value { p["value"] = value }
        broadcast("cmd", p)
    }

    /// Move what's playing here to another device (same queue, same spot) and pause here.
    @discardableResult
    func playThere(_ device: String) -> Bool {
        let st = Account.nowPlayingState(services.player)
        guard let fp = st["fp"] as? String else { return false }
        services.player.pause()
        broadcast("cmd", ["to": device, "from": CloudSync.shared.deviceID, "action": "playList",
                          "fps": [fp] + (st["next"] as? [String] ?? []), "position": st["position"] ?? 0,
                          "label": (st["source"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "From your iPhone"])
        return true
    }

    /// Carry on here with what another device is playing (pauses it there).
    @discardableResult
    func playHere(_ d: Device) -> Bool {
        guard let fp = d.fp else { return false }
        guard Account.play(fingerprints: [fp] + d.next, position: d.livePosition,
                           label: d.source.isEmpty ? "From \(d.name)" : d.source, services: services) else { return false }
        if d.playing { command("pause", to: d.id) }
        return true
    }
}
