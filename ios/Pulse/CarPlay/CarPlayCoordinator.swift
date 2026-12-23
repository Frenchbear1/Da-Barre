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
    /// Covers layout, folders: "rows" = one row per folder (tap its name for everything inside);
    /// "levels" = just the folder covers, tap one to see what's inside.
    private var folderLevels: Bool { UserDefaults.standard.string(forKey: "carplay.folders") == "levels" }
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
    private var lastLayout: String? = (UserDefaults.standard.string(forKey: "carplay.layout") ?? "") + "|" + (UserDefaults.standard.string(forKey: "carplay.folders") ?? "")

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
                let now = (UserDefaults.standard.string(forKey: "carplay.layout") ?? "") + "|" + (UserDefaults.standard.string(forKey: "carplay.folders") ?? "")
                guard now != self.lastLayout else { return }   // ignore every other setting
                self.lastLayout = now
                self.scheduleRefresh()
            }
        }
        Task {
            await services.start()   // CarPlay can launch Pulse before the phone UI ever opens
            rebuildAll()
            if player.currentSongID != nil { showNowPlaying(animated: false) }
            #if DEBUG
            await runDemo()
            #endif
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
            if !covers.isEmpty { sections.append(coverSection("Recent playlists", covers)) }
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
        if item.isFolder && coversLayout {
            // covers inside the folder too: Play / Shuffle / Mix, then its playlists (and subfolders) as cover rows
            let kids = library.db.children(of: item.rawID).compactMap(cover(for:))
            var sections = [CPListSection(items: ids.isEmpty ? [] : playShuffleRows(ids, source: source))]
            if !kids.isEmpty { sections.append(coverSection("Playlists", kids)) }
            t = CPListTemplate(title: name, sections: sections)
        } else if item.isFolder {
            t = CPListTemplate(title: name, sections: [CPListSection(items: (ids.isEmpty ? [] : playShuffleRows(ids, source: source)) + (folderItems(in: item.rawID) as [any CPListTemplateItem]))])
        } else {
            t = trackList(title: name, ids: ids, source: source)
        }
        library.noteOpened(item)
        push(t)
    }

    // MARK: Cover rows (horizontal, scrollable) and Play | Shuffle

    private struct Cover { let name: String; let image: UIImage; let open: () -> Void }

    /// One line of covers. `title` nil = no heading at all: the older initializers always draw one, so an
    /// empty title showed up as a stray ">" that pushed the covers down.
    private func coverRow(_ title: String?, _ covers: [Cover], wraps: Bool) -> CPListImageRowItem {
        let row: CPListImageRowItem
        if #available(iOS 26.0, *) {
            row = CPListImageRowItem(text: title, elements: covers.map { CPListImageRowItemRowElement(image: $0.image, title: $0.name, subtitle: nil) },
                                     allowsMultipleLines: wraps)
        } else {
            row = CPListImageRowItem(text: title ?? "", images: covers.map(\.image), imageTitles: covers.map(\.name))
        }
        row.listImageRowHandler = { _, index, done in
            if covers.indices.contains(index) { covers[index].open() }
            done()
        }
        return row
    }

    /// Full lines of covers: 6 fit across a wide car screen, 4 across a normal one.
    private var coversPerLine: Int {
        guard let b = UIScreen.screens.first(where: { $0.traitCollection.userInterfaceIdiom == .carPlay })?.bounds, b.height > 0 else { return 6 }
        return b.width / b.height > 2.1 ? 6 : 4
    }

    /// A grid of covers under one plain section heading (no ">", nothing to tap there). Split into short rows:
    /// one very long image row breaks scrolling in CarPlay.
    private func coverSection(_ title: String, _ covers: [Cover]) -> CPListSection {
        let per = max(1, min(coversPerLine, Int(CPMaximumNumberOfGridImages)))
        let covers = Array(covers.prefix(per * 10))   // keep artwork memory sane in the car
        let rows = stride(from: 0, to: covers.count, by: per).map { coverRow(nil, Array(covers[$0..<min(covers.count, $0 + per)]), wraps: true) }
        return CPListSection(items: rows, header: title, sectionIndexTitle: nil)
    }

    private func cover(for item: LibraryItemID) -> Cover? {
        let name = library.db.name(of: item)
        guard !name.isEmpty else { return nil }
        let img = artwork(library.artworkKey(for: item)) ?? UIImage(systemName: item.isFolder ? "folder.fill" : "music.note.list")!
        return Cover(name: name, image: img) { [weak self] in self?.openItem(item) }
    }

    /// Playlists tab in cover mode.
    ///  - rows (default): top-level playlists, then ONE row per folder; tap the folder's name for all of it.
    ///  - levels: top-level playlists, then the folders as covers; tap a folder to see inside (Back returns).
    private func playlistCoverSections() -> [CPListSection] {
        let top = library.db.children(of: nil)
        var sections: [CPListSection] = []
        let loose = top.filter { !$0.isFolder }.compactMap(cover(for:))
        if folderLevels {
            if !loose.isEmpty { sections.append(coverSection("Playlists", loose)) }
            let folders = top.filter(\.isFolder).compactMap(cover(for:))
            if !folders.isEmpty { sections.append(coverSection("Folders", folders)) }
            return sections
        }
        if !loose.isEmpty { sections.append(coverSection("Playlists", loose)) }
        for folder in top where folder.isFolder {
            let kids = library.db.children(of: folder.rawID).compactMap(cover(for:))
            guard !kids.isEmpty else { continue }
            // the heading is the way into the folder, with CarPlay's own ">" next to the name
            let row = coverRow(library.db.name(of: folder), Array(kids.prefix(max(3, min(8, Int(CPMaximumNumberOfGridImages))))), wraps: false)
            row.handler = { [weak self] _, done in self?.openItem(folder); done() }
            sections.append(CPListSection(items: [row]))
        }
        return sections
    }

    /// Play / Shuffle / Mix at the top of a song list: one slim row of buttons (iOS 26), or a slim row each before that.
    private func playShuffleRows(_ ids: [SongID], source: PlaybackSource) -> [any CPListTemplateItem] {
        struct Action { let title: String; let symbol: String; let run: () -> Void }
        var actions = [
            Action(title: "Play", symbol: "play.fill") { [weak self] in self?.player.play(ids, startingAt: 0, from: source) },
            Action(title: "Shuffle", symbol: "shuffle") { [weak self] in self?.player.play(ids, from: source, shuffle: true) }
        ]
        // Mix: playlists and folders play as one continuous DJ-style set
        if ids.count > 1, [.playlist, .folder].contains(source.kind), let ref = source.reference {
            actions.append(Action(title: "Mix", symbol: "dial.medium.fill") { [weak self] in
                guard let self else { return }
                MixStore.shared.play(itemID: ref, library: self.library, player: self.player)
            })
        }
        if #available(iOS 26.0, *) {
            let row = CPListImageRowItem(text: nil, condensedElements: actions.map {
                CPListImageRowItemCondensedElement(image: .carTile($0.symbol), imageShape: .roundedRectangle, title: $0.title, subtitle: nil, accessorySymbolName: nil)
            }, allowsMultipleLines: true)
            row.listImageRowHandler = { [weak self] _, index, done in
                if actions.indices.contains(index) { actions[index].run(); self?.showNowPlaying(animated: true) }
                done()
            }
            return [row]
        }
        return actions.map { a in
            let r = listItem(text: a.title, detailText: nil, image: UIImage(systemName: a.symbol))
            r.handler = { [weak self] _, done in a.run(); self?.showNowPlaying(animated: true); done() }
            return r
        }
    }

    // MARK: Track lists

    private func trackList(title: String, ids: [SongID], source: PlaybackSource) -> CPListTemplate {
        let top = ids.isEmpty ? [] : playShuffleRows(ids, source: source)
        let rows: [any CPListTemplateItem] = capped(ids, reserve: top.count).enumerated().compactMap { i, id in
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
                    self.push(self.trackList(title: a.name, ids: a.songIDs, source: PlaybackSource(kind: .album, label: a.name, reference: a.id)))
                }
            }
            return CPListTemplate(title: "Albums", sections: [coverSection("Albums", covers)])
        }
        let rows = capped(library.index.albums).map { a -> CPListItem in
            let r = listItem(text: a.name, detailText: a.artist, image: artwork(a.artworkKey))
            r.accessoryType = .disclosureIndicator
            r.handler = { [weak self] _, done in
                guard let self else { done(); return }
                self.push(self.trackList(title: a.name, ids: a.songIDs, source: PlaybackSource(kind: .album, label: a.name, reference: a.id)))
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
                    self.push(self.trackList(title: a.name, ids: ids, source: PlaybackSource(kind: .artist, label: a.name, reference: a.id)))
                }
            }
            return CPListTemplate(title: "Artists", sections: [coverSection("Artists", covers)])
        }
        let rows = capped(library.index.artists).map { a -> CPListItem in
            let r = listItem(text: a.name, detailText: "\(a.songIDs.count) songs", image: artwork(a.artworkKey))
            r.accessoryType = .disclosureIndicator
            r.handler = { [weak self] _, done in
                guard let self else { done(); return }
                let ids = a.songIDs.sorted { (self.library.db.playCounts[$0] ?? 0) > (self.library.db.playCounts[$1] ?? 0) }
                self.push(self.trackList(title: a.name, ids: ids, source: PlaybackSource(kind: .artist, label: a.name, reference: a.id)))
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
            if let t = make() { self?.push(t) }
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
    /// A list screen, not a CPAlertTemplate: some cars only have room for one alert button and drop the
    /// rest, so the alert came up with Cancel and no way to actually hide.
    private func confirmHide() {
        guard let song = player.currentSong else { return }
        let hide = CPListItem(text: "Hide “\(song.title)”", detailText: "You can undo this on your iPhone", image: .carTile("eye.slash.fill"))
        hide.handler = { [weak self] _, done in
            AppServices.shared.hide(song.id)
            self?.popIfPushed()
            self?.updateNowPlayingButtons()
            done()
        }
        let keep = CPListItem(text: "Keep it", detailText: "Go back to the song", image: .carTile("xmark"))
        keep.handler = { [weak self] _, done in self?.popIfPushed(); done() }
        push(CPListTemplate(title: "Hide song?", sections: [CPListSection(items: [hide, keep])]))
    }

    /// CarPlay allows audio apps 5 screens deep and won't show the same one twice: go back to one that's
    /// already open, and make room when the stack is full.
    private func push(_ t: CPTemplate, animated: Bool = true) {
        guard let ic = interface, ic.topTemplate !== t else { return }
        if ic.templates.contains(where: { $0 === t }) { ic.pop(to: t, animated: animated, completion: nil); return }
        guard ic.templates.count >= 5 else { ic.pushTemplate(t, animated: animated, completion: nil); return }
        ic.popToRootTemplate(animated: false) { [weak self] _, _ in
            Task { @MainActor in self?.interface?.pushTemplate(t, animated: animated, completion: nil) }
        }
    }

    /// The car's full Now Playing screen is up. Changing the artist line there makes CarPlay redraw the
    /// player buttons (the shuffle / repeat highlight flashes), so lyrics stay off the card while it shows.
    var nowPlayingOnScreen: Bool { interface?.topTemplate === CPNowPlayingTemplate.shared }

    private func showLyrics() {
        push(lyricsScreen.template)
    }

    private func showNowPlaying(animated: Bool) {
        push(CPNowPlayingTemplate.shared, animated: animated)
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
        MainActor.assumeIsolated { push(upNextTemplate()) }
    }

    nonisolated func nowPlayingTemplateAlbumArtistButtonTapped(_ nowPlayingTemplate: CPNowPlayingTemplate) {
        MainActor.assumeIsolated {
            guard let s = player.currentSong, let album = library.index.album(library.index.albumID(for: s)) else { return }
            push(trackList(title: album.name, ids: album.songIDs, source: PlaybackSource(kind: .album, label: album.name, reference: album.id)))
        }
    }
}

extension CarPlayCoordinator: CPTabBarTemplateDelegate {
    /// The Now Playing tab stays a list (now playing + up next).
    nonisolated func tabBarTemplate(_ tabBarTemplate: CPTabBarTemplate, didSelect selectedTemplate: CPTemplate) {}
}

extension CarPlayCoordinator: CPSessionConfigurationDelegate {}

#if DEBUG
/// Simulator only (.github/workflows/carplay.yml): fills an empty library with test playlists and steps
/// through the CarPlay screens so they can be photographed.
extension CarPlayCoordinator {
    func runDemo() async {
        guard ProcessInfo.processInfo.environment["CARPLAY_DEMO"] == "1" else { return }
        func step(_ n: String) async { NSLog("CARPLAY_DEMO step %@ depth %d", n, interface?.templates.count ?? -1); try? await Task.sleep(for: .seconds(9)) }
        await services.library.rescanAll()
        let ids = services.library.db.songs.values.sorted { $0.title < $1.title }.map(\.id)
        NSLog("CARPLAY_DEMO songs %d", ids.count)
        guard ids.count >= 4 else { return }
        NSLog("CARPLAY_DEMO screens %@ per line %d grid max %d", UIScreen.screens.map { "\($0.bounds.size) @\($0.scale) idiom \($0.traitCollection.userInterfaceIdiom.rawValue)" }.joined(separator: ", "), coversPerLine, Int(CPMaximumNumberOfGridImages))
        UserDefaults.standard.set("covers", forKey: "carplay.layout")
        UserDefaults.standard.set("rows", forKey: "carplay.folders")
        var folder = ""
        if let old = services.library.db.children(of: nil).first(where: { $0.isFolder && services.library.db.name(of: $0) == "Christian" }) { folder = old.rawID }
        else { services.library.mutate { db in
            let f = db.createFolder(named: "Christian"); folder = f.id
            for i in 0..<9 { _ = db.createPlaylist(named: "Worship \(i + 1)", in: f.id, songIDs: [ids[i % ids.count], ids[(i + 1) % ids.count]]) }
            let w = db.createFolder(named: "Workout")
            for i in 0..<3 { _ = db.createPlaylist(named: "Gym \(i + 1)", in: w.id, songIDs: [ids[(i + 3) % ids.count], ids[i]]) }
            for i in 0..<3 { _ = db.createPlaylist(named: "Loose \(i + 1)", songIDs: [ids[(i + 2) % ids.count], ids[i % ids.count]]) }
        } }
        try? await Task.sleep(for: .seconds(3))
        guard let tabs = interface?.rootTemplate as? CPTabBarTemplate else { NSLog("CARPLAY_DEMO no tabs"); return }
        if #available(iOS 17.0, *) { tabs.selectTemplate(at: 1) }
        await step("1-playlists-rows")
        UserDefaults.standard.set("levels", forKey: "carplay.folders")
        await step("2-playlists-folder-covers")
        openItem(.folder(folder)); await step("3-folder")
        if let p = services.library.db.children(of: folder).first { openItem(p) }
        await step("4-playlist")
        if #available(iOS 26.0, *) {   // the other one-line button style, to compare
            NSLog("CARPLAY_DEMO header buttons max %d size %@", CPListTemplate.maximumHeaderGridButtonCount, "\(CPListTemplate.maximumGridButtonImageSize)")
            let b = [("Play", "play.fill"), ("Shuffle", "shuffle"), ("Mix", "dial.medium.fill")].map { t in CPGridButton(titleVariants: [t.0], image: .carTile(t.1)) { _ in } }
            let rows = ids.compactMap { id in services.library.song(id).map { CPListItem(text: $0.title, detailText: $0.artist) } }
            push(CPListTemplate(title: "Header buttons", sections: [CPListSection(items: rows)], assistantCellConfiguration: nil, headerGridButtons: b), animated: false)
            await step("4b-header-buttons")
            popIfPushed()
        }
        player.play(ids, startingAt: 0, from: PlaybackSource(kind: .songs, label: "All"))
        showNowPlaying(animated: false); await step("5-now-playing")
        confirmHide(); await step("6-hide")
        popIfPushed()
        showLyrics(); await step("7-lyrics")
        _ = try? await interface?.popToRootTemplate(animated: false)
        if #available(iOS 17.0, *) { tabs.selectTemplate(at: 0) }
        await step("8-recents")
        NSLog("CARPLAY_DEMO done")
    }
}
#endif
