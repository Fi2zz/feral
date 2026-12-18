import XCTest
import UIKit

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

    func testKeyboardReturnSendsAndClearsInput() {
        let app = XCUIApplication()
        app.launchArguments = ["-feral.home.mode", "chat"]
        app.launch()

        let input = app.buttons["composer.input"]
        XCTAssertTrue(input.waitForExistence(timeout: 5))
        input.tap()
        let field = app.textViews["composer.input.field"]
        XCTAssertTrue(field.waitForExistence(timeout: 3))

        let text = "return-\(UUID().uuidString.prefix(4))"
        field.typeText(text)
        field.typeText("\n")

        // 键盘回车发送：进入会话详情并看到刚发出的消息。
        XCTAssertTrue(app.navigationBars.buttons.firstMatch.waitForExistence(timeout: 3))
        XCTAssertTrue(app.staticTexts[text].waitForExistence(timeout: 3))
        let clearedField = app.textViews["composer.input.field"]
        if clearedField.exists {
            XCTAssertEqual((clearedField.value as? String) ?? "", "")
        }
    }

    func testExpandButtonAppearsOnlyAfterTwoLines() {
        let app = XCUIApplication()
        app.launchArguments = ["-feral.home.mode", "chat"]
        app.launch()

        let input = app.buttons["composer.input"]
        XCTAssertTrue(input.waitForExistence(timeout: 5))
        input.tap()
        let field = app.textViews["composer.input.field"]
        XCTAssertTrue(field.waitForExistence(timeout: 3))
        XCTAssertFalse(app.buttons["composer.expand"].exists, "空输入框不应常驻放大按钮")

        // 30 个大写 M 在手机宽度下占两行，仍不显示放大按钮。
        field.typeText(String(repeating: "M", count: 30))
        XCTAssertTrue(app.buttons["composer.send"].waitForExistence(timeout: 3))
        Thread.sleep(forTimeInterval: 0.3)
        XCTAssertFalse(app.buttons["composer.expand"].exists, "两行以内不应显示放大按钮")

        // 超过两行后才出现。
        field.typeText(String(repeating: "M", count: 30))
        XCTAssertTrue(app.buttons["composer.expand"].waitForExistence(timeout: 3), "超过两行应显示放大按钮")

        // 删回两行后收起。
        field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 30))
        XCTAssertTrue(app.buttons["composer.expand"].waitForNonExistence(timeout: 3))
    }

    func testLongPressMenuInsertsNewline() {
        let app = XCUIApplication()
        app.launchArguments = ["-feral.home.mode", "chat"]
        app.launch()

        let input = app.buttons["composer.input"]
        XCTAssertTrue(input.waitForExistence(timeout: 5))
        input.tap()
        let field = app.textViews["composer.input.field"]
        XCTAssertTrue(field.waitForExistence(timeout: 3))
        field.typeText("line-one")

        UIPasteboard.general.string = "clipboard"
        field.press(forDuration: 1.0)
        let newlineButton = app.buttons["换行"]
        let newlineMenuItem = app.menuItems["换行"]
        XCTAssertTrue(
            newlineButton.waitForExistence(timeout: 2) || newlineMenuItem.waitForExistence(timeout: 2),
            "长按菜单应出现换行按钮"
        )
        let labels = app.menuItems.allElementsBoundByIndex.map(\.label)
        XCTAssertTrue(labels.contains("粘贴"), "系统菜单项应显示中文：\(labels)")
        XCTAssertTrue(labels.contains("选择"), "系统菜单项应显示中文：\(labels)")
        XCTAssertTrue(labels.contains("全选"), "系统菜单项应显示中文：\(labels)")
        for forbidden in ["Writing Tools", "写作工具", "AutoFill", "自动填充"] {
            XCTAssertFalse(labels.contains(forbidden), "不应出现\(forbidden)：\(labels)")
        }
        (newlineButton.exists ? newlineButton : newlineMenuItem).tap()

        XCTAssertEqual(field.value as? String, "line-one\n")
        field.typeText("line-two")
        XCTAssertEqual(field.value as? String, "line-one\nline-two")
    }

    func testExpandedEditorKeyboardReturnSends() {
        let app = XCUIApplication()
        app.launchArguments = ["-feral.home.mode", "chat"]
        app.launch()

        let input = app.buttons["composer.input"]
        XCTAssertTrue(input.waitForExistence(timeout: 5))
        input.tap()
        let field = app.textViews["composer.input.field"]
        XCTAssertTrue(field.waitForExistence(timeout: 3))
        let draft = "expanded-return-" + String(repeating: "M", count: 60)
        field.typeText(draft)

        let expand = app.buttons["composer.expand"]
        XCTAssertTrue(expand.waitForExistence(timeout: 3))
        expand.tap()
        let expandedField = app.textViews["composer.expanded.input"]
        XCTAssertTrue(expandedField.waitForExistence(timeout: 3))

        expandedField.typeText("\n")

        XCTAssertTrue(app.navigationBars.buttons.firstMatch.waitForExistence(timeout: 3))
        XCTAssertTrue(app.staticTexts[draft].waitForExistence(timeout: 3))
    }

    func testLongPressMenuOnEmptyFieldInsertsNewline() {
        let app = XCUIApplication()
        app.launchArguments = ["-feral.home.mode", "chat"]
        app.launch()

        let input = app.buttons["composer.input"]
        XCTAssertTrue(input.waitForExistence(timeout: 5))
        input.tap()
        let field = app.textViews["composer.input.field"]
        XCTAssertTrue(field.waitForExistence(timeout: 3))
        XCTAssertEqual((field.value as? String) ?? "", "")

        field.press(forDuration: 1.0)
        let newlineButton = app.buttons["换行"]
        let newlineMenuItem = app.menuItems["换行"]
        XCTAssertTrue(
            newlineButton.waitForExistence(timeout: 2) || newlineMenuItem.waitForExistence(timeout: 2),
            "空输入框长按也应出现换行按钮"
        )
        let labels = app.menuItems.allElementsBoundByIndex.map(\.label)
        for forbidden in ["Writing Tools", "写作工具", "AutoFill", "自动填充"] {
            XCTAssertFalse(labels.contains(forbidden), "空输入框菜单不应出现\(forbidden)：\(labels)")
        }
        (newlineButton.exists ? newlineButton : newlineMenuItem).tap()

        XCTAssertEqual(field.value as? String, "\n")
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
        let draft = "expand-draft-" + String(repeating: "M", count: 60)
        field.typeText(draft)

        let expand = app.buttons["composer.expand"]
        XCTAssertTrue(expand.waitForExistence(timeout: 3))
        expand.tap()

        let expandedField = app.textViews["composer.expanded.input"]
        XCTAssertTrue(expandedField.waitForExistence(timeout: 3))
        XCTAssertEqual(expandedField.value as? String, draft)

        expandedField.typeText("-more")
        app.buttons["composer.expand.close"].tap()

        XCTAssertEqual(field.value as? String, draft + "-more")

        app.buttons["composer.expand"].tap()
        let send = app.buttons["composer.expanded.send"]
        XCTAssertTrue(send.waitForExistence(timeout: 3))
        send.tap()

        XCTAssertTrue(app.navigationBars.buttons.firstMatch.waitForExistence(timeout: 3))
        XCTAssertTrue(app.staticTexts[draft + "-more"].waitForExistence(timeout: 3))
    }

    private func attach(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
