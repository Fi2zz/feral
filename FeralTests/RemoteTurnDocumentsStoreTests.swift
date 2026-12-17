import Foundation
import Testing

@testable import Feral

@Suite("轮次文档 diff 合并", .serialized)
@MainActor
struct RemoteTurnDocumentsStoreTests {
    private let server = RemoteServer(name: "Mac", url: "http://192.168.1.2:4096", token: "tok")

    private func makeStore(_ api: FakeRemoteAPI) async -> RemoteMonitorStore {
        api.infoHandler = { _, _ in RemoteServerInfo(version: "2.5.1", pid: 1, urls: nil) }
        api.sessionsHandler = { _ in [] }
        api.eventsHandler = { _ in AsyncThrowingStream { _ in } }
        let store = RemoteMonitorStore(
            server: server, api: api, persistServer: { _ in }, sleep: { _ in }
        )
        await store.connect()
        return store
    }

    private func turn(
        changedFiles: [String] = [],
        userMessageID: String? = "u1"
    ) -> RemoteTurn {
        RemoteTurn(
            id: "a1",
            assistants: [
                RemoteMessage(
                    id: "a1",
                    role: .assistant,
                    tools: [
                        RemoteTool(
                            id: "t1",
                            name: "write",
                            status: .succeeded,
                            input: nil,
                            output: nil,
                            changedFiles: changedFiles
                        ),
                    ]
                ),
            ],
            userMessageID: userMessageID
        )
    }

    @Test("工具路径与轮次 diff 合并，并只加载一次")
    func mergesToolAndDiffFilesOnce() async {
        let api = FakeRemoteAPI()
        api.supportsTurnDiff = true
        api.sessionDiffHandler = { _, _, _ in
            ["out/chart.png", "src/main.swift", "out/summary.md"]
        }
        let store = await makeStore(api)
        let turn = turn(changedFiles: ["out/summary.md"], userMessageID: "u1")
        #expect(api.supportsTurnDiff)
        #expect(store.phase == .connected)

        await store.loadTurnDiff(sessionID: "s1", userMessageID: "u1")
        let documents = store.turnDocuments(
            sessionID: "s1", directory: "/repo", turn: turn
        )

        #expect(documents.map(\.path) == ["out/summary.md", "out/chart.png"])
        #expect(api.sessionDiffCalls.count == 1)
        #expect(api.sessionDiffCalls.first?.sessionID == "s1")
        #expect(api.sessionDiffCalls.first?.from == "u1")

        await store.loadTurnDiff(sessionID: "s1", userMessageID: "u1")
        #expect(api.sessionDiffCalls.count == 1)
    }

    @Test("普通失败后同一轮不再重复请求")
    func negativeCachesGenericFailure() async {
        let api = FakeRemoteAPI()
        api.supportsTurnDiff = true
        api.sessionDiffHandler = { _, _, _ in
            throw RemoteError("network down")
        }
        let store = await makeStore(api)

        await store.loadTurnDiff(sessionID: "s1", userMessageID: "u1")
        await store.loadTurnDiff(sessionID: "s1", userMessageID: "u1")
        #expect(api.sessionDiffCalls.count == 1)
    }

    @Test("并发首次加载只探测一次，避免旧服务收到并行请求")
    func concurrentInitialCallsProbeOnce() async {
        let api = FakeRemoteAPI()
        api.supportsTurnDiff = true
        api.sessionDiffHandler = { _, _, _ in
            try await Task.sleep(for: .milliseconds(50))
            throw RemoteError("not found", statusCode: 404)
        }
        let store = await makeStore(api)

        async let first: Void = store.loadTurnDiff(sessionID: "s1", userMessageID: "u1")
        async let second: Void = store.loadTurnDiff(sessionID: "s1", userMessageID: "u2")
        _ = await (first, second)

        #expect(api.sessionDiffCalls.count == 1)
    }

    @Test("diff 404 后禁用请求，工具路径仍可用")
    func disablesAfterNotFound() async {
        let api = FakeRemoteAPI()
        api.supportsTurnDiff = true
        api.sessionDiffHandler = { _, _, _ in
            throw RemoteError("not found", statusCode: 404)
        }
        let store = await makeStore(api)

        await store.loadTurnDiff(sessionID: "s1", userMessageID: "u1")
        await store.loadTurnDiff(sessionID: "s1", userMessageID: "u2")

        #expect(api.sessionDiffCalls.count == 1)
        let documents = store.turnDocuments(
            sessionID: "s1",
            directory: "/repo",
            turn: turn(changedFiles: ["docs/a.pdf"], userMessageID: "u1")
        )
        #expect(documents.map(\.path) == ["docs/a.pdf"])
    }
}
