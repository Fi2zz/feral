import Foundation
import Testing

@testable import Feral

/// 记录 sender 收到的命令与 completion 闭包，供测试按序回放。
final class Recorder<T> {
    var values: [T] = []
    func append(_ value: T) { values.append(value) }
}

private struct TestError: Error {}

@MainActor
@Suite("命令泵")
struct TranscriptCommandPumpTests {

    @Test("串行：第一条 completion 未调用前只发第一条")
    func serializesSends() {
        let sent = Recorder<TranscriptCommand>()
        let completions = Recorder<(Error?) -> Void>()
        let pump = TranscriptCommandPump { command, done in
            sent.append(command)
            completions.append(done)
        }

        pump.enqueue(.status(searching: true, failure: ""))
        pump.enqueue(.status(searching: false, failure: ""))

        #expect(sent.values.count == 1)
        #expect(sent.values[0].searching == true)

        completions.values[0](nil)

        #expect(sent.values.count == 2)
        #expect(sent.values[1].searching == false)
    }

    @Test("流式合并：未发送的 stream 只保留最后一条")
    func coalescesStreams() {
        let sent = Recorder<TranscriptCommand>()
        let completions = Recorder<(Error?) -> Void>()
        let pump = TranscriptCommandPump { command, done in
            sent.append(command)
            completions.append(done)
        }

        // 第一条 status 进入发送，随后两条 stream 排队，只留后一条。
        pump.enqueue(.status(searching: true, failure: ""))
        pump.enqueue(.stream(text: "第一段", reasoning: "", active: true))
        pump.enqueue(.stream(text: "第二段", reasoning: "", active: true))

        #expect(sent.values.count == 1)

        completions.values[0](nil)

        #expect(sent.values.count == 2)
        #expect(sent.values[1].type == "stream")
        #expect(sent.values[1].text == "第二段")
    }

    @Test("错误不丢队列：通知 onSendFailure 后继续发")
    func errorDoesNotDropQueue() {
        let sent = Recorder<TranscriptCommand>()
        let completions = Recorder<(Error?) -> Void>()
        let pump = TranscriptCommandPump { command, done in
            sent.append(command)
            completions.append(done)
        }
        let failures = Recorder<Void>()
        pump.onSendFailure = { failures.append(()) }

        pump.enqueue(.status(searching: true, failure: ""))
        pump.enqueue(.status(searching: false, failure: ""))

        completions.values[0](TestError())

        #expect(failures.values.count == 1)
        #expect(sent.values.count == 2)

        completions.values[1](nil)
    }

    @Test("队列清空后 enqueue 能重新启动发送")
    func restartsAfterEmpty() {
        let sent = Recorder<TranscriptCommand>()
        let completions = Recorder<(Error?) -> Void>()
        let pump = TranscriptCommandPump { command, done in
            sent.append(command)
            completions.append(done)
        }

        pump.enqueue(.status(searching: true, failure: ""))
        completions.values[0](nil)
        #expect(sent.values.count == 1)

        // 队列已清空、未在发送，直接 enqueue 应立即发出。
        pump.enqueue(.status(searching: false, failure: ""))
        #expect(sent.values.count == 2)
    }

    @Test("jsonString 键有序且斜杠不转义")
    func encoderSortedAndSlashUnescaped() throws {
        let json = try TranscriptCommand.stream(text: "a/b", reasoning: "", active: true).jsonString()

        #expect(json.contains("\"text\":\"a/b\""))
        #expect(!json.contains("\\/"))
    }

    @Test("status 的 failure 空串仍编码 failure 键")
    func statusEncodesEmptyFailure() throws {
        let json = try TranscriptCommand.status(searching: false, failure: "").jsonString()

        #expect(json == #"{"failure":"","searching":false,"type":"status"}"#)
    }
}
