import XCTest

final class ConversationListDrawerUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUpWithError() throws {
        continueAfterFailure = false
        app = XCUIApplication()
        app.launch()
    }

    func testDrawerOpensAndClosesWithButtonsAndScrim() {
        openDrawerWithButton()
        closeDrawerWithButton()
        openDrawerWithButton()

        app.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.5)).tap()

        assertDrawerVisible(false)
    }

    func testDrawerOpensAndClosesWithEdgeDrags() {
        let leftEdge = app.coordinate(withNormalizedOffset: CGVector(dx: 0.01, dy: 0.5))
        let openingDestination = app.coordinate(withNormalizedOffset: CGVector(dx: 0.65, dy: 0.5))
        leftEdge.press(forDuration: 0.1, thenDragTo: openingDestination)

        assertDrawerVisible(true)
        let dismissalArea = app.buttons["conversationDrawer.dismissalArea"]
        dismissalArea.press(
            forDuration: 0.1,
            thenDragTo: app
        )

        assertDrawerVisible(false)
    }

    func testDrawerClosesWhenChatContentSwipedLeft() {
        openDrawerWithButton()

        app.buttons["conversationDrawer.dismissalArea"].press(
            forDuration: 0.1,
            thenDragTo: app
        )

        assertDrawerVisible(false)
    }

    func testDrawerClosesWhenMenuSwipedLeft() {
        openDrawerWithButton()

        app.collectionViews.firstMatch.swipeLeft()

        assertDrawerVisible(false)
    }

    func testConversationLongPressShowsDeleteAction() throws {
        openDrawerWithButton()
        let emptyState = app.staticTexts["还没有会话。问一句就有了。"]
        guard !emptyState.exists else { throw XCTSkip("需要至少一条历史会话") }
        let firstRow = app.collectionViews.buttons.firstMatch
        XCTAssertTrue(firstRow.waitForExistence(timeout: 1))

        firstRow.press(forDuration: 1)

        XCTAssertTrue(app.buttons["删除"].waitForExistence(timeout: 1))
    }

    func testConversationEllipsisShowsDeleteAction() throws {
        openDrawerWithButton()
        let actionButton = app.collectionViews.buttons["会话操作"].firstMatch
        XCTAssertTrue(actionButton.waitForExistence(timeout: 1))

        actionButton.tap()

        XCTAssertTrue(app.buttons["删除"].waitForExistence(timeout: 1))
    }

    private func openDrawerWithButton() {
        app.buttons["历史会话"].tap()
        assertDrawerVisible(true)
    }

    private func closeDrawerWithButton() {
        app.navigationBars["历史会话"].buttons["关闭历史会话"].tap()
        assertDrawerVisible(false)
    }

    private func assertDrawerVisible(_ visible: Bool) {
        let closeButton = app.navigationBars["历史会话"].buttons["关闭历史会话"]
        let predicate = NSPredicate(format: "hittable == \(visible ? "true" : "false")")
        let expectation = XCTNSPredicateExpectation(predicate: predicate, object: closeButton)
        XCTAssertEqual(XCTWaiter.wait(for: [expectation], timeout: 2), .completed)
        guard visible else { return }
        let drawer = app.navigationBars["历史会话"]
        XCTAssertEqual(drawer.frame.width, app.frame.width * 0.85, accuracy: 1)
    }
}
