import Foundation
import Testing

@testable import Feral

@Suite("子代理快照")
struct SubAgentRunTests {
    @Test("编码后能原样解回")
    func roundTrip() {
        let runs = [
            SubAgentRun(
                id: UUID(uuidString: "00000000-0000-0000-0000-000000000001")!,
                task: "查接口",
                status: "success",
                output: "GET /zen/go/v1/usage",
                rounds: 2,
                tools: ["web_search"]
            )
        ]

        let raw = SubAgentSnapshotCodec.encode(runs)
        #expect(SubAgentSnapshotCodec.decode(raw) == runs)
    }

    @Test("空字符串解出空数组")
    func empty() {
        #expect(SubAgentSnapshotCodec.decode("") == [])
    }

    @Test("坏 JSON 解出空数组")
    func brokenJSON() {
        #expect(SubAgentSnapshotCodec.decode("not-json") == [])
    }

    @Test("带实时轨迹的快照能原样解回")
    func traceRoundTrip() {
        let trace = [
            SubAgentLiveStep(
                id: 0,
                kind: .reasoning,
                title: "思考已完成",
                detail: "先查官网",
                isRunning: false,
                toolName: nil
            ),
            SubAgentLiveStep(
                id: 1,
                kind: .tool,
                title: "已搜索网页",
                detail: "通义灵码",
                isRunning: false,
                toolName: "web_search"
            ),
        ]
        let runs = [
            SubAgentRun(
                task: "查官网",
                status: "success",
                output: "简报",
                rounds: 1,
                tools: ["web_search"],
                name: "资料员",
                avatar: "📚",
                trace: trace
            )
        ]

        let raw = SubAgentSnapshotCodec.encode(runs)
        let decoded = SubAgentSnapshotCodec.decode(raw)
        #expect(decoded == runs)
        #expect(decoded[0].traceSteps == trace)
        #expect(decoded[0].name == "资料员")
        #expect(decoded[0].avatar == "📚")
    }

    @Test("老快照没有 name/avatar/trace 字段也能解")
    func legacyWithoutTrace() {
        let raw = #"[{"id":"00000000-0000-0000-0000-000000000001","task":"查接口","status":"success","output":"简报","rounds":1,"tools":["web_search"]}]"#
        let decoded = SubAgentSnapshotCodec.decode(raw)
        #expect(decoded.count == 1)
        #expect(decoded[0].traceSteps.isEmpty)
        #expect(decoded[0].name == nil)
        #expect(decoded[0].avatar == nil)
    }
}
