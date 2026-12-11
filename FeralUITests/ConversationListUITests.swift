import XCTest

final class ConversationListUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUpWithError() throws {
        continueAfterFailure = false
        app = XCUIApplication()
        app.launchArguments = ["-feral.home.mode", "chat"]
        app.launch()
    }

    func testSendingFromHomeOpensConversation() {
        let input = app.buttons["composer.input"]
        XCTAssertTrue(input.waitForExistence(timeout: 5))
        input.tap()

        let field = app.textViews.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 3))
        let text = "home-send-\(UUID().uuidString.prefix(4))"
        field.typeText(text)

        let send = app.buttons["composer.send"]
        XCTAssertTrue(send.waitForExistence(timeout: 3))
        send.tap()

        XCTAssertTrue(app.navigationBars.buttons.firstMatch.waitForExistence(timeout: 3))
        XCTAssertTrue(app.staticTexts[text].waitForExistence(timeout: 3))
    }

    func testBackReturnsToListWithRow() {
        let input = app.buttons["composer.input"]
        XCTAssertTrue(input.waitForExistence(timeout: 5))
        input.tap()
        let field = app.textViews.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 3))
        field.typeText("home-back-\(UUID().uuidString.prefix(4))")
        let send = app.buttons["composer.send"]
        XCTAssertTrue(send.waitForExistence(timeout: 3))
        send.tap()

        XCTAssertTrue(app.navigationBars.buttons.firstMatch.waitForExistence(timeout: 3))
        app.navigationBars.buttons.firstMatch.tap()

        let row = app.buttons.matching(
            NSPredicate(format: "identifier BEGINSWITH %@", "conversationList.row.")
        ).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 3))
    }

    func testEdgeSwipeReturnsToList() {
        let input = app.buttons["composer.input"]
        XCTAssertTrue(input.waitForExistence(timeout: 5))
        input.tap()
        let field = app.textViews.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 3))
        field.typeText("swipe-\(UUID().uuidString.prefix(4))")
        let send = app.buttons["composer.send"]
        XCTAssertTrue(send.waitForExistence(timeout: 3))
        send.tap()

        XCTAssertTrue(app.navigationBars.buttons.firstMatch.waitForExistence(timeout: 3))

        let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.005, dy: 0.5))
        let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 0.5))
        start.press(forDuration: 0.05, thenDragTo: end)

        XCTAssertTrue(app.buttons["home.search"].waitForExistence(timeout: 3), "侧滑应回到会话列表")
        XCTAssertFalse(app.navigationBars.buttons.firstMatch.exists)
    }

    func testSearchResultOpensConversation() {
        let input = app.buttons["composer.input"]
        XCTAssertTrue(input.waitForExistence(timeout: 5))
        input.tap()
        let field = app.textViews.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 3))
        let text = "search-me-\(UUID().uuidString.prefix(4))"
        field.typeText(text)
        let send = app.buttons["composer.send"]
        XCTAssertTrue(send.waitForExistence(timeout: 3))
        send.tap()
        XCTAssertTrue(app.navigationBars.buttons.firstMatch.waitForExistence(timeout: 3))
        app.navigationBars.buttons.firstMatch.tap()

        app.buttons["home.search"].tap()
        let searchField = app.textFields["conversationSearch.field"]
        XCTAssertTrue(searchField.waitForExistence(timeout: 3))
        searchField.tap()
        searchField.typeText(text)

        let result = app.buttons.matching(
            NSPredicate(format: "identifier BEGINSWITH %@", "conversationSearch.result.")
        ).firstMatch
        XCTAssertTrue(result.waitForExistence(timeout: 5))
        result.tap()
        XCTAssertTrue(app.navigationBars.buttons.firstMatch.waitForExistence(timeout: 3))
    }

    func testHomeHasNoModelButton() {
        XCTAssertTrue(app.buttons["home.search"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["选择模型"].exists)
    }

    func testNewConversationFromDetailDeletesTheNewOne() {
        let input = app.buttons["composer.input"]
        XCTAssertTrue(input.waitForExistence(timeout: 5))
        input.tap()
        let field = app.textViews.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 3))
        let oldText = "old-\(UUID().uuidString.prefix(4))"
        field.typeText(oldText)
        let send = app.buttons["composer.send"]
        XCTAssertTrue(send.waitForExistence(timeout: 3))
        send.tap()

        XCTAssertTrue(app.navigationBars.buttons.firstMatch.waitForExistence(timeout: 3))

        let newChat = app.buttons["chat.newConversation"]
        XCTAssertTrue(newChat.waitForExistence(timeout: 3))
        XCTAssertTrue(newChat.isEnabled, "新会话按钮任何时候都能点")
        newChat.tap()

        XCTAssertTrue(app.navigationBars.buttons.firstMatch.waitForExistence(timeout: 3), "开新会话不应离开详情页")
        XCTAssertFalse(app.buttons["会话操作"].exists, "空白新会话没有会话操作")
        XCTAssertTrue(
            app.staticTexts[oldText].waitForNonExistence(timeout: 3),
            "新会话应该是干净的一屏"
        )

        let newInput = app.buttons["composer.input"]
        XCTAssertTrue(newInput.waitForExistence(timeout: 3))
        newInput.tap()
        let newField = app.textViews.firstMatch
        XCTAssertTrue(newField.waitForExistence(timeout: 3))
        let newText = "new-\(UUID().uuidString.prefix(4))"
        newField.typeText(newText)
        XCTAssertTrue(send.waitForExistence(timeout: 3))
        send.tap()

        XCTAssertTrue(app.staticTexts[newText].waitForExistence(timeout: 3))

        let menu = app.buttons["会话操作"]
        XCTAssertTrue(menu.waitForExistence(timeout: 3))
        menu.tap()
        app.buttons["删除"].tap()
        app.alerts.buttons["删除"].tap()

        XCTAssertTrue(app.buttons["home.search"].waitForExistence(timeout: 3), "删除后应回到列表")
        XCTAssertFalse(app.navigationBars.buttons.firstMatch.exists, "不应回到上一个会话详情")
        XCTAssertTrue(app.staticTexts[oldText].waitForExistence(timeout: 3), "旧会话还在列表里")
        XCTAssertTrue(
            app.staticTexts[newText].waitForNonExistence(timeout: 3),
            "删除的是新会话，说明路由 id 已同步"
        )
    }

    func testRootListStartsBelowTopBar() {
        let input = app.buttons["composer.input"]
        XCTAssertTrue(input.waitForExistence(timeout: 5))
        input.tap()
        let field = app.textViews.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 3))
        field.typeText("layout-\(UUID().uuidString.prefix(4))")
        let send = app.buttons["composer.send"]
        XCTAssertTrue(send.waitForExistence(timeout: 3))
        send.tap()
        XCTAssertTrue(app.navigationBars.buttons.firstMatch.waitForExistence(timeout: 3))
        app.navigationBars.buttons.firstMatch.tap()

        let search = app.buttons["home.search"]
        XCTAssertTrue(search.waitForExistence(timeout: 3))
        let header = app.staticTexts["今天"]
        XCTAssertTrue(header.waitForExistence(timeout: 3))
        XCTAssertGreaterThanOrEqual(
            header.frame.minY, search.frame.maxY,
            "列表分组标题应位于顶栏下方，而不是被顶栏盖住"
        )
    }

    func testDeletingOpenConversationReturnsHome() {
        let input = app.buttons["composer.input"]
        XCTAssertTrue(input.waitForExistence(timeout: 5))
        input.tap()
        let field = app.textViews.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 3))
        field.typeText("delete-me-\(UUID().uuidString.prefix(4))")
        let send = app.buttons["composer.send"]
        XCTAssertTrue(send.waitForExistence(timeout: 3))
        send.tap()

        XCTAssertTrue(app.buttons["会话操作"].waitForExistence(timeout: 3))
        app.buttons["会话操作"].tap()
        app.buttons["删除"].tap()
        app.alerts.buttons["删除"].tap()

        XCTAssertTrue(app.buttons["composer.input"].waitForExistence(timeout: 3))
        XCTAssertFalse(app.navigationBars.buttons.firstMatch.exists)
    }
}
