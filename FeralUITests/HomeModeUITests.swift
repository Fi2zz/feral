import XCTest

final class HomeModeUITests: XCTestCase {
    func testSwitchModesKeepsBothRootsAvailable() {
        let app = XCUIApplication()
        app.launchArguments = ["-feral.home.mode", "chat"]
        app.launch()

        XCTAssertTrue(app.buttons["home.mode.chat"].waitForExistence(timeout: 5))
        app.buttons["home.mode.computer"].tap()
        XCTAssertTrue(app.otherElements["remote.home"].waitForExistence(timeout: 3))

        app.buttons["home.mode.chat"].tap()
        XCTAssertTrue(app.buttons["composer.input"].waitForExistence(timeout: 3))
    }

    func testComputerModeWithoutComputerShowsAddButton() {
        let app = XCUIApplication()
        app.launchArguments = ["-feral.home.mode", "chat"]
        app.launch()

        XCTAssertTrue(app.buttons["home.mode.computer"].waitForExistence(timeout: 5))
        app.buttons["home.mode.computer"].tap()
        XCTAssertTrue(app.staticTexts["还没有电脑"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.buttons["添加电脑"].exists)
    }
}
