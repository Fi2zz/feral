import SwiftUI
import Testing
import UIKit

@testable import Feral

@Suite("Computer 会话页输入框焦点")
@MainActor
struct RemoteSessionFocusTests {
    @Test("断开前聚焦过，重连后不应自动聚焦输入框")
    func reconnectAfterFocusDoesNotRefocus() async throws {
        let api = FakeRemoteAPI()
        let session = RemoteSession(
            id: "s1", projectID: "p1", title: "S", directory: "/work/p1",
            updatedAt: .init(), idleMilliseconds: nil, viewedMilliseconds: nil,
            model: nil, parentID: nil
        )
        api.infoHandler = { _, _ in RemoteServerInfo(version: "1", pid: 1, urls: nil) }
        api.sessionsHandler = { _ in [session] }
        api.activeHandler = { _ in ["s1"] }
        api.messagesHandler = { _, _, _ in RemoteMessagesPage(messages: []) }
        api.eventsHandler = { _ in AsyncThrowingStream { _ in } }
        let server = RemoteServer(name: "Mac", url: "http://192.168.1.2:4096", token: "tok")
        let store = RemoteMonitorStore(
            server: server, api: api, persistServer: { _ in }, sleep: { _ in }
        )
        await store.connect()
        await store.select("s1")

        let controller = UIHostingController(
            rootView: NavigationStack { RemoteSessionView(store: store, session: session) }
        )
        let scene = try #require(
            UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        )
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        window.rootViewController = controller
        window.isHidden = false
        controller.view.layoutIfNeeded()
        defer {
            for field in Self.textViews(in: controller.view) { field.resignFirstResponder() }
            controller.view.endEditing(true)
            store.disconnect()
            window.rootViewController = nil
            window.isHidden = true
            window.windowScene = nil
        }

        try await waitUntil { !Self.textViews(in: controller.view).isEmpty }
        let field = try #require(Self.textViews(in: controller.view).first)
        #expect(field.becomeFirstResponder())
        try await waitUntil { field.isFirstResponder }

        await store.setVisible(false)
        try await Task.sleep(for: .milliseconds(150))
        await store.setVisible(true)
        try await waitUntil { store.phase == .connected }
        try await Task.sleep(for: .milliseconds(300))

        let reopened = Self.textViews(in: controller.view)
        #expect(!reopened.isEmpty)
        #expect(reopened.allSatisfy { !$0.isFirstResponder })
    }

    private func waitUntil(_ condition: () -> Bool) async throws {
        for _ in 0..<200 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        Issue.record("等待条件超时")
    }

    private static func textViews(in view: UIView) -> [UITextView] {
        (view as? UITextView).map { [$0] } ?? []
            + view.subviews.flatMap { textViews(in: $0) }
    }
}
