import XCTest

/// Taps through the Apple TV app with the Siri Remote's buttons, as a person would, for tests/tv-screens.py: from Home
/// into Continue Watching's player, its transport bar and Quality menu, back out, then to a movie's page from the
/// Movies tab. Each step's picture goes to the folder TV_SHOTS names (tests/tv-screens.py passes it as
/// TEST_RUNNER_TV_SHOTS), named in order. The app is the one the script installed and connected, by its bundle ID in
/// TV_BUNDLE.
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

        func shot(_ name: String) {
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
        }

        app.launch()
        XCTAssertTrue(app.buttons["Details"].waitForExistence(timeout: 20), "Home's Details")
        sleep(3)
        shot("home-focus")

        // Down to Continue Watching, and its first card.
        press(.down)
        shot("continue-watching")
        press(.select, wait: 10)
        shot("player")
        // The transport bar, then up to its buttons, the app's Quality menu among the system's.
        press(.select, wait: 1)
        shot("player-controls")
        press(.up, wait: 1)
        shot("player-buttons")
        press(.select, wait: 2)
        shot("player-menu")
        press(.menu, wait: 1)
        press(.menu, wait: 1)
        // Down shows the system's Info panel.
        press(.select, wait: 1)
        press(.down, wait: 2)
        shot("player-info")
        press(.menu, wait: 1)
        press(.menu, wait: 1)
        press(.menu, wait: 3)
        shot("back-home")

        // Up to the tabs, over to Movies, down into the first poster, and its page.
        press(.up)
        press(.up)
        press(.right, wait: 2)
        shot("movies-tab")
        press(.down, wait: 2)
        shot("movies-focus")
        press(.select, wait: 4)
        shot("movie-page")
        press(.down, wait: 2)
        shot("movie-page-down")
        press(.menu, wait: 2)
        shot("movies-back")
    }
}
