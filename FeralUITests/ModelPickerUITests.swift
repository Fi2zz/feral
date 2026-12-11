import XCTest

final class ModelPickerUITests: XCTestCase {
    func testModelButtonOpensPanel() {
        let app = XCUIApplication()
        app.launchArguments = ["-feral.home.mode", "chat"]
        app.launch()
        openConversation(app)

        let modelButton = app.buttons["选择模型"]
        XCTAssertTrue(modelButton.waitForExistence(timeout: 5))
        modelButton.tap()

        XCTAssertTrue(app.staticTexts["思考等级"].waitForExistence(timeout: 2))
        XCTAssertTrue(app.staticTexts["DeepSeek V4 Pro"].exists)
    }

    func testComposerHasNoThinkingOrSearchChips() {
        let app = XCUIApplication()
        app.launchArguments = ["-feral.home.mode", "chat"]
        app.launch()

        XCTAssertTrue(app.buttons["添加附件"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["深度思考"].exists)
        XCTAssertFalse(app.buttons["智能搜索"].exists)
    }

    func testSelectingModelUpdatesButtonValue() {
        let app = XCUIApplication()
        app.launchArguments = ["-feral.home.mode", "chat"]
        app.launch()
        openConversation(app)

        let modelButton = app.buttons["选择模型"]
        XCTAssertTrue(modelButton.waitForExistence(timeout: 5))
        modelButton.tap()

        let model = app.buttons["DeepSeek V4 Pro"]
        XCTAssertTrue(model.waitForExistence(timeout: 2))
        model.tap()

        let updated = app.buttons["选择模型"]
        XCTAssertTrue(updated.waitForExistence(timeout: 2))
        XCTAssertEqual(updated.value as? String, "DeepSeek V4 Pro")
    }

    /// 模型切换只在会话详情里；先发送一句进入详情。
    private func openConversation(_ app: XCUIApplication) {
        let input = app.buttons["composer.input"]
        XCTAssertTrue(input.waitForExistence(timeout: 5))
        input.tap()
        let field = app.textViews.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 3))
        field.typeText("model-picker-\(UUID().uuidString.prefix(4))")
        app.buttons["composer.send"].tap()
        XCTAssertTrue(app.navigationBars.buttons.firstMatch.waitForExistence(timeout: 3))
    }
}
