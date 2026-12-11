import XCTest

final class ComposerUITests: XCTestCase {
    func testComposerStates() {
        let app = XCUIApplication()
        app.launchArguments = ["-feral.home.mode", "chat"]
        app.launch()

        let input = app.buttons["composer.input"]
        XCTAssertTrue(input.waitForExistence(timeout: 5))
        attach("composer-1-unfocused")

        input.tap()
        let field = app.textViews.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 3))
        Thread.sleep(forTimeInterval: 0.4)
        attach("composer-2-focused")

        field.typeText("hello")
        let send = app.buttons["composer.send"]
        XCTAssertTrue(send.waitForExistence(timeout: 3))
        XCTAssertTrue(send.isEnabled)
        Thread.sleep(forTimeInterval: 0.4)
        attach("composer-3-content")
    }

    func testReturnInsertsNewlineInsteadOfSending() {
        let app = XCUIApplication()
        app.launchArguments = ["-feral.home.mode", "chat"]
        app.launch()

        let input = app.buttons["composer.input"]
        XCTAssertTrue(input.waitForExistence(timeout: 5))
        input.tap()
        let field = app.textViews.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 3))

        field.typeText("line-one\nline-two")
        // 回车没有发送：仍停在列表页，发送按钮还在。
        XCTAssertTrue(app.buttons["composer.send"].waitForExistence(timeout: 2))
        XCTAssertFalse(app.navigationBars.buttons.firstMatch.exists)
        XCTAssertEqual(field.value as? String, "line-one\nline-two")
    }

    func testExpandEditorKeepsDraftAndSends() {
        let app = XCUIApplication()
        app.launchArguments = ["-feral.home.mode", "chat"]
        app.launch()

        let input = app.buttons["composer.input"]
        XCTAssertTrue(input.waitForExistence(timeout: 5))
        input.tap()
        let field = app.textViews["composer.input.field"]
        XCTAssertTrue(field.waitForExistence(timeout: 3))
        field.typeText("expand-draft")

        let expand = app.buttons["composer.expand"]
        XCTAssertTrue(expand.waitForExistence(timeout: 3))
        expand.tap()

        let expandedField = app.textViews["composer.expanded.input"]
        XCTAssertTrue(expandedField.waitForExistence(timeout: 3))
        XCTAssertEqual(expandedField.value as? String, "expand-draft")

        expandedField.typeText("-more")
        app.buttons["composer.expand.close"].tap()

        XCTAssertEqual(field.value as? String, "expand-draft-more")

        app.buttons["composer.expand"].tap()
        let send = app.buttons["composer.expanded.send"]
        XCTAssertTrue(send.waitForExistence(timeout: 3))
        send.tap()

        XCTAssertTrue(app.navigationBars.buttons.firstMatch.waitForExistence(timeout: 3))
        XCTAssertTrue(app.staticTexts["expand-draft-more"].waitForExistence(timeout: 3))
    }

    private func attach(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
