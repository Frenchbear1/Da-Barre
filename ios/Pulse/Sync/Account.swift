import Foundation
import AuthenticationServices
import CryptoKit
import Security
import UIKit
import PulseKit

/// Da Barre account (Supabase, plain HTTPS, no SDK): Sign in with Apple, Google, or email + password.
/// Holds the session and reads/writes the user's small rows ("state", "nowplaying"). The same rows are
/// used by the Windows app, so playlists, likes, plays, settings and now playing follow you there.
@MainActor @Observable
final class Account: NSObject {
    static let shared = Account()

    /// Public by design (Supabase › Project Settings › API); row-level security keeps each person's data private.
    private let baseURL = (Bundle.main.object(forInfoDictionaryKey: "DaBarreSupabaseURL") as? String ?? "").trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
    private let apiKey = Bundle.main.object(forInfoDictionaryKey: "DaBarreSupabaseKey") as? String ?? ""
    var configured: Bool { !baseURL.isEmpty && !apiKey.isEmpty }

    struct Session: Codable { var access: String; var refresh: String; var expires: Double; var userID: String; var email: String }
    private(set) var session: Session? = Account.loadSession()
    var signedIn: Bool { session != nil }
    var email: String { session?.email ?? "" }
    var busy = false
    var message: String?
    /// What another device of yours is playing (for "Continue here").
    var remoteNow: NowPlayingRow?

    struct NowPlayingRow: Codable, Equatable {
        var fp: String; var title: String; var artist: String?
        var position: Double; var duration: Double?; var playing: Bool; var at: Double
        var device: String?; var deviceName: String?
        /// What comes next there (fingerprints), so "Continue here" keeps going after this song.
        var next: [String]?; var source: String?
    }

    // MARK: HTTP

    private func request(_ path: String, method: String = "GET", body: Any? = nil, auth: Bool = true, prefer: String? = nil) async throws -> Data {
        guard configured, let url = URL(string: baseURL + path) else { throw AccountError("Accounts aren’t set up in this version yet.") }
        var req = URLRequest(url: url, timeoutInterval: 20)
        req.httpMethod = method
        req.setValue(apiKey, forHTTPHeaderField: "apikey")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let prefer { req.setValue(prefer, forHTTPHeaderField: "Prefer") }
        if auth {
            guard let s = try await validSession() else { throw AccountError("Signed out") }
            req.setValue("Bearer " + s.access, forHTTPHeaderField: "Authorization")
        }
        if let body { req.httpBody = try JSONSerialization.data(withJSONObject: body) }
        let (data, resp) = try await URLSession.shared.data(for: req)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(code) else {
            let j = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
            let msg = (j?["msg"] ?? j?["error_description"] ?? j?["message"] ?? j?["error"]) as? String
            throw AccountError(msg ?? "Error \(code)")
        }
        return data
    }

    private func keep(_ data: Data) throws {
        guard let j = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let access = j["access_token"] as? String, let refresh = j["refresh_token"] as? String else {
            throw AccountError("Sign-in didn’t return a session")
        }
        let user = j["user"] as? [String: Any]
        let exp = (j["expires_at"] as? Double) ?? (Date().timeIntervalSince1970 + ((j["expires_in"] as? Double) ?? 3600))
        session = Session(access: access, refresh: refresh, expires: exp, userID: user?["id"] as? String ?? "", email: user?["email"] as? String ?? "")
        Account.saveSession(session)
        Task { @MainActor in RemoteControl.shared.connect() }
    }

    /// A fresh session (refreshed if needed), for the live remote-control channel.
    func liveSession() async -> Session? { try? await validSession() }

    @ObservationIgnored private var refreshing: Task<Session?, Never>?
    private func validSession() async throws -> Session? {
        guard let s = session else { return nil }
        if s.expires - 60 > Date().timeIntervalSince1970 { return s }
        if let refreshing { return await refreshing.value }
        let t = Task<Session?, Never> { [weak self] in
            guard let self else { return nil }
            do {
                let d = try await self.request("/auth/v1/token?grant_type=refresh_token", method: "POST", body: ["refresh_token": s.refresh], auth: false)
                try self.keep(d); return self.session
            } catch {
                if "\(error)".range(of: "invalid|not found|revoked", options: .regularExpression) != nil { self.signOutLocally() }
                return nil
            }
        }
        refreshing = t
        let r = await t.value
        refreshing = nil
        return r
    }

    // MARK: Sign in

    func signIn(email: String, password: String) async {
        await run { try self.keep(try await self.request("/auth/v1/token?grant_type=password", method: "POST", body: ["email": email, "password": password], auth: false)) }
    }

    func signUp(email: String, password: String) async {
        await run {
            let d = try await self.request("/auth/v1/signup", method: "POST", body: ["email": email, "password": password], auth: false)
            if (try? self.keep(d)) == nil { self.message = "Check your email to confirm, then sign in." }
        }
    }

