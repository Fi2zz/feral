import Foundation
import Testing

@testable import Feral

@Suite("远程事件解码")
struct RemoteEventTests {
    private func event(_ json: String) throws -> RemoteEvent? {
        try RemoteEventDecoder.decode(json)
    }

    @Test("连接与执行状态")
    func executionEvents() throws {
        #expect(try event(#"{"type":"server.connected"}"#) == .connected)
        #expect(try event(#"{"type":"session.execution.started","data":{"sessionID":"s"}}"#) == .executionStarted(sessionID: "s"))
        #expect(try event(#"{"type":"session.execution.succeeded","data":{"sessionID":"s"}}"#) == .executionEnded(sessionID: "s"))
        #expect(try event(#"{"type":"session.execution.interrupted","data":{"sessionID":"s","reason":"superseded"}}"#) == .ignored)
    }

    @Test("正文与思考增量")
    func textAndReasoning() throws {
        #expect(try event(#"{"type":"session.text.delta","data":{"sessionID":"s","assistantMessageID":"m","ordinal":0,"delta":"你好"}}"#) == .textDelta(sessionID: "s", messageID: "m", ordinal: 0, delta: "你好"))
        #expect(try event(#"{"type":"session.reasoning.delta","data":{"sessionID":"s","assistantMessageID":"m","ordinal":1,"delta":"想"}}"#) == .reasoningDelta(sessionID: "s", messageID: "m", ordinal: 1, delta: "想"))
    }

    @Test("工具事件")
    func toolEvents() throws {
        #expect(try event(#"{"type":"session.tool.input.started","data":{"sessionID":"s","assistantMessageID":"m","id":"t1","name":"bash"}}"#) == .tool(sessionID: "s", messageID: "m", toolID: "t1", name: "bash", status: .running, output: nil, input: nil, subagent: nil))
        #expect(try event(#"{"type":"session.tool.success","data":{"sessionID":"s","assistantMessageID":"m","id":"t1","content":[{"type":"text","text":"ok"}]}}"#) == .tool(sessionID: "s", messageID: "m", toolID: "t1", name: nil, status: .succeeded, output: "ok", input: nil, subagent: nil))
        #expect(try event(#"{"type":"session.tool.failed","data":{"sessionID":"s","assistantMessageID":"m","id":"t1","error":{"message":"bad"}}}"#) == .tool(sessionID: "s", messageID: "m", toolID: "t1", name: nil, status: .failed, output: "bad", input: nil, subagent: nil))
    }

    @Test("权限、表单与排队")
    func pendingEvents() throws {
        #expect(try event(#"{"type":"permission.asked","data":{"sessionID":"s"}}"#) == .permissionAsked(sessionID: "s"))
        #expect(try event(#"{"type":"form.created","data":{"form":{"sessionID":"s"}}}"#) == .formCreated(sessionID: "s"))
        #expect(try event(#"{"type":"permission.replied","data":{"sessionID":"s","id":"p1"}}"#) == .permissionReplied(sessionID: "s", requestID: "p1"))
        #expect(try event(#"{"type":"session.inbox.enqueued","data":{"sessionID":"s","inboxID":"i1","item":{"type":"user","payload":{"text":"继续"},"delivery":"queue"}}}"#) == .inboxEnqueued(RemoteInboxItem(id: "i1", sessionID: "s", text: "继续", delivery: .queue, isCompaction: false)))
        #expect(try event(#"{"type":"session.inbox.delivered","data":{"sessionID":"s","inboxID":"i1"}}"#) == .inboxDelivered(sessionID: "s", inputID: "i1"))
    }

    @Test("会话列表事件")
    func sessionEvents() throws {
        #expect(try event(#"{"type":"session.created","data":{"sessionID":"s"}}"#) == .sessionCreated(sessionID: "s", parentID: nil))
        #expect(try event(#"{"type":"session.created","data":{"sessionID":"child","parentID":"root"}}"#) == .sessionCreated(sessionID: "child", parentID: "root"))
        #expect(try event(#"{"type":"session.deleted","data":{"sessionID":"s"}}"#) == .sessionDeleted(sessionID: "s"))
        #expect(try event(#"{"type":"session.renamed","data":{"sessionID":"s","title":"新标题"}}"#) == .sessionRenamed(sessionID: "s", title: "新标题"))
        #expect(try event(#"{"type":"session.moved","data":{"sessionID":"s","location":{"directory":"/tmp/x"}}}"#) == .sessionMoved(sessionID: "s", directory: "/tmp/x"))
        #expect(try event(#"{"type":"session.viewed","data":{"sessionID":"s","idle":123}}"#) == .sessionViewed(sessionID: "s", idle: 123))
    }

    @Test("子代理工具事件解出 input 与 metadata.sessionID")
    func subagentToolEvents() throws {
        let called = try event(#"""
        {"type":"session.tool.called","data":{"sessionID":"s","assistantMessageID":"m","id":"t1","name":"task",
          "input":{"description":"查资料","agent":"explore"}}}
        """#)
        #expect(called == .tool(
            sessionID: "s", messageID: "m", toolID: "t1", name: "task", status: .running,
            output: nil, input: nil,
            subagent: RemoteSubagentToolInfo(sessionID: nil, agent: "explore", description: "查资料")
        ))

        let subagentType = try event(#"""
        {"type":"session.tool.called","data":{"sessionID":"s","assistantMessageID":"m","id":"t2","name":"subagent",
          "input":{"description":"修复","subagent_type":"fixer"}}}
        """#)
        #expect(subagentType == .tool(
            sessionID: "s", messageID: "m", toolID: "t2", name: "subagent", status: .running,
            output: nil, input: nil,
            subagent: RemoteSubagentToolInfo(sessionID: nil, agent: "fixer", description: "修复")
        ))

        let progress = try event(#"""
        {"type":"session.tool.progress","data":{"sessionID":"s","assistantMessageID":"m","id":"t1",
          "metadata":{"sessionID":"child"}}}
        """#)
        #expect(progress == .tool(
            sessionID: "s", messageID: "m", toolID: "t1", name: nil, status: .running,
            output: nil, input: nil,
            subagent: RemoteSubagentToolInfo(sessionID: "child", agent: nil, description: nil)
        ))

        let completed = try event(#"""
        {"type":"session.tool.success","data":{"sessionID":"s","assistantMessageID":"m","id":"t1",
          "content":[{"type":"text","text":"ok"}],"metadata":{"sessionID":"child"}}}
        """#)
        #expect(completed == .tool(
            sessionID: "s", messageID: "m", toolID: "t1", name: nil, status: .succeeded,
            output: "ok", input: nil,
            subagent: RemoteSubagentToolInfo(sessionID: "child", agent: nil, description: nil)
        ))

        let ordinary = try event(#"""
        {"type":"session.tool.called","data":{"sessionID":"s","assistantMessageID":"m","id":"t3","name":"bash",
          "input":{"command":"ls"}}}
        """#)
        #expect(ordinary == .tool(
            sessionID: "s", messageID: "m", toolID: "t3", name: "bash", status: .running,
            output: nil, input: nil, subagent: nil
        ))
    }

    @Test("未知事件忽略，服务器失败帧抛错")
    func unknownAndFailure() throws {
        #expect(try event(#"{"type":"future.event","data":{"sessionID":"s"}}"#) == .ignored)
        #expect(throws: RemoteError.self) {
            try event(#"{"type":"server.error","_tag":"boom","data":{}}"#)
        }
    }
}
