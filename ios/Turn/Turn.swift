import XCTest

/// Turns the simulator for tests/phone-screens.py, as simctl can't: the iPad app follows the device, and its pictures
/// are mostly landscape. The orientation stays after the test ends.
final class Turn: XCTestCase {
    @MainActor func testLandscape() { XCUIDevice.shared.orientation = .landscapeLeft }
    @MainActor func testPortrait() { XCUIDevice.shared.orientation = .portrait }
}
