import Testing

@testable import Feral

@Suite("流式文本缓冲")
struct StreamTextBufferTests {
    @Test("第一次追加立即发布")
    func firstAppendPublishesImmediately() {
        var buffer = StreamTextBuffer(interval: 0.08)
        buffer.append(text: "你")

        let published = buffer.publishIfDue(at: 0)
        #expect(published)
        #expect(buffer.publishedText == "你")
        #expect(buffer.text == "你")
    }

    @Test("间隔内的追加合并到下一次发布")
    func appendsWithinIntervalCoalesce() {
        var buffer = StreamTextBuffer(interval: 0.08)
        buffer.append(text: "你")
        let first = buffer.publishIfDue(at: 0)
        #expect(first)
        buffer.append(text: "好")

        let early = buffer.publishIfDue(at: 0.03)
        #expect(!early)
        #expect(buffer.publishedText == "你")
        #expect(buffer.publishDelay(at: 0.03) == 0.05)
        let due = buffer.publishIfDue(at: 0.081)
        #expect(due)
        #expect(buffer.publishedText == "你好")
    }

    @Test("强制发布不看间隔，正文和思考分开累积")
    func flushIgnoresInterval() {
        var buffer = StreamTextBuffer(interval: 0.08)
        buffer.append(text: "答案")
        buffer.append(reasoning: "先想")
        let initial = buffer.publishIfDue(at: 0)
        #expect(initial)

        buffer.append(text: "更完整")
        buffer.append(reasoning: "再想")
        let flushed = buffer.flush(at: 0.01)
        #expect(flushed)
        #expect(buffer.publishedText == "答案更完整")
        #expect(buffer.publishedReasoning == "先想再想")
    }

    @Test("没有新内容时不重复发布")
    func noPendingDoesNotPublish() {
        var buffer = StreamTextBuffer(interval: 0.08)
        let due = buffer.publishIfDue(at: 0)
        let forced = buffer.flush(at: 0)
        #expect(!due)
        #expect(!forced)
        #expect(buffer.publishDelay(at: 0) == nil)
    }

    @Test("reset 后下一段从空开始并立即发布")
    func resetStartsFresh() {
        var buffer = StreamTextBuffer(interval: 0.08)
        buffer.append(text: "旧")
        let first = buffer.publishIfDue(at: 0)
        #expect(first)

        buffer.reset()
        #expect(buffer.text.isEmpty)
        #expect(buffer.publishedText.isEmpty)

        buffer.append(text: "新")
        let next = buffer.publishIfDue(at: 0.01)
        #expect(next)
        #expect(buffer.publishedText == "新")
    }
}