    func resetPassword(email: String) async {
        await run { _ = try await self.request("/auth/v1/recover", method: "POST", body: ["email": email], auth: false); self.message = "Check your email for a reset link." }
    }

    func signOut() async {
        _ = try? await request("/auth/v1/logout", method: "POST")
        signOutLocally()
    }
    private func signOutLocally() {
        session = nil; remoteNow = nil
        RemoteControl.shared.close()
        Account.saveSession(nil)
        CloudSync.shared.accountSignedOut()
    }

    private func run(_ work: @escaping () async throws -> Void) async {
        busy = true; message = nil
        do { try await work(); if signedIn { CloudSync.shared.sync() } }
        catch { message = (error as? AccountError)?.text ?? error.localizedDescription }
        busy = false
    }

    // Sign in with Apple (native sheet), then hand Apple's token to Supabase.
    @ObservationIgnored private var appleNonce = ""
    @ObservationIgnored private var appleDone: CheckedContinuation<String, Error>?
    func signInWithApple() async {
        await run {
            let raw = Self.randomString(32)
            self.appleNonce = raw
            let token = try await withCheckedThrowingContinuation { (c: CheckedContinuation<String, Error>) in
                self.appleDone = c
                let req = ASAuthorizationAppleIDProvider().createRequest()
                req.requestedScopes = [.email]
                req.nonce = SHA256.hash(data: Data(raw.utf8)).map { String(format: "%02x", $0) }.joined()
                let ctl = ASAuthorizationController(authorizationRequests: [req])
                ctl.delegate = self
                ctl.presentationContextProvider = self
                ctl.performRequests()
            }
            try self.keep(try await self.request("/auth/v1/token?grant_type=id_token", method: "POST",
                                                 body: ["provider": "apple", "id_token": token, "nonce": raw], auth: false))
        }
    }

    // Google (or any web provider): PKCE in Apple's sign-in browser sheet, back via pulse://auth-callback.
    func signIn(provider: String) async {
        await run {
            let verifier = Self.randomString(48)
            let challenge = Data(SHA256.hash(data: Data(verifier.utf8))).base64EncodedString()
                .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
            let redirect = "pulse://auth-callback"
            guard let url = URL(string: "\(self.baseURL)/auth/v1/authorize?provider=\(provider)&redirect_to=\(redirect.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? redirect)&code_challenge=\(challenge)&code_challenge_method=s256") else { return }
            let callback: URL = try await withCheckedThrowingContinuation { c in
                let s = ASWebAuthenticationSession(url: url, callbackURLScheme: "pulse") { u, err in
                    if let u { c.resume(returning: u) } else { c.resume(throwing: err ?? AccountError("Sign-in was cancelled")) }
                }
                s.presentationContextProvider = self
                s.prefersEphemeralWebBrowserSession = false
                s.start()
            }
            let items = URLComponents(url: callback, resolvingAgainstBaseURL: false)?.queryItems ?? []
            guard let code = items.first(where: { $0.name == "code" })?.value else {
                throw AccountError(items.first(where: { $0.name == "error_description" })?.value ?? "Sign-in was cancelled")
            }
            try self.keep(try await self.request("/auth/v1/token?grant_type=pkce", method: "POST",
                                                 body: ["auth_code": code, "code_verifier": verifier], auth: false))
        }
    }

    // MARK: Rows

    struct Row { var value: Any; var device: String? }
    func rows() async throws -> [String: Row] {
        guard let s = try await validSession() else { return [:] }
        let d = try await request("/rest/v1/user_data?select=key,value,device&user_id=eq.\(s.userID)")
        let list = (try JSONSerialization.jsonObject(with: d) as? [[String: Any]]) ?? []
        var out: [String: Row] = [:]
        for r in list { if let k = r["key"] as? String, let v = r["value"] { out[k] = Row(value: v, device: r["device"] as? String) } }
        return out
    }

    func put(_ key: String, json: Any) async throws {
        guard let s = try await validSession() else { return }
        _ = try await request("/rest/v1/user_data?on_conflict=user_id,key", method: "POST",
                              body: [["user_id": s.userID, "key": key, "value": json, "device": CloudSync.shared.deviceID,
                                      "updated_at": ISO8601DateFormatter().string(from: Date())]],
                              prefer: "resolution=merge-duplicates,return=minimal")
    }

    // MARK: Now playing

    @ObservationIgnored private var lastPublish = Date.distantPast
    func publishNowPlaying(_ p: PlayerEngine, force: Bool) {
        guard signedIn, CloudSync.shared.accountSync, let s = p.currentSong else { return }
        if !force && Date().timeIntervalSince(lastPublish) < 25 { return }
        lastPublish = Date()
        _ = s
        let row = Self.nowPlayingState(p)
        Task { try? await put("nowplaying", json: row) }
    }

