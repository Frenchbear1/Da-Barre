import SwiftUI
import PulseKit

/// Your other Da Barre devices (signed in): see what each is playing and control it, or move playback.
struct DevicesSheet: View {
    @Environment(AppServices.self) private var services
    @State private var remote = RemoteControl.shared
    @State private var account = Account.shared
    @State private var tick = Date()
    @State private var scrub: [String: Double] = [:]
    private let timer = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    var body: some View {
        NavigationStack {
            List {
                if !account.signedIn {
                    Text("Sign in under Settings › Account to control Da Barre on your other devices.").foregroundStyle(.secondary)
                } else if !remote.enabled {
                    Toggle("Control from other devices", isOn: $remote.enabled)
                } else if remote.devices.isEmpty {
                    Section {
                        HStack { if !remote.connected { ProgressView() }; Text(remote.connected ? "No other devices right now" : "Connecting…") }
                    } footer: { Text("Open Da Barre on your computer or another iPhone or iPad, signed in to the same account, and it shows up here.") }
                } else {
                    ForEach(remote.devices) { d in deviceSection(d) }
                }
            }
            .navigationTitle("Your devices")
            .navigationBarTitleDisplayMode(.inline)
        }
        .onReceive(timer) { tick = $0 }
        .onAppear { remote.connect() }
    }

    @ViewBuilder private func deviceSection(_ d: RemoteControl.Device) -> some View {
        Section {
            HStack(spacing: 12) {
                Image(systemName: d.kind == "windows" ? "laptopcomputer" : "iphone").font(.title2).foregroundStyle(.tint).frame(width: 34)
                VStack(alignment: .leading, spacing: 2) {
                    Text(d.title.isEmpty ? "Nothing playing" : d.title).font(.headline).lineLimit(1)
                    if !d.artist.isEmpty { Text(d.artist).font(.subheadline).foregroundStyle(.secondary).lineLimit(1) }
                }
            }
            if d.fp != nil {
                let _ = tick
                VStack(spacing: 2) {
                    Slider(value: Binding(get: { scrub[d.id] ?? d.livePosition },
                                          set: { scrub[d.id] = $0 }),
                           in: 0...max(1, d.duration),
                           onEditingChanged: { editing in
                               if !editing, let v = scrub[d.id] { remote.command("seek", to: d.id, value: v); scrub[d.id] = nil }
                           })
                    HStack { Text(fmt(scrub[d.id] ?? d.livePosition)); Spacer(); Text(fmt(d.duration)) }.font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
                }
                HStack(spacing: 36) {
                    Spacer()
                    Button { remote.command("prev", to: d.id) } label: { Image(systemName: "backward.fill") }
                    Button { remote.command("toggle", to: d.id) } label: { Image(systemName: d.playing ? "pause.circle.fill" : "play.circle.fill").font(.system(size: 44)) }
                    Button { remote.command("next", to: d.id) } label: { Image(systemName: "forward.fill") }
                    Spacer()
                }
                .font(.title2).buttonStyle(.borderless)
            }
            if d.fp != nil {
                Button { if !remote.playHere(d) { services.ui.toast = "Those songs aren’t on this device" } } label: { Label("Play here", systemImage: "arrow.down.circle") }
            }
            if services.player.currentSong != nil {
                Button { remote.playThere(d.id) } label: { Label("Move what’s playing here to \(d.name)", systemImage: "arrow.up.circle") }
            }
        } header: { Text(d.name) }
    }

    private func fmt(_ t: Double) -> String {
        guard t.isFinite, t >= 0 else { return "0:00" }
        let s = Int(t); return String(format: "%d:%02d", s / 60, s % 60)
    }
}
