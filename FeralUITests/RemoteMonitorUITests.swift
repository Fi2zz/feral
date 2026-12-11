import XCTest

final class RemoteMonitorUITests: XCTestCase {
    func testComputersMoveToSettings() {
        let app = XCUIApplication()
        app.launchArguments = ["-feral.home.mode", "chat"]
        app.launch()

        let more = app.buttons["home.more"]
        XCTAssertTrue(more.waitForExistence(timeout: 5))
        more.tap()
        app.buttons["设置"].tap()

        XCTAssertTrue(app.buttons["remote.addComputer"].waitForExistence(timeout: 3))
    }
}