    /// What this device is playing, plus what comes next (shared by the account row and the live channel).
    static func nowPlayingState(_ p: PlayerEngine) -> [String: Any] {
        let lib = LibraryStore.shared
        let s = p.currentSong
        let nextIDs = p.queue.upNext + p.queue.upcoming(max: 150).map { $0.id }
        let next = nextIDs.prefix(150).compactMap { lib.db.songs[$0] }.map { CloudSync.fingerprint($0) }
        let fp: Any = s.map { CloudSync.fingerprint($0) } ?? NSNull()
        return ["fp": fp, "title": s?.title ?? "", "artist": s?.displayArtist ?? "", "position": p.currentTime,
                "duration": p.duration, "playing": p.isPlaying, "at": Date().timeIntervalSince1970,
                "device": CloudSync.shared.deviceID, "deviceName": UIDevice.current.userInterfaceIdiom == .pad ? "iPad" : "iPhone",
                "kind": "ios", "next": Array(next), "source": p.queue.source?.label ?? ""]
    }

    /// Plays a list of songs (by fingerprint) here, from a spot in the first one; songs this library doesn't have are skipped.
    @discardableResult
    static func play(fingerprints fps: [String], position: Double, label: String, services: AppServices) -> Bool {
        var byFP: [String: SongID] = [:]
        for s in services.library.db.songs.values { let f = CloudSync.fingerprint(s); if byFP[f] == nil { byFP[f] = s.id } }
        let ids = fps.compactMap { byFP[$0] }
        guard let first = fps.first, byFP[first] != nil, !ids.isEmpty else { return false }
        services.player.play(ids, startingAt: 0, from: PlaybackSource(kind: .songs, label: label.isEmpty ? "Continued" : label), shuffle: false)
        if position > 1 {
            let dur = services.library.db.songs[ids[0]]?.duration ?? 0
            let target = dur > 0 ? min(position, max(0, dur - 2)) : position
            Task { try? await Task.sleep(for: .milliseconds(300)); services.player.seek(to: target) }
        }
        return true
    }

    /// Plays what your other device was playing, from the same spot, and keeps going with its queue.
    func continueHere(_ services: AppServices) -> Bool {
        guard let r = remoteNow else { return false }
        let pos = r.position + (r.playing ? max(0, Date().timeIntervalSince1970 - r.at) : 0)
        guard Self.play(fingerprints: [r.fp] + (r.next ?? []), position: pos, label: r.source ?? "", services: services) else { return false }
        remoteNow = nil
        return true
    }

    // MARK: Storage (Keychain)

    private static let keychainAccount = "dabarre.session"
    private static func saveSession(_ s: Session?) {
        let base: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrAccount as String: keychainAccount]
        SecItemDelete(base as CFDictionary)
        guard let s, let data = try? JSONEncoder().encode(s) else { return }
        var add = base; add[kSecValueData as String] = data; add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        SecItemAdd(add as CFDictionary, nil)
    }
    private static func loadSession() -> Session? {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrAccount as String: keychainAccount,
                                kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne]
        var out: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
        return try? JSONDecoder().decode(Session.self, from: d)
    }

    private static func randomString(_ n: Int) -> String {
        let chars = Array("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._")
        var bytes = [UInt8](repeating: 0, count: n)
        _ = SecRandomCopyBytes(kSecRandomDefault, n, &bytes)
        return String(bytes.map { chars[Int($0) % chars.count] })
    }
}

struct AccountError: Error { let text: String; init(_ t: String) { text = t } }

extension Account: ASAuthorizationControllerDelegate, ASAuthorizationControllerPresentationContextProviding, ASWebAuthenticationPresentationContextProviding {
    nonisolated func authorizationController(controller: ASAuthorizationController, didCompleteWithAuthorization authorization: ASAuthorization) {
        let token = (authorization.credential as? ASAuthorizationAppleIDCredential)?.identityToken.flatMap { String(data: $0, encoding: .utf8) }
        MainActor.assumeIsolated {
            if let token { appleDone?.resume(returning: token) } else { appleDone?.resume(throwing: AccountError("Apple didn’t return a sign-in token")) }
            appleDone = nil
        }
    }
    nonisolated func authorizationController(controller: ASAuthorizationController, didCompleteWithError error: Error) {
        MainActor.assumeIsolated {
            let cancelled = (error as? ASAuthorizationError)?.code == .canceled
            appleDone?.resume(throwing: AccountError(cancelled ? "Sign-in was cancelled" : error.localizedDescription))
            appleDone = nil
        }
    }
    nonisolated func presentationAnchor(for controller: ASAuthorizationController) -> ASPresentationAnchor {
        MainActor.assumeIsolated { Account.keyWindow() }
    }
    nonisolated func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        MainActor.assumeIsolated { Account.keyWindow() }
    }
    static func keyWindow() -> UIWindow {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        return scenes.flatMap(\.windows).first(where: \.isKeyWindow) ?? scenes.first?.windows.first ?? UIWindow()
    }
}
