import SwiftUI
import PulseKit

/// Settings › Data & about › Erase Da Barre: start completely fresh. Slide to confirm, so it can't happen by accident.
struct WipeView: View {
    @Environment(AppServices.self) private var services
    @State private var deleteMusic = true
    @State private var signOut = true
    @State private var wiping = false
    @State private var done = false

    var body: some View {
        List {
            Section {
                VStack(alignment: .leading, spacing: 10) {
                    Image(systemName: "exclamationmark.triangle.fill").font(.largeTitle).foregroundStyle(.red)
                    Text("Erase everything in Da Barre").font(.title3.bold())
                    Text("Your library, playlists, folders, likes, play counts, stats, hidden songs, lyrics, covers, settings and Apple Watch downloads on this device. Da Barre closes when it's done; open it again to start fresh.")
                        .font(.subheadline).foregroundStyle(.secondary)
                }
                .padding(.vertical, 6)
            }
            Section {
                Toggle("Delete my music files too", isOn: $deleteMusic)
                Toggle("Sign out of my account", isOn: $signOut)
            } footer: {
                Text(deleteMusic
                     ? "Every song, video and import in Files › On My iPhone › Da Barre is deleted. Songs in iCloud Drive are left alone, so your iPad keeps them."
                     : "Your song files stay in Files › Da Barre, and Da Barre reads them in again when you reopen it.")
            }
            Section {
                SlideToConfirm(title: wiping ? "Erasing…" : "Slide to erase", tint: .red, disabled: wiping) { wipe() }
                    .listRowInsets(EdgeInsets(top: 10, leading: 10, bottom: 10, trailing: 10))
            } footer: {
                if signOut { Text("Your account's synced data stays in the cloud; sign in again to bring it back, or don't.") }
            }
        }
        .navigationTitle("Erase Da Barre")
        .navigationBarTitleDisplayMode(.inline)
        .alert("Da Barre is erased", isPresented: $done) {
            Button("Close Da Barre") { exit(0) }
        } message: { Text("Open it again to start fresh.") }
    }

    private func wipe() {
        wiping = true
        let music = deleteMusic, out = signOut
        services.player.pause()
        Task {
            if out { await Account.shared.signOut() }
            await Task.detached(priority: .userInitiated) { Self.eraseFiles(music: music) }.value
            // settings and app-group values (widgets, CarPlay, watch prefs, timing…)
            if let bid = Bundle.main.bundleIdentifier { UserDefaults.standard.removePersistentDomain(forName: bid) }
            UserDefaults.standard.synchronize()
            for k in AppGroup.defaults.dictionaryRepresentation().keys { AppGroup.defaults.removeObject(forKey: k) }
            AppGroup.defaults.synchronize()
            NSUbiquitousKeyValueStore.default.dictionaryRepresentation.keys.forEach { NSUbiquitousKeyValueStore.default.removeObject(forKey: $0) }
            services.watch.eraseWatch()
            try? await Task.sleep(for: .milliseconds(400))
            wiping = false
            done = true
        }
    }

    /// Everything Da Barre keeps on this device (and optionally the song files you gave it).
    nonisolated static func eraseFiles(music: Bool) {
        let fm = FileManager.default
        func empty(_ dir: URL?, keep: (URL) -> Bool = { _ in false }) {
            guard let dir, let items = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil, options: []) else { return }
            for u in items where !keep(u) { try? fm.removeItem(at: u) }
        }
        empty(AppGroup.containerURL)
        empty(fm.urls(for: .cachesDirectory, in: .userDomainMask).first)
        empty(fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first)
        empty(fm.temporaryDirectory)
        if music {
            empty(fm.urls(for: .documentDirectory, in: .userDomainMask).first)
        } else {
            // keep the song folders, drop Da Barre's own bookkeeping files
            empty(fm.urls(for: .documentDirectory, in: .userDomainMask).first) { u in
                let n = u.lastPathComponent
                return !(n == "Imports" || n == "Incoming" || n == "removed-songs.json" || n.hasPrefix("."))
            }
        }
    }
}

/// A capsule you drag all the way across to confirm something big.
struct SlideToConfirm: View {
    let title: String
    var tint: Color = .red
    var disabled = false
    let action: () -> Void
    @State private var offset: CGFloat = 0
    @State private var fired = false

    var body: some View {
        GeometryReader { g in
            let knob: CGFloat = 52, maxX = max(1, g.size.width - knob - 8)
            ZStack(alignment: .leading) {
                Capsule().fill(tint.opacity(0.18))
                Capsule().fill(tint.opacity(0.5)).frame(width: offset + knob + 8)
                Text(title).font(.headline).foregroundStyle(.primary.opacity(1 - Double(offset / maxX) * 0.9))
                    .frame(maxWidth: .infinity)
                    .shimmer(active: !disabled && offset == 0)
                Circle().fill(tint)
                    .overlay(Image(systemName: fired ? "checkmark" : "chevron.right.2").font(.headline.weight(.bold)).foregroundStyle(.white))
                    .frame(width: knob, height: knob)
                    .padding(4)
                    .offset(x: offset)
                    .gesture(DragGesture(minimumDistance: 2)
                        .onChanged { v in guard !disabled, !fired else { return }; offset = min(maxX, max(0, v.translation.width)) }
                        .onEnded { _ in
                            guard !disabled, !fired else { return }
                            if offset > maxX * 0.92 {
                                withAnimation(.snappy) { offset = maxX }
                                fired = true
                                UINotificationFeedbackGenerator().notificationOccurred(.warning)
                                action()
                            } else { withAnimation(.spring(duration: 0.35)) { offset = 0 } }
                        })
            }
        }
        .frame(height: 60)
        .opacity(disabled ? 0.6 : 1)
        .accessibilityElement()
        .accessibilityLabel(title)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { if !disabled && !fired { fired = true; action() } }
    }
}

private extension View {
    /// A soft light sweeping across the label, hinting which way to slide.
    @ViewBuilder func shimmer(active: Bool) -> some View {
        if active {
            self.overlay {
                TimelineView(.animation) { ctx in
                    let t = ctx.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 2.2) / 2.2
                    GeometryReader { g in
                        LinearGradient(colors: [.clear, .white.opacity(0.55), .clear], startPoint: .leading, endPoint: .trailing)
                            .frame(width: g.size.width * 0.35)
                            .offset(x: -g.size.width * 0.35 + (g.size.width * 1.35) * t)
                    }
                }
                .mask(self)
                .allowsHitTesting(false)
            }
        } else { self }
    }
}
