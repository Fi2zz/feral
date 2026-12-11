import XCTest

final class ScrollBehaviorUITests: XCTestCase {
    func testStreamingScrollUpStaysPutAndReopenLandsAtBottom() throws {
        try XCTSkipUnless(
            mockIsRunning(),
            "先运行 `make mock`（:8099），再跑这个滚动 UI 用例。"
        )

        let app = XCUIApplication()
        app.launchArguments = ["-feral.home.mode", "chat"]
        app.launchEnvironment["OPENCODE_GO_BASE_URL"] = "http://127.0.0.1:8099/v1"
        app.launch()

        let input = app.buttons["composer.input"]
        XCTAssertTrue(input.waitForExistence(timeout: 5))
        input.tap()

        let field = app.textViews.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 3))
        // “闲聊”前缀让 mock 的意图分类走 NO_SEARCH，避免先跑联网搜索。
        field.typeText("闲聊 LONG")

        let send = app.buttons["composer.send"]
        XCTAssertTrue(send.waitForExistence(timeout: 3))
        send.tap()

        XCTAssertTrue(app.staticTexts["闲聊 LONG"].waitForExistence(timeout: 5))
        let earlyLine = app.staticTexts.matching(
            NSPredicate(format: "label CONTAINS %@", "LONG-LINE-003")
        ).firstMatch
        XCTAssertTrue(earlyLine.waitForExistence(timeout: 15))

        // Push and Pin：回答继续流式增长时，用户问题应钉在顶部，
        // 而不是像旧实现那样一路把视口拽到最新一行。
        Thread.sleep(forTimeInterval: 1.2)
        XCTAssertTrue(app.staticTexts["闲聊 LONG"].isHittable, "用户问题应继续留在视口里")
        XCTAssertLessThan(
            app.staticTexts["闲聊 LONG"].frame.minY,
            260,
            "用户问题应被钉在顶部附近"
        )
        XCTAssertTrue(app.buttons["回到底部"].exists, "钉住时应显示回到底部按钮")

        // 用户一拖就解除钉住：上滑翻看后面的回答后，不应再被拉回问题位置。
        for index in 0..<3 {
            let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.02, dy: 0.72))
            let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.02, dy: 0.24))
            start.press(forDuration: 0.05, thenDragTo: end)
            attach(app, name: "scroll-up-\(index)")
        }
        Thread.sleep(forTimeInterval: 1.0)
        XCTAssertTrue(app.buttons["回到底部"].exists)
        XCTAssertFalse(
            app.staticTexts["闲聊 LONG"].isHittable,
            "用户拖动后应解除钉住，不再跳回问题位置"
        )

        // 回到底部后，最后一行应可见。
        let lastLine = app.staticTexts.matching(
            NSPredicate(format: "label CONTAINS %@", "LONG-LINE-120")
        ).firstMatch
        app.buttons["回到底部"].tap()
        XCTAssertTrue(app.buttons["回到底部"].waitForNonExistence(timeout: 3))
        XCTAssertTrue(lastLine.waitForExistence(timeout: 15))
        XCTAssertTrue(lastLine.isHittable)

        // 回列表再打开同一个长会话：应直接落在底部。
        app.navigationBars.buttons.firstMatch.tap()
        let row = app.buttons.matching(
            NSPredicate(format: "label CONTAINS %@", "LONG")
        ).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        row.tap()

        let reopenedLastLine = app.staticTexts.matching(
            NSPredicate(format: "label CONTAINS %@", "LONG-LINE-120")
        ).firstMatch
        XCTAssertTrue(
            reopenedLastLine.waitForExistence(timeout: 5),
            "重新打开长会话应直接落在底部"
        )
        XCTAssertTrue(reopenedLastLine.isHittable)

        // 键盘弹出后仍应贴底，不应把最后一行顶出屏幕。
        let reopenedInput = app.buttons["composer.input"]
        XCTAssertTrue(reopenedInput.waitForExistence(timeout: 3))
        reopenedInput.tap()
        Thread.sleep(forTimeInterval: 0.8)
        attach(app, name: "reopened-keyboard")
        XCTAssertTrue(reopenedLastLine.isHittable, "键盘弹出后仍应保持底部位置")
    }

    private func mockIsRunning() -> Bool {
        guard let url = URL(string: "http://127.0.0.1:8099/v1/models") else {
            return false
        }
        var request = URLRequest(url: url)
        request.timeoutInterval = 1
        let semaphore = DispatchSemaphore(value: 0)
        var running = false
        URLSession.shared.dataTask(with: request) { _, response, _ in
            running = (response as? HTTPURLResponse)?.statusCode == 200
            semaphore.signal()
        }.resume()
        _ = semaphore.wait(timeout: .now() + 1.5)
        return running
    }

    private func attach(_ app: XCUIApplication, name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
