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

        let pane = app.segmentedControls["settings.pane"]
        XCTAssertTrue(pane.waitForExistence(timeout: 5))
        pane.buttons["电脑"].tap()

        XCTAssertTrue(app.buttons["remote.addComputer"].waitForExistence(timeout: 3))
    }
}
