import Foundation
import Testing

@testable import Feral

@Suite("命令编码")
struct TranscriptCommandEncodingTests {

    private func jsonObject(for command: TranscriptCommand) throws -> [String: Any] {
        let data = try JSONEncoder().encode(command)
        return try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    @Test("reset 编码包含 type、messages、theme、fontScale")
    func resetEncoding() throws {
        let message = KimiChatMessage(role: .user, content: "你好")
        let snapshot = TranscriptSnapshotBuilder.snapshot(
            messages: [message],
            theme: "light",
            fontScale: 1.0
        )
        let object = try jsonObject(for: .reset(snapshot))

        #expect(object["type"] as? String == "reset")
        #expect(object["messages"] as? [[String: Any]] != nil)
        #expect(object["theme"] as? String == "light")
        #expect(object["fontScale"] as? Double == 1.0)
    }

    @Test("append 编码包含 type、messages")
    func appendEncoding() throws {
        let payload = TranscriptSnapshotBuilder.payload(
            id: UUID(),
            role: .assistant,
            content: "你好",
            reasoning: "",
            createdAt: Date(),
            searchHits: [],
            attachments: []
        )
        let object = try jsonObject(for: .append([payload]))

        #expect(object["type"] as? String == "append")
        #expect(object["messages"] as? [[String: Any]] != nil)
    }

    @Test("stream 编码包含 type、text、reasoning、active")
    func streamEncoding() throws {
        let object = try jsonObject(for: .stream(text: "回答", reasoning: "思考", active: true))

        #expect(object["type"] as? String == "stream")
        #expect(object["text"] as? String == "回答")
        #expect(object["reasoning"] as? String == "思考")
        #expect(object["active"] as? Bool == true)
    }

    @Test("status 编码包含 type、searching，failure 空串也不省略")
    func statusEncodesEmptyFailure() throws {
        let object = try jsonObject(for: .status(searching: false, failure: ""))

        #expect(object["type"] as? String == "status")
        #expect(object["searching"] as? Bool == false)
        #expect(object["failure"] as? String == "")
    }

    @Test("theme 编码包含 type、theme、fontScale")
    func themeUpdateEncoding() throws {
        let object = try jsonObject(for: .themeUpdate("dark", fontScale: 1.25))

        #expect(object["type"] as? String == "theme")
        #expect(object["theme"] as? String == "dark")
        #expect(object["fontScale"] as? Double == 1.25)
    }
}
