import Foundation
import SwiftUI
import Testing
import WebKit

@testable import Feral

@Suite("聊天页资源加载")
@MainActor
struct ChatWebTranscriptResourceTests {
    @Test("bundle 根目录与 ChatWeb 子目录都没有 chat.html 时解析为 nil")
    func missingPageDoesNotResolve() throws {
        let (bundle, directory) = try makeEmptyBundle()
        defer { try? FileManager.default.removeItem(at: directory) }

        #expect(ChatWebResourceResolver.chatHTMLURL(in: bundle) == nil)
    }

    @Test("chat.html 缺失时 loadPage 设置失败状态且不允许 ready")
    func missingPageMarksCoordinatorLoadFailed() throws {
        let (bundle, directory) = try makeEmptyBundle()
        defer { try? FileManager.default.removeItem(at: directory) }
        var loadFailed = false
        let binding = Binding<Bool>(
            get: { loadFailed },
            set: { loadFailed = $0 }
        )
        let coordinator = TranscriptWebViewCoordinator(
            loadFailed: binding,
            onDismissFailure: {}
        )

        let loaded = coordinator.loadPage(in: WKWebView(), bundle: bundle)

        #expect(!loaded)
        #expect(loadFailed)
        #expect(!coordinator.isReady)
        #expect(coordinator.chatURL == nil)
    }

    private func makeEmptyBundle() throws -> (Bundle, URL) {
        let directory = FileManager.default.temporaryDirectory
            .appending(path: "ChatWebResourceTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return (try #require(Bundle(path: directory.path)), directory)
    }
}
