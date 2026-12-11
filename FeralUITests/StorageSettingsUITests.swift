import XCTest

final class StorageSettingsUITests: XCTestCase {
    func testStorageSectionOpensCleanup() {
        let app = XCUIApplication()
        app.launchArguments = ["-feral.home.mode", "chat"]
        app.launch()

        let more = app.buttons["home.more"]
        XCTAssertTrue(more.waitForExistence(timeout: 5))
        more.tap()
        app.buttons["设置"].tap()

        XCTAssertTrue(app.staticTexts["存储"].waitForExistence(timeout: 3))

        // 存储分组在表单最底部，列表惰性渲染，先滚到可见。
        let clearRemote = app.buttons["storage.clearRemoteCache"]
        for _ in 0..<3 where !clearRemote.exists {
            app.swipeUp()
        }
        XCTAssertTrue(clearRemote.exists)

        let clearChat = app.buttons["storage.clearChatData"]
        for _ in 0..<3 where !clearChat.exists {
            app.swipeUp()
        }
        XCTAssertTrue(clearChat.exists)
        clearChat.tap()

        let cleanupBar = app.navigationBars["聊天数据"]
        XCTAssertTrue(cleanupBar.waitForExistence(timeout: 3))
        cleanupBar.buttons["关闭"].tap()
        XCTAssertTrue(app.navigationBars["设置"].waitForExistence(timeout: 3))
    }
}
