import XCTest

final class ConversationActionMenuUITests: XCTestCase {
    func testEmptyHomeHasNoConversationActions() {
        let app = XCUIApplication()
        // 命令行参数进入 UserDefaults 的参数域，让 App 从一段全新的空白会话启动。
        app.launchArguments = [
            "-feral.kimi.conversation", UUID().uuidString,
            "-feral.home.mode", "chat",
        ]
        app.launch()

        XCTAssertTrue(app.buttons["composer.input"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["会话操作"].exists)
    }
}
