import XCTest

/// Walks a brand-new install through every first-run path and saves a screenshot at each step.
/// Run by .github/workflows/screenshots.yml on a fresh simulator (songs pre-placed in Files › On My iPhone › Music).
final class WelcomeScreens: XCTestCase {
    var app: XCUIApplication!
    var n = 0
    lazy var dir: URL = {
        let p = ProcessInfo.processInfo.environment["SCREENS_DIR"] ?? "/tmp/screens"
        let u = URL(fileURLWithPath: p); try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true); return u
    }()

    override func setUp() { continueAfterFailure = true; app = XCUIApplication() }

    func shot(_ name: String, wait: Double = 1.2) {
        Thread.sleep(forTimeInterval: wait)
        n += 1
        let file = String(format: "%@-%02d-%@", prefix, n, name)
        try? XCUIScreen.main.screenshot().pngRepresentation.write(to: dir.appendingPathComponent(file + ".png"))
        try? app.debugDescription.write(to: dir.appendingPathComponent("tree-" + file + ".txt"), atomically: true, encoding: .utf8)
        let a = XCTAttachment(screenshot: XCUIScreen.main.screenshot()); a.name = file; a.lifetime = .keepAlways; add(a)
    }
    var prefix = "A"

    func tapFirst(_ labels: [String], timeout: Double = 6) -> Bool {
        let end = Date().addingTimeInterval(timeout)
        while Date() < end {
            for l in labels {
                for q in [app.buttons[l], app.staticTexts[l], app.cells[l], app.otherElements[l]] where q.exists && q.isHittable { q.tap(); return true }
                let m = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH %@", l)).firstMatch
                if m.exists && m.isHittable { m.tap(); return true }
            }
            Thread.sleep(forTimeInterval: 0.4)
        }
        return false
    }

    func welcome(_ title: String) -> XCUIElement { app.descendants(matching: .any)["welcome." + title] }

    func backToHome() {
        _ = tapFirst(["Cancel", "Close", "Done"], timeout: 2)
        if app.tabBars.buttons["Home"].exists { app.tabBars.buttons["Home"].tap() } else { _ = tapFirst(["Home"], timeout: 2) }
        Thread.sleep(forTimeInterval: 0.8)
    }

    /// In the system file picker: Browse › On My iPhone › Music.
    func openMusicInPicker() {
        _ = tapFirst(["Browse"], timeout: 4)
        _ = tapFirst(["On My iPhone"], timeout: 4)
        _ = tapFirst(["Music"], timeout: 4)
    }

    // A: welcome, each option's first screen, Settings › Library, then Import songs all the way through
    func testA_ImportSongs() {
        prefix = "A"
        app.launch()
        _ = welcome("Import songs").waitForExistence(timeout: 20)
        shot("welcome", wait: 2)
        app.swipeUp(); shot("welcome-scrolled"); app.swipeDown()

        // From your PC
        if welcome("From Da Barre on your PC").waitForExistence(timeout: 5) { welcome("From Da Barre on your PC").tap() }
        shot("from-pc-sheet", wait: 2)
        app.swipeUp(); shot("from-pc-sheet-scrolled")
        if tapFirst(["Scan the code", "Scan code", "Scan"], timeout: 3) { shot("from-pc-scan", wait: 2); _ = tapFirst(["Cancel", "Close", "Done"], timeout: 3) }
        if tapFirst(["Choose a share file", "Choose file", "Open a share file", "Pick a file"], timeout: 3) { shot("from-pc-choose-file", wait: 2); _ = tapFirst(["Cancel"], timeout: 3) }
        backToHome()

        // Free music
        if welcome("Try free music").waitForExistence(timeout: 5) { welcome("Try free music").tap() }
        shot("free-music", wait: 2)
        app.swipeUp(); shot("free-music-scrolled")
        backToHome()

        // Add a music folder: just the picker here (test B finishes it)
        if welcome("Add a music folder").waitForExistence(timeout: 5) { welcome("Add a music folder").tap() }
        shot("add-folder-picker", wait: 2.5)
        openMusicInPicker(); shot("add-folder-picker-music")
        _ = tapFirst(["Cancel"], timeout: 3)
        Thread.sleep(forTimeInterval: 1)

        // Settings › Library on a fresh install
        if app.tabBars.buttons["Settings"].exists { app.tabBars.buttons["Settings"].tap() } else { _ = tapFirst(["Settings"]) }
        shot("settings", wait: 1.5)
        if tapFirst(["Library & folders", "Library"], timeout: 4) { shot("settings-library") }
        backToHome()

        // Import songs, all the way
        if welcome("Import songs").waitForExistence(timeout: 5) { welcome("Import songs").tap() }
        shot("import-picker", wait: 2.5)
        openMusicInPicker(); shot("import-picker-music")
        for name in ["Morning Drive", "Golden Hour", "Night Swim"] { _ = tapFirst([name], timeout: 3) }
        shot("import-picker-selected")
        _ = tapFirst(["Open", "Done"], timeout: 4)
        shot("import-progress", wait: 0.6)
        shot("home-after-import", wait: 4)
        app.swipeUp(); shot("home-after-import-scrolled")
        if app.tabBars.buttons["Library"].exists { app.tabBars.buttons["Library"].tap(); shot("library-after-import", wait: 1.5) }
    }

    // B: fresh install again, Add a music folder all the way
    func testB_AddFolder() {
        prefix = "B"
        app.launch()
        _ = welcome("Add a music folder").waitForExistence(timeout: 20)
        welcome("Add a music folder").tap()
        shot("folder-picker", wait: 2.5)
        _ = tapFirst(["Browse"], timeout: 4)
        _ = tapFirst(["On My iPhone"], timeout: 4)
        shot("folder-picker-on-my-iphone")
        // select the Music folder itself (long-press would open it; a folder picker selects with Open)
        _ = tapFirst(["Music"], timeout: 4)
        shot("folder-picker-in-music")
        _ = tapFirst(["Open", "Done"], timeout: 4)
        shot("folder-adding", wait: 0.6)
        shot("home-after-folder", wait: 5)
        if app.tabBars.buttons["Settings"].exists {
            app.tabBars.buttons["Settings"].tap()
            if tapFirst(["Library & folders", "Library"], timeout: 4) { shot("settings-library-after-folder") }
        }
    }
}
