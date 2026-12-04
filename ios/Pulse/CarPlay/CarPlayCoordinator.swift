import CarPlay
import AVFoundation
import PulseKit

/// Builds and refreshes Pulse's CarPlay UI:
///
///   Tab bar:  Recents | Playlists | Library | Now Playing   (CarPlay draws and positions the tab bar itself)
///   Now Playing: the system CPNowPlayingTemplate (shuffle, repeat, like, lyrics, Up Next),
///                pushed whenever something starts playing. CarPlay doesn't allow that template as a
///                tab, so the "Now Playing" tab is a list (current song + Up Next) that opens it as
///                soon as the tab is picked.
///
/// List sizes are capped at CPListTemplate.maximumItemCount (varies by car); long lists start with
/// a "Shuffle all" row so everything is still one tap away.
@MainActor
final class CarPlayCoordinator: NSObject {
    static let shared = CarPlayCoordinator()

    private var interface: CPInterfaceController?
    private let recents = CPListTemplate(title: "Recents", sections: [])
    private let playlists = CPListTemplate(title: "Playlists", sections: [])
    private let browse = CPListTemplate(title: "Library", sections: [])
    private let nowTab = CPListTemplate(title: "Now Playing", sections: [])
    private var refreshTask: Task<Void, Never>?
    private let lyricsScreen = CarPlayLyrics()
    /// Settings > CarPlay > Browse layout. "covers" shows playlists/albums as horizontal rows of cover art.
    private var coversLayout: Bool { UserDefaults.standard.string(forKey: "carplay.layout") == "covers" }
    /// Compact: one line per row, no pictures (fits the most on the car's screen).
    private var compactLayout: Bool { UserDefaults.standard.string(forKey: "carplay.layout") == "compact" }

    /// A list row in the chosen layout (Compact drops the picture and second line).
    private func listItem(text: String?, detailText: String?, image: UIImage?, accessoryImage: UIImage? = nil, accessoryType: CPListItemAccessoryType = .none) -> CPListItem {
        compactLayout
            ? CPListItem(text: text, detailText: nil, image: nil, accessoryImage: accessoryImage, accessoryType: accessoryType)
            : CPListItem(text: text, detailText: detailText, image: image, accessoryImage: accessoryImage, accessoryType: accessoryType)
    }
    private var defaultsObserver: NSObjectProtocol?
    private var session: CPSessionConfiguration?
    /// Player for videos started from CarPlay (kept alive here; AirPlay carries it to the car screen).
    private var carVideo: AVPlayer?
    private var lastLayout = UserDefaults.standard.string(forKey: "carplay.layout")

    private var services: AppServices { .shared }
    private var library: LibraryStore { services.library }
    private var player: PlayerEngine { services.player }

    // MARK: Lifecycle

