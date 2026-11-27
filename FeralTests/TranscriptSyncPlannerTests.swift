import Foundation
import Testing

@testable import Feral

@Suite("聊天流同步 planner")
struct TranscriptSyncPlannerTests {
    private let idleStream = TranscriptCommand.stream(text: "", reasoning: "", active: false)
    private let idleStatus = TranscriptCommand.status(searching: false, failure: "")
    private let lightTheme = TranscriptCommand.themeUpdate("light", fontScale: 1)

    @Test("切会话时即使 failure/status 未变也在 reset 后恢复完整状态")
    func conversationSwitchRestoresUnchangedFailureAndStatus() {
        let oldID = UUID()
        let newID = UUID()
        let oldSnapshot = snapshot(ids: [oldID])
        let newSnapshot = snapshot(ids: [newID])
        let stream = TranscriptCommand.stream(text: "正在回复", reasoning: "思考", active: true)
        let status = TranscriptCommand.status(searching: true, failure: "网络出错")
        var planner = TranscriptSyncPlanner()

        _ = planner.commands(
            snapshot: oldSnapshot,
            stream: stream,
            status: status,
            theme: lightTheme
        )
        let commands = planner.commands(
            snapshot: newSnapshot,
            stream: stream,
            status: status,
            theme: lightTheme
        )

        #expect(commands == [
            .reset(newSnapshot),
            stream,
            status,
            lightTheme,
        ])
    }

    @Test("发送失败后相同输入强制全量同步，成功后才清除重同步标记")
    func sendFailureForcesResetForUnchangedState() {
        let id = UUID()
        let current = snapshot(ids: [id])
        var planner = TranscriptSyncPlanner()
        _ = planner.commands(
            snapshot: current,
            stream: idleStream,
            status: idleStatus,
            theme: lightTheme
        )

        planner.noteSendFailure()
        let commands = planner.commands(
            snapshot: current,
            stream: idleStream,
            status: idleStatus,
            theme: lightTheme
        )

        #expect(commands == [.reset(current), idleStream, idleStatus, lightTheme])
        #expect(planner.needsFullReset)

        planner.noteFullSyncSucceeded()
        #expect(!planner.needsFullReset)
        #expect(planner.commands(
            snapshot: current,
            stream: idleStream,
            status: idleStatus,
            theme: lightTheme
        ).isEmpty)
    }

    @Test("强制 reset 空消息时仍恢复 stream/status/theme")
    func forcedResetWithEmptyMessagesRestoresState() {
        let empty = snapshot(ids: [])
        let stream = TranscriptCommand.stream(text: "残留正文", reasoning: "残留思考", active: true)
        let status = TranscriptCommand.status(searching: true, failure: "发送失败")
        let darkTheme = TranscriptCommand.themeUpdate("dark", fontScale: 1.4)
        var planner = TranscriptSyncPlanner()
        _ = planner.commands(
            snapshot: snapshot(ids: [UUID()]),
            stream: idleStream,
            status: idleStatus,
            theme: lightTheme
        )

        let commands = planner.commands(
            snapshot: empty,
            stream: stream,
            status: status,
            theme: darkTheme,
            forceReset: true
        )

        #expect(commands == [.reset(empty), stream, status, darkTheme])
    }

    @Test("前缀追加只发送 append，不重复发送未变状态")
    func appendOnlySendsNewSuffix() {
        let oldID = UUID()
        let newID = UUID()
        let oldSnapshot = snapshot(ids: [oldID])
        let newSnapshot = snapshot(ids: [oldID, newID])
        var planner = TranscriptSyncPlanner()
        _ = planner.commands(
            snapshot: oldSnapshot,
            stream: idleStream,
            status: idleStatus,
            theme: lightTheme
        )

        let commands = planner.commands(
            snapshot: newSnapshot,
            stream: idleStream,
            status: idleStatus,
            theme: lightTheme
        )

        #expect(commands == [.append([payload(id: newID)])])
    }

    @Test("相同消息与状态是 no-op")
    func unchangedInputIsNoOp() {
        let current = snapshot(ids: [UUID()])
        var planner = TranscriptSyncPlanner()
        _ = planner.commands(
            snapshot: current,
            stream: idleStream,
            status: idleStatus,
            theme: lightTheme
        )

        #expect(planner.commands(
            snapshot: current,
            stream: idleStream,
            status: idleStatus,
            theme: lightTheme
        ).isEmpty)
    }

    private func snapshot(ids: [UUID]) -> TranscriptSnapshot {
        TranscriptSnapshot(messages: ids.map(payload(id:)), theme: "light", fontScale: 1)
    }

    private func payload(id: UUID) -> TranscriptSnapshot.MessagePayload {
        TranscriptSnapshotBuilder.payload(
            id: id,
            role: .assistant,
            content: id.uuidString,
            reasoning: "",
            createdAt: Date(timeIntervalSince1970: 0),
            searchHits: [],
            attachments: []
        )
    }
}
