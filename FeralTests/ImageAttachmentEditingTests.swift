import Foundation
import Testing

@testable import Feral

@Suite("图片编辑队列")
struct ImageEditorQueueTests {
    @Test("按顺序给出当前项，每次推进只前进一步")
    func advancesInOrder() {
        var queue = ImageEditorQueue(["a", "b", "c"])
        #expect(queue.current == "a")
        let second = queue.advance()
        #expect(second == "b")
        let third = queue.advance()
        #expect(third == "c")
        let finished = queue.advance()
        #expect(finished == nil)
        let stillFinished = queue.advance()
        #expect(stillFinished == nil)
        #expect(queue.current == nil)
    }

    @Test("空队列直接结束")
    func emptyQueueIsFinished() {
        var queue = ImageEditorQueue<Int>()
        #expect(queue.current == nil)
        let next = queue.advance()
        #expect(next == nil)
    }
}

@Suite("替换图片附件")
struct PendingAttachmentReplacementTests {
    @Test("保留原附件 id 与顺序，更新图片数据和类型")
    func replacesPreservingIDAndOrder() {
        let first = PendingAttachment.image(data: Data([1]), mimeType: "image/jpeg")
        let second = PendingAttachment.image(data: Data([2]), mimeType: "image/jpeg")
        let replacement = PendingAttachment.image(data: Data([9, 8]), mimeType: "image/png")
        var items = [first, second]

        let replaced = items.replaceImage(id: first.id, with: replacement)
        #expect(replaced)
        #expect(items.map(\.id) == [first.id, second.id])
        guard case .image(let id, let data, let mimeType) = items[0] else {
            Issue.record("应当还是图片附件")
            return
        }
        #expect(id == first.id)
        #expect(data == Data([9, 8]))
        #expect(mimeType == "image/png")
    }

    @Test("文本附件和找不到的 id 不改列表，也不会复活附件")
    func ignoresTextAndMissingIDs() {
        let image = PendingAttachment.image(data: Data([1]), mimeType: "image/jpeg")
        let text = PendingAttachment.textFile(name: "a.txt", text: "hi")
        let replacement = PendingAttachment.image(data: Data([2]), mimeType: "image/jpeg")
        var items = [image, text]

        let replacedText = items.replaceImage(id: text.id, with: replacement)
        #expect(!replacedText)
        let replacedMissing = items.replaceImage(id: UUID(), with: replacement)
        #expect(!replacedMissing)
        #expect(items == [image, text])
    }
}

@Suite("图片剩余名额")
struct ImageLoaderCapacityTests {
    @Test("按 4 张上限计算剩余名额并夹到 0")
    func remainingSlots() {
        #expect(ImageLoader.remainingSlots(existingImageCount: 0) == 4)
        #expect(ImageLoader.remainingSlots(existingImageCount: 3) == 1)
        #expect(ImageLoader.remainingSlots(existingImageCount: 4) == 0)
        #expect(ImageLoader.remainingSlots(existingImageCount: 6) == 0)
    }
}

@MainActor
@Suite("图片编辑错误提示")
struct ImageEditorNoticeTests {
    @Test("编辑中失败会记录在编辑器内提示，并转发给宿主")
    func showsInlineErrorAndForwards() {
        var forwarded: [String] = []
        let notice = ImageEditorNotice(onError: { forwarded.append($0) })
        #expect(notice.message == nil)

        notice.show("这张图片读不出来。")
        #expect(notice.message == "这张图片读不出来。")
        #expect(forwarded == ["这张图片读不出来。"])

        notice.dismiss()
        #expect(notice.message == nil)
    }
}
