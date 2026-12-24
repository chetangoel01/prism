import XCTest

/// Taps through the Apple TV app with the Siri Remote's buttons, as a person would, for tests/tv-screens.py: from Home
/// into Continue Watching's player, its transport bar and Quality menu, back out, then through the sidebar to a movie's
/// page from Movies, a book in Now Playing and a book's page from Audiobooks, a title to ask for from Discover, and Downloads. Each step's
/// picture goes to the folder TV_SHOTS names (tests/tv-screens.py passes it as TEST_RUNNER_TV_SHOTS), named in order,
/// with what had the focus in each in remote-focus.txt. The app is the one the script installed and connected, by its
/// bundle ID in TV_BUNDLE.
final class Remote: XCTestCase {
    @MainActor func testTapThrough() throws {
        continueAfterFailure = true
        let environment = ProcessInfo.processInfo.environment
        let shots = URL(filePath: environment["TV_SHOTS"] ?? NSTemporaryDirectory())
        try FileManager.default.createDirectory(at: shots, withIntermediateDirectories: true)
        let app = XCUIApplication(bundleIdentifier: environment["TV_BUNDLE"] ?? "com.example.MediaManager.tv")
        app.launchEnvironment["MEDIA_MANAGER_STATE"] = "tab:home"
        var count = 0

        func press(_ button: XCUIRemote.Button, wait seconds: UInt32 = 2) {
            XCUIRemote.shared.press(button)
            sleep(seconds)
        }

        /// What has the focus: its label, as the sidebar's tabs and the buttons name themselves.
        func focusedName() -> String {
            let element = app.descendants(matching: .any).element(matching: NSPredicate(format: "hasFocus == true"))
            guard element.exists else { return "" }
            if !element.label.isEmpty { return element.label }
            // A sidebar tab has no label of its own: its name is its text's.
            let text = element.staticTexts.firstMatch
            return text.exists ? text.label : element.identifier
        }
        var focusLog = "", frameLog = ""

        /// The picture, what had the focus and where things are; with `expecting`, what should have the focus (its
        /// name's start), so a step that didn't reach its screen fails the walk.
        func shot(_ name: String, expecting: [String] = []) {
            count += 1
            let screenshot = XCUIScreen.main.screenshot()
            let file = shots.appending(path: String(format: "remote-%02d-%@.png", count, name))
            do {
                try screenshot.pngRepresentation.write(to: file)
            } catch {
                let attachment = XCTAttachment(screenshot: screenshot)
                attachment.name = name
                attachment.lifetime = .keepAlways
                add(attachment)
            }
            // Beside the pictures, what had the focus in each, for what a picture can't show plainly.
            let focusedNow = focusedName()
            focusLog += String(format: "%02d %@: %@\n", count, name, focusedNow)
            if !expecting.isEmpty {
                XCTAssertTrue(expecting.contains { focusedNow.hasPrefix($0) }, "\(name): the focus is on \(focusedNow), not \(expecting)")
            }
            try? focusLog.write(to: shots.appending(path: "remote-focus.txt"), atomically: true, encoding: .utf8)
            // Where the screen's largest parts are, in points, for a page drawn somewhere it shouldn't be.
            let focused = app.descendants(matching: .any).element(matching: NSPredicate(format: "hasFocus == true"))
            let scrolls = app.scrollViews.allElementsBoundByIndex.prefix(4).map { "\($0.frame)" }.joined(separator: " ")
            frameLog += String(format: "%02d %@: focused %@; scroll views %@\n", count, name,
                               focused.exists ? "\(focused.frame)" : "-", scrolls)
            try? frameLog.write(to: shots.appending(path: "remote-frames.txt"), atomically: true, encoding: .utf8)
        }

        let tabs = ["Home", "Movies", "TV Shows", "Audiobooks", "Discover", "Downloads", "Search", "Settings"]

        /// Left until the sidebar has the focus (from a row's first card, or the screen's leading edge), down or up to
        /// the tab, and into it.
        func tab(_ name: String, wait seconds: UInt32 = 3) {
            for _ in 0..<12 where !tabs.contains(focusedName()) { press(.left, wait: 1) }
            XCTAssertTrue(tabs.contains(focusedName()), "The sidebar has the focus, not \(focusedName())")
            for _ in 0..<10 {
                guard let at = tabs.firstIndex(of: focusedName()), let to = tabs.firstIndex(of: name), at != to else { break }
                press(to > at ? .down : .up, wait: 1)
            }
            XCTAssertEqual(focusedName(), name, "The sidebar's \(name)")
            press(.select, wait: 2)
            // Choosing a tab folds the sidebar; if the focus stays on it, right goes into the tab.
            if tabs.contains(focusedName()) { press(.right, wait: 1) }
            sleep(seconds)
        }

        app.launch()
        XCTAssertTrue(app.buttons["Details"].waitForExistence(timeout: 20), "Home's Details")
        sleep(3)
        // The app moves the focus from the sidebar tvOS opens it with to Home's Play; if the sidebar still has it,
        // Home is chosen from there.
        if tabs.contains(focusedName()) { press(.select, wait: 2) }
        if tabs.contains(focusedName()) { press(.right, wait: 2) }
        shot("home-focus", expecting: ["Play", "Resume"])

        // Down to Continue Watching, and its first card.
        press(.down)
        shot("continue-watching")
        press(.select, wait: 10)
        shot("player")
        // The transport bar, then up to its buttons, the app's Quality menu among the system's.
        press(.select, wait: 1)
        shot("player-controls")
        press(.up, wait: 1)
        shot("player-buttons", expecting: ["Quality"])
        press(.select, wait: 2)
        shot("player-menu")
        press(.menu, wait: 1)
        press(.menu, wait: 1)
        // Down shows the system's Info panel.
        press(.select, wait: 1)
        press(.down, wait: 2)
        shot("player-info")
        // Menu closes the Info panel, hides the transport bar, then leaves the player; how many it took is logged, as
        // Skip Intro over the picture may want one more.
        var presses = 0
        while app.scrollViews.count == 0, presses < 6 {
            press(.menu, wait: 2)
            presses += 1
        }
        focusLog += "   Menu pressed \(presses) times to leave the player\n"
        XCTAssertGreaterThan(presses, 0, "The player was open")
        XCTAssertGreaterThan(app.scrollViews.count, 0, "Menu left the player")
        shot("back-home")

        // Over to the sidebar, Movies, the second poster, and its page.
        tab("Movies")
        shot("movies-tab")
        press(.right, wait: 2)
        shot("movies-focus")
        press(.select, wait: 4)
        shot("movie-page", expecting: ["Play", "Resume"])
        press(.down, wait: 2)
        shot("movie-page-down")
        press(.menu, wait: 2)
        shot("movies-back")

        // Audiobooks, and Continue Listening's second book, which plays in Now Playing.
        tab("Audiobooks")
        shot("audiobooks-tab")
        press(.right, wait: 2)
        shot("audiobooks-focus")
        press(.select, wait: 8)
        shot("now-playing", expecting: ["Pause"])
        // Up to the timeline, where right skips forward; Play/Pause pauses wherever the focus is.
        press(.up, wait: 1)
        shot("now-playing-timeline")
        press(.right, wait: 2)
        shot("now-playing-skip")
        press(.playPause, wait: 2)
        shot("now-playing-paused")
        press(.down, wait: 1)
        press(.down, wait: 1)
        shot("now-playing-menus")
        // Menu leaves Now Playing; the book stays loaded, paused.
        press(.menu, wait: 3)
        shot("audiobooks-back")
        // A book's page from Recently Added, below: Resume has the focus, its chapters under it.
        press(.down, wait: 1)
        press(.select, wait: 4)
        shot("book-page", expecting: ["Resume", "Listen"])
        press(.down, wait: 2)
        shot("book-chapters")
        press(.menu, wait: 2)

        // Discover, where the first trending title's Details has the focus, and the next with right; Details opens
        // the title's page to ask for it.
        tab("Discover", wait: 6)
        shot("discover-tab", expecting: ["Details"])
        press(.right, wait: 2)
        shot("discover-focus")
        press(.select, wait: 5)
        shot("discover-title", expecting: ["Request", "Go to", "In your library", "Partly in your library"])
        press(.down, wait: 2)
        shot("discover-title-down")
        press(.menu, wait: 2)

        // Downloads: the first one's title page, then down the list to the problem, and its choices.
        tab("Downloads", wait: 4)
        shot("downloads-tab")
        // The first, still being looked for, opens its title's page.
        press(.select, wait: 4)
        shot("downloads-title", expecting: ["Request", "Go to", "In your library", "Partly in your library"])
        press(.menu, wait: 2)
        press(.down, wait: 2)
        shot("downloads-focus")
        press(.select, wait: 2)
        shot("downloads-choices", expecting: ["Cancel"])
        press(.menu, wait: 2)
    }
}