    func connect(_ ic: CPInterfaceController) {
        interface = ic
        session = CPSessionConfiguration(delegate: self)
        recents.tabTitle = "Recents"; recents.tabImage = UIImage(systemName: "clock.fill")
        playlists.tabTitle = "Playlists"; playlists.tabImage = UIImage(systemName: "music.note.list")
        browse.tabTitle = "Library"; browse.tabImage = UIImage(systemName: "square.stack.fill")
        nowTab.tabTitle = "Now Playing"; nowTab.tabImage = UIImage(systemName: "play.circle.fill")
        nowTab.emptyViewTitleVariants = ["Nothing playing"]
        nowTab.emptyViewSubtitleVariants = ["Pick a song, playlist or album to start."]
        recents.emptyViewTitleVariants = ["Nothing played yet"]
        recents.emptyViewSubtitleVariants = ["Songs you play show up here."]
        playlists.emptyViewTitleVariants = ["No playlists yet"]
        playlists.emptyViewSubtitleVariants = ["Create playlists on your iPhone."]

        let tabs = CPTabBarTemplate(templates: [recents, playlists, browse, nowTab])
        tabs.delegate = self
        ic.setRootTemplate(tabs, animated: false, completion: nil)
        configureNowPlaying()
        lyricsScreen.start()
        defaultsObserver = NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                let now = UserDefaults.standard.string(forKey: "carplay.layout")
                guard now != self.lastLayout else { return }   // ignore every other setting
                self.lastLayout = now
                self.scheduleRefresh()
            }
        }
        Task {
            await services.start()   // CarPlay can launch Pulse before the phone UI ever opens
            rebuildAll()
            if player.currentSongID != nil { showNowPlaying(animated: false) }
        }
    }

    func disconnect() {
        interface = nil
        session = nil
        lyricsScreen.stop()
        if let o = defaultsObserver { NotificationCenter.default.removeObserver(o); defaultsObserver = nil }
        CPNowPlayingTemplate.shared.remove(self)
    }

    func libraryChanged() { scheduleRefresh() }

    func playerChanged(_ change: PlayerEngine.StateChange) {
        guard interface != nil else { return }
        if change == .track || change == .playState {
            updateNowPlayingButtons()
            scheduleRefresh()  // move the "now playing" indicator in lists
        } else if change == .queue {
            scheduleRefresh()  // Now Playing tab shows Up Next
        }
    }

    private func scheduleRefresh() {
        guard interface != nil else { return }
        refreshTask?.cancel()
        refreshTask = Task {
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            rebuildAll()
        }
    }

    private func rebuildAll() {
        recents.updateSections(recentsSections())
        playlists.updateSections(coversLayout ? playlistCoverSections() : [CPListSection(items: folderItems(in: nil))])
        browse.updateSections(browseSections())
        nowTab.updateSections(nowTabSections())
    }

    /// Now Playing tab: the current song and Up Next, as a list (the car's own Now Playing button opens the
    /// full player). Tapping the current song pauses / plays.
    private func nowTabSections() -> [CPListSection] {
        guard let s = player.currentSong else { return [] }
        let cur = listItem(text: s.title, detailText: s.displayArtist, image: artwork(s.artworkKey))
        cur.isPlaying = player.isPlaying
        cur.playingIndicatorLocation = .trailing
        cur.handler = { [weak self] _, done in self?.player.togglePlayPause(); done() }
        return [CPListSection(items: [cur], header: "Playing", sectionIndexTitle: nil)] + upNextSections()
    }

    // MARK: Tabs

    private func recentsSections() -> [CPListSection] {
        var sections: [CPListSection] = []
        let recentItems = library.db.recentItems.prefix(6).compactMap(libraryItemRow)
        if coversLayout {
            let covers = library.db.recentItems.prefix(8).compactMap { cover(for: $0) }
            if !covers.isEmpty { sections.append(CPListSection(items: coverRows("Recent playlists", covers), header: nil, sectionIndexTitle: nil)) }
        } else if !recentItems.isEmpty { sections.append(CPListSection(items: Array(recentItems), header: "Playlists", sectionIndexTitle: nil)) }
        let ids = library.recentlyPlayedIDs
        let songs = capped(ids).enumerated().compactMap { i, id in
            library.song(id).map { songRow($0, list: ids, index: i, source: PlaybackSource(kind: .recent, label: "Recently played")) }
        }
        if !songs.isEmpty { sections.append(CPListSection(items: songs, header: "Recently Played", sectionIndexTitle: nil)) }
        return sections
    }

    private func browseSections() -> [CPListSection] {
        let liked = library.likedSongIDs
        let all = Array(library.db.songs.keys)
        let rows: [CPListItem] = [
            navRow("Liked Songs", "\(liked.count) songs", symbol: "heart.fill") { [weak self] in
                self?.trackList(title: "Liked Songs", ids: liked, source: PlaybackSource(kind: .liked, label: "Liked Songs"))
            },
            navRow("On Repeat", "Your most played", symbol: "repeat") { [weak self] in
                guard let self else { return nil }
                return self.trackList(title: "On Repeat", ids: self.library.mostPlayedIDs, source: PlaybackSource(kind: .mostPlayed, label: "On repeat"))
            },
            navRow("Albums", "\(library.index.albums.count)", symbol: "square.stack") { [weak self] in self?.albumsList() },
            navRow("Artists", "\(library.index.artists.count)", symbol: "music.mic") { [weak self] in self?.artistsList() },
            actionRow("Shuffle All Songs", "\(all.count) songs", symbol: "shuffle") { [weak self] in
                self?.player.play(all, from: .allSongs, shuffle: true)
            }
        ]
        var sections = [CPListSection(items: rows)]
        if !VideoLibrary.shared.visible.isEmpty {
            let detail = videoCapable ? "\(VideoLibrary.shared.visible.count) · picture while parked" : "\(VideoLibrary.shared.visible.count) · sound only in this car"
            let v = navRow("Videos", detail, symbol: "film.stack") { [weak self] in self?.videosList() }
            sections.append(CPListSection(items: [v]))
        }
        return sections
    }

    // MARK: Library tree (folders nest to any depth)

    private func folderItems(in folderID: String?) -> [CPListItem] {
        capped(library.db.children(of: folderID)).compactMap(libraryItemRow)
    }

    private func libraryItemRow(_ item: LibraryItemID) -> CPListItem? {
        let name = library.db.name(of: item)
        guard !name.isEmpty else { return nil }
        let count = library.db.songIDs(in: item).count
        let row = listItem(text: name, detailText: item.isFolder ? "Folder" : "\(count) songs",
                             image: artwork(library.artworkKey(for: item)) ?? UIImage(systemName: item.isFolder ? "folder.fill" : "music.note.list"))
        row.accessoryType = .disclosureIndicator
        row.handler = { [weak self] _, done in self?.openItem(item); done() }
        return row
    }

    /// Opens a folder (its contents) or a playlist (its songs), same as tapping its row.
    private func openItem(_ item: LibraryItemID) {
        let name = library.db.name(of: item)
        let ids = library.db.songIDs(in: item)
        let source = PlaybackSource(kind: item.isFolder ? .folder : .playlist, label: name, reference: item.rawID)
        let t: CPListTemplate
        if item.isFolder {
            t = CPListTemplate(title: name, sections: [CPListSection(items: (ids.isEmpty ? [] : playShuffleRows(ids, source: source)) + folderItems(in: item.rawID))])
        } else {
            t = trackList(title: name, ids: ids, source: source)
        }
        library.noteOpened(item)
        interface?.pushTemplate(t, animated: true, completion: nil)
    }

    // MARK: Cover rows (horizontal, scrollable) and Play | Shuffle

    private struct Cover { let name: String; let image: UIImage; let open: () -> Void }

    /// One or more horizontal rows of covers under a title. CarPlay decides how many fit per row, so long
    /// lists are split into several rows.
    private func coverRows(_ title: String, _ covers: [Cover]) -> [CPListImageRowItem] {
        let per = max(1, min(6, Int(CPMaximumNumberOfGridImages)))
        let covers = Array(covers.prefix(per * 10))   // keep artwork memory sane in the car
        return stride(from: 0, to: covers.count, by: per).map { start in
            let chunk = Array(covers[start..<min(covers.count, start + per)])
            // One heading over the whole grid; the rows after it have none.
            let row = CPListImageRowItem(text: start == 0 ? title : "", images: chunk.map(\.image), imageTitles: chunk.map(\.name))
            row.listImageRowHandler = { _, index, done in
                if chunk.indices.contains(index) { chunk[index].open() }
                done()
            }
            return row
        }
    }

    private func cover(for item: LibraryItemID) -> Cover? {
        let name = library.db.name(of: item)
        guard !name.isEmpty else { return nil }
        let img = artwork(library.artworkKey(for: item)) ?? UIImage(systemName: item.isFolder ? "folder.fill" : "music.note.list")!
        return Cover(name: name, image: img) { [weak self] in self?.openItem(item) }
    }

    /// Playlists tab in cover mode: a row of top-level playlists, then one row per folder with what's inside it.
    private func playlistCoverSections() -> [CPListSection] {
        let top = library.db.children(of: nil)
        var sections: [CPListSection] = []
        let loose = top.filter { !$0.isFolder }.compactMap(cover(for:))
        if !loose.isEmpty { sections.append(CPListSection(items: coverRows("Playlists", loose), header: nil, sectionIndexTitle: nil)) }
        for folder in top where folder.isFolder {
            let kids = library.db.children(of: folder.rawID).compactMap(cover(for:))
            guard !kids.isEmpty else { continue }
            sections.append(CPListSection(items: coverRows(library.db.name(of: folder), kids), header: nil, sectionIndexTitle: nil))
        }
        return sections
    }

    /// Slim "Play" and "Shuffle" rows at the top of a song list (the songs follow right under).
    private func playShuffleRows(_ ids: [SongID], source: PlaybackSource) -> [CPListItem] {
        let play = listItem(text: "Play", detailText: "\(ids.count) songs", image: UIImage(systemName: "play.fill"))
        play.handler = { [weak self] _, done in self?.player.play(ids, startingAt: 0, from: source); self?.showNowPlaying(animated: true); done() }
        let shuffle = listItem(text: "Shuffle", detailText: nil, image: UIImage(systemName: "shuffle"))
        shuffle.handler = { [weak self] _, done in self?.player.play(ids, from: source, shuffle: true); self?.showNowPlaying(animated: true); done() }
        // Mix: playlists and folders play as one continuous DJ-style set
        guard ids.count > 1, [.playlist, .folder].contains(source.kind), let ref = source.reference else { return [play, shuffle] }
        let mixRow = listItem(text: "Mix", detailText: "DJ transitions between songs", image: UIImage(systemName: "dial.medium.fill"))
        mixRow.handler = { [weak self] _, done in
            guard let self else { done(); return }
            MixStore.shared.play(itemID: ref, library: self.library, player: self.player)
            self.showNowPlaying(animated: true); done()
        }
        return [play, shuffle, mixRow]
    }

    // MARK: Track lists

    private func trackList(title: String, ids: [SongID], source: PlaybackSource) -> CPListTemplate {
        let top = ids.isEmpty ? [] : playShuffleRows(ids, source: source)
        let rows = capped(ids, reserve: top.count).enumerated().compactMap { i, id in
            library.song(id).map { songRow($0, list: ids, index: i, source: source) }
        }
        let t = CPListTemplate(title: title, sections: [CPListSection(items: top + rows)])
        t.emptyViewTitleVariants = ["No songs"]
        return t
    }

    private func albumsList() -> CPListTemplate {
        if coversLayout {
            let covers = capped(library.index.albums).map { a in
                Cover(name: a.name, image: artwork(a.artworkKey) ?? UIImage(systemName: "square.stack")!) { [weak self] in
                    guard let self else { return }
                    self.interface?.pushTemplate(self.trackList(title: a.name, ids: a.songIDs, source: PlaybackSource(kind: .album, label: a.name, reference: a.id)), animated: true, completion: nil)
                }
            }
            return CPListTemplate(title: "Albums", sections: [CPListSection(items: coverRows("Albums", covers))])
        }
        let rows = capped(library.index.albums).map { a -> CPListItem in
            let r = listItem(text: a.name, detailText: a.artist, image: artwork(a.artworkKey))
            r.accessoryType = .disclosureIndicator
            r.handler = { [weak self] _, done in
                guard let self else { done(); return }
                self.interface?.pushTemplate(self.trackList(title: a.name, ids: a.songIDs, source: PlaybackSource(kind: .album, label: a.name, reference: a.id)),
                                             animated: true, completion: nil)
                done()
            }
            return r
        }
        return CPListTemplate(title: "Albums", sections: [CPListSection(items: rows)])
    }

    private func artistsList() -> CPListTemplate {
        if coversLayout {
            let covers = capped(library.index.artists).map { a in
                Cover(name: a.name, image: artwork(a.artworkKey) ?? UIImage(systemName: "music.mic")!) { [weak self] in
                    guard let self else { return }
                    let ids = a.songIDs.sorted { (self.library.db.playCounts[$0] ?? 0) > (self.library.db.playCounts[$1] ?? 0) }
                    self.interface?.pushTemplate(self.trackList(title: a.name, ids: ids, source: PlaybackSource(kind: .artist, label: a.name, reference: a.id)), animated: true, completion: nil)
                }
            }
            return CPListTemplate(title: "Artists", sections: [CPListSection(items: coverRows("Artists", covers))])
        }
        let rows = capped(library.index.artists).map { a -> CPListItem in
            let r = listItem(text: a.name, detailText: "\(a.songIDs.count) songs", image: artwork(a.artworkKey))
            r.accessoryType = .disclosureIndicator
            r.handler = { [weak self] _, done in
                guard let self else { done(); return }
                let ids = a.songIDs.sorted { (self.library.db.playCounts[$0] ?? 0) > (self.library.db.playCounts[$1] ?? 0) }
                self.interface?.pushTemplate(self.trackList(title: a.name, ids: ids, source: PlaybackSource(kind: .artist, label: a.name, reference: a.id)),
                                             animated: true, completion: nil)
                done()
            }
            return r
        }
        return CPListTemplate(title: "Artists", sections: [CPListSection(items: rows)])
    }

    // MARK: Videos (iOS 27: only in cars that support video while parked)

    /// CPSessionConfiguration.supportsVideoPlayback (iOS 27). Read by name so this still builds with
    /// older SDKs; on older iOS or cars without video it's simply false and the Videos row stays hidden.
    private var videoCapable: Bool {
        guard let s = session, s.responds(to: NSSelectorFromString("supportsVideoPlayback")) else { return false }
        return (s.value(forKey: "supportsVideoPlayback") as? Bool) ?? false
    }

    private func videosList() -> CPListTemplate {
        let lib = VideoLibrary.shared
        let vids = capped(lib.visible.sorted { $0.modified > $1.modified })
        let rows = vids.map { v -> CPListItem in
            let mins = Int(v.duration / 60)
            let r = listItem(text: v.name, detailText: v.duration > 0 ? "\(mins) min" : nil, image: UIImage(systemName: "film"))
            r.handler = { [weak self] _, done in self?.playVideo(v); done() }
            Task { if let img = await lib.thumbnail(v) { r.setImage(img) } }
            return r
        }
        let t = CPListTemplate(title: "Videos", sections: [CPListSection(items: rows)])
        t.emptyViewTitleVariants = ["No videos"]
        return t
    }

    /// Plays through AirPlay; the car shows the picture while parked and switches to sound only when you drive.
    private func playVideo(_ v: VideoItem) {
        guard let url = VideoLibrary.shared.url(for: v) else { return }
        player.pause()
        let p = AVPlayer(url: url)
        p.allowsExternalPlayback = true
        p.usesExternalPlaybackWhileExternalScreenIsActive = true
        carVideo = p
        p.play()
    }

    // MARK: Rows

    private func songRow(_ s: Song, list: [SongID], index: Int, source: PlaybackSource) -> CPListItem {
        let r = listItem(text: s.title, detailText: s.displayArtist, image: artwork(s.artworkKey))
        r.isPlaying = player.currentSongID == s.id
        r.playingIndicatorLocation = .trailing
        r.handler = { [weak self] _, done in
            self?.player.play(list, startingAt: index, from: source)
            self?.showNowPlaying(animated: true)
            done()
        }
        return r
    }

    private func navRow(_ title: String, _ detail: String, symbol: String, make: @escaping () -> CPListTemplate?) -> CPListItem {
        let r = CPListItem(text: title, detailText: detail, image: UIImage(systemName: symbol))
        r.accessoryType = .disclosureIndicator
        r.handler = { [weak self] _, done in
            if let t = make() { self?.interface?.pushTemplate(t, animated: true, completion: nil) }
            done()
        }
        return r
    }

    private func actionRow(_ title: String, _ detail: String, symbol: String, run: @escaping () -> Void) -> CPListItem {
        let r = CPListItem(text: title, detailText: detail, image: UIImage(systemName: symbol))
        r.handler = { [weak self] _, done in
            run()
            self?.showNowPlaying(animated: true)
            done()
        }
        return r
    }

    private func artwork(_ key: String?) -> UIImage? { library.artwork.image(for: key, size: .small) }

    private func capped<T>(_ list: [T], reserve: Int = 0) -> [T] {
        Array(list.prefix(max(1, Int(CPListTemplate.maximumItemCount) - reserve)))
    }

    // MARK: Now Playing

    private func configureNowPlaying() {
        let np = CPNowPlayingTemplate.shared
        np.isUpNextButtonEnabled = true
        np.upNextTitle = "Up Next"
        np.isAlbumArtistButtonEnabled = false
        np.add(self)
        updateNowPlayingButtons()
    }

    private func updateNowPlayingButtons() {
        let liked = library.isLiked(player.currentSongID)
        let shuffle = CPNowPlayingShuffleButton { [weak self] _ in self?.player.toggleShuffle() }
        let repeatButton = CPNowPlayingRepeatButton { [weak self] _ in self?.player.cycleRepeat() }
        let like = CPNowPlayingImageButton(image: UIImage(systemName: liked ? "heart.fill" : "heart")!) { [weak self] _ in
            _ = self?.player.toggleLikeCurrent()
            self?.updateNowPlayingButtons()
        }
        let lyrics = CPNowPlayingImageButton(image: UIImage(systemName: "quote.bubble")!) { [weak self] _ in self?.showLyrics() }
        let hide = CPNowPlayingImageButton(image: UIImage(systemName: "eye.slash")!) { [weak self] _ in self?.confirmHide() }
        CPNowPlayingTemplate.shared.updateNowPlayingButtons([shuffle, repeatButton, like, hide, lyrics])
    }

    /// Hide the playing song everywhere (asks first, so a stray tap while driving doesn't lose a song).
    private func confirmHide() {
        guard let ic = interface, let song = player.currentSong else { return }
        let alert = CPAlertTemplate(titleVariants: ["Hide “\(song.title)”?", "Hide this song?"], actions: [
            CPAlertAction(title: "Hide", style: .destructive) { [weak self] _ in
                ic.dismissTemplate(animated: true, completion: nil)
                AppServices.shared.hide(song.id)
                self?.updateNowPlayingButtons()
            },
            CPAlertAction(title: "Cancel", style: .cancel) { _ in ic.dismissTemplate(animated: true, completion: nil) }
        ])
        ic.presentTemplate(alert, animated: true, completion: nil)
    }

    private func showLyrics() {
        guard let ic = interface, ic.topTemplate !== lyricsScreen.template else { return }
        ic.pushTemplate(lyricsScreen.template, animated: true, completion: nil)
    }

    private func showNowPlaying(animated: Bool) {
        guard let ic = interface, ic.topTemplate !== CPNowPlayingTemplate.shared else { return }
        ic.pushTemplate(CPNowPlayingTemplate.shared, animated: animated, completion: nil)
    }

    /// Back out of a pushed Up Next screen; in the Now Playing tab itself there's nothing to pop.
    private func popIfPushed() {
        guard let ic = interface, (ic.templates.count) > 1 else { return }
        ic.popTemplate(animated: true, completion: nil)
    }

    private func upNextTemplate() -> CPListTemplate {
        let t = CPListTemplate(title: "Up Next", sections: upNextSections())
        t.emptyViewTitleVariants = ["Nothing queued"]
        return t
    }

    private func upNextSections() -> [CPListSection] {
        let q = player.queue
        let upNext = q.upNext.enumerated().compactMap { i, id -> CPListItem? in
            guard let s = library.song(id) else { return nil }
            let r = listItem(text: s.title, detailText: s.displayArtist, image: artwork(s.artworkKey))
            r.handler = { [weak self] _, done in self?.player.jumpToUpNext(i); self?.popIfPushed(); done() }
            return r
        }
        let rest = q.upcoming(max: 60).compactMap { e -> CPListItem? in
            guard let s = library.song(e.id) else { return nil }
            let r = listItem(text: s.title, detailText: s.displayArtist, image: artwork(s.artworkKey))
            r.handler = { [weak self] _, done in self?.player.jumpToContext(orderPosition: e.orderPosition); self?.popIfPushed(); done() }
            return r
        }
        var sections: [CPListSection] = []
        if !upNext.isEmpty { sections.append(CPListSection(items: upNext, header: "Up Next", sectionIndexTitle: nil)) }
        if !rest.isEmpty { sections.append(CPListSection(items: rest, header: "Next from \(q.source?.label ?? "Library")", sectionIndexTitle: nil)) }
        return sections
    }
}

extension CarPlayCoordinator: CPNowPlayingTemplateObserver {
    nonisolated func nowPlayingTemplateUpNextButtonTapped(_ nowPlayingTemplate: CPNowPlayingTemplate) {
        MainActor.assumeIsolated { interface?.pushTemplate(upNextTemplate(), animated: true, completion: nil) }
    }

    nonisolated func nowPlayingTemplateAlbumArtistButtonTapped(_ nowPlayingTemplate: CPNowPlayingTemplate) {
        MainActor.assumeIsolated {
            guard let s = player.currentSong, let album = library.index.album(library.index.albumID(for: s)) else { return }
            interface?.pushTemplate(trackList(title: album.name, ids: album.songIDs,
                                              source: PlaybackSource(kind: .album, label: album.name, reference: album.id)),
                                    animated: true, completion: nil)
        }
    }
}

extension CarPlayCoordinator: CPTabBarTemplateDelegate {
    /// The Now Playing tab stays a list (now playing + up next).
    nonisolated func tabBarTemplate(_ tabBarTemplate: CPTabBarTemplate, didSelect selectedTemplate: CPTemplate) {}
}

extension CarPlayCoordinator: CPSessionConfigurationDelegate {}
