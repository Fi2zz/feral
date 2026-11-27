import Foundation
import Testing
import UIKit
import WebKit

@testable import Feral

@Suite("附件 scheme handler")
struct AttachmentSchemeHandlerTests {
    @Test("feral-attachment://<uuid> 解析出同一个 UUID")
    func parsesHostID() {
        let id = UUID()
        let url = URL(string: "feral-attachment://\(id.uuidString)")!
        #expect(AttachmentSchemeHandler.attachmentID(from: url) == id)
    }

    @Test("feral-attachment:///<uuid> 路径兜底")
    func parsesPathID() {
        let id = UUID()
        let url = URL(string: "feral-attachment:///\(id.uuidString)")!
        #expect(AttachmentSchemeHandler.attachmentID(from: url) == id)
    }

    @Test("非 feral-attachment scheme 解析为 nil")
    func rejectsForeignScheme() {
        let url = URL(string: "https://example.com")!
        #expect(AttachmentSchemeHandler.attachmentID(from: url) == nil)
    }

    @Test("长边压到 720 以内且能重新解码为 UIImage")
    func thumbnailDownscale() throws {
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: 2000, height: 1000), format: format)
        let image = renderer.image { context in
            UIColor.systemRed.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 2000, height: 1000))
        }
        let source = try #require(image.pngData())

        let thumbnail = try #require(AttachmentSchemeHandler.thumbnailData(from: source))
        let decoded = try #require(UIImage(data: thumbnail))

        let longSide = max(decoded.size.width, decoded.size.height)
        #expect(longSide > 0)
        #expect(longSide <= AttachmentSchemeHandler.maxDimension)
    }

    @Test("非图片字节返回 nil")
    func rejectsNonImageBytes() {
        #expect(AttachmentSchemeHandler.thumbnailData(from: Data("不是图片".utf8)) == nil)
    }
}

@Suite("附件 scheme task 生命周期与缓存")
@MainActor
struct AttachmentSchemeHandlerLifecycleTests {
    @Test("stop 后延迟完成的图片不能收到任何 WebKit 回调")
    func stoppedTaskCannotReceiveDelayedCallbacks() async throws {
        let id = UUID()
        let handler = AttachmentSchemeHandler()
        handler.update(images: [id: try imageData(color: .systemRed)])
        let task = FakeURLSchemeTask(id: id)
        let webView = WKWebView()

        handler.webView(webView, start: task)
        handler.webView(webView, stop: task)
        try await Task.sleep(for: .milliseconds(100))

        #expect(task.callbackCount == 0)
    }

    @Test("update 保留活跃缓存并在随后移除时驱逐，重新添加不会拿到旧图")
    func updateEvictsRemovedThumbnailCache() async throws {
        let id = UUID()
        let red = try imageData(color: .systemRed)
        let blue = try imageData(color: .systemBlue)
        let expectedBlue = try #require(AttachmentSchemeHandler.thumbnailData(from: blue))
        let handler = AttachmentSchemeHandler()
        let webView = WKWebView()

        handler.update(images: [id: red])
        let initialTask = FakeURLSchemeTask(id: id)
        handler.webView(webView, start: initialTask)
        await waitForCompletion(of: initialTask)
        #expect(initialTask.didFinishCalled)

        // 活跃 id 必须继续留在 cachedIDs 中；下一次空更新才应驱逐它。
        handler.update(images: [id: red])
        handler.update(images: [:])
        handler.update(images: [id: blue])

        let reloadedTask = FakeURLSchemeTask(id: id)
        handler.webView(webView, start: reloadedTask)
        await waitForCompletion(of: reloadedTask)

        #expect(reloadedTask.error == nil)
        #expect(reloadedTask.receivedData == expectedBlue)
    }

    private func imageData(color: UIColor) throws -> Data {
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: 32, height: 32), format: format)
        let image = renderer.image { context in
            color.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 32, height: 32))
        }
        return try #require(image.pngData())
    }

    private func waitForCompletion(of task: FakeURLSchemeTask) async {
        for _ in 0..<100 where !task.didFinishCalled && task.error == nil {
            try? await Task.sleep(for: .milliseconds(10))
        }
        #expect(task.didFinishCalled || task.error != nil)
    }
}

@MainActor
private final class FakeURLSchemeTask: NSObject, WKURLSchemeTask {
    let request: URLRequest
    private(set) var responses: [URLResponse] = []
    private(set) var receivedData = Data()
    private(set) var didFinishCalled = false
    private(set) var error: Error?

    var callbackCount: Int {
        responses.count + (receivedData.isEmpty ? 0 : 1) + (didFinishCalled ? 1 : 0) + (error == nil ? 0 : 1)
    }

    init(id: UUID) {
        request = URLRequest(url: URL(string: "feral-attachment://\(id.uuidString)")!)
    }

    func didReceive(_ response: URLResponse) {
        responses.append(response)
    }

    func didReceive(_ data: Data) {
        receivedData.append(data)
    }

    func didFinish() {
        didFinishCalled = true
    }

    func didFailWithError(_ error: Error) {
        self.error = error
    }
}
