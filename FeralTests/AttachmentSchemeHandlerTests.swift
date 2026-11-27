import Foundation
import Testing
import UIKit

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
