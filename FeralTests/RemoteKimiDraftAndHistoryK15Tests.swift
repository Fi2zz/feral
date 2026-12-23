import Foundation
import KimiKit
import Testing

@testable import Feral

private func k15CTempDir(_ label: String) -> URL {
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("feral-k15c-\(label)-\(UUID().uuidString)", isDirectory: true)
    try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

private func k15CDefaults() -> UserDefaults {
    UserDefaults(suiteName: "feral.k15c.\(UUID().uuidString)")!
}

private func k15CServer() -> RemoteServer {
    RemoteServer(
        id: "kimi-dev-1", name: "Mac", url: KimiRelay.origin, token: "",
        provider: .kimiCode, deviceID: "dev-1"
    )
}

// MARK: - Item 7.1 Draft persistence

@Suite("K15 草稿持久化", .serialized)
@MainActor
struct RemoteKimiDraftK15Tests {
    @Test("草稿按 server+scope 隔离，仅保留已上传文件引用，损坏 JSON 容错")
    func draftIsolationSanitizeAndCorruption() async {
        let dir = k15CTempDir("draft")
        let store = RemoteDraftStore(directory: dir)
        let uploaded = RemoteFileReference(
            name: "a.txt", mime: "text/plain", path: "/tmp/a.txt", fileID: "file-1"
        )
        let localOnly = RemoteFileReference(
            name: "b.txt", mime: "text/plain", path: "/tmp/b.txt", fileID: nil
        )
        let emptyID = RemoteFileReference(
            name: "c.txt", mime: "text/plain", path: "/tmp/c.txt", fileID: ""
        )
        await store.save(
            RemoteDraftRecord(text: "会话一草稿", files: [uploaded, localOnly, emptyID]),
            serverID: "srv1", scopeKey: "session:s1"
        )
        await store.save(
            RemoteDraftRecord(text: "项目草稿", files: []),
            serverID: "srv1", scopeKey: "project:/repo"
        )

        let first = await store.load(serverID: "srv1", scopeKey: "session:s1")
        #expect(first?.text == "会话一草稿")
        #expect(first?.files.map(\.fileID) == ["file-1"])
        #expect(await store.load(serverID: "srv1", scopeKey: "project:/repo")?.text == "项目草稿")
        #expect(await store.load(serverID: "srv1", scopeKey: "session:missing") == nil)
        #expect(await store.load(serverID: "srv2", scopeKey: "session:s1") == nil)

        await store.clear(serverID: "srv1", scopeKey: "session:s1")
        #expect(await store.load(serverID: "srv1", scopeKey: "session:s1") == nil)
        #expect(await store.load(serverID: "srv1", scopeKey: "project:/repo")?.text == "项目草稿")

        // 损坏 JSON 容错为空
        let corruptDir = k15CTempDir("draft-corrupt")
        try? Data("{not-json".utf8).write(
            to: corruptDir.appendingPathComponent("remote_drafts.json")
        )
        let corruptStore = RemoteDraftStore(directory: corruptDir)
        #expect(await corruptStore.load(serverID: "srv1", scopeKey: "session:s1") == nil)
        await corruptStore.save(
            RemoteDraftRecord(text: "恢复写入"), serverID: "srv1", scopeKey: "session:s1"
        )
        #expect(await corruptStore.load(serverID: "srv1", scopeKey: "session:s1")?.text == "恢复写入")

        #expect(RemoteDraftScope.sessionKey("s1") == "session:s1")
        #expect(RemoteDraftScope.projectKey("/repo") == "project:/repo")
        #expect(RemoteDraftRecord.sanitized(text: "x", files: [localOnly]).files.isEmpty)
    }

    @Test("归档会话不清草稿，删除会话清理对应草稿")
    func archiveKeepsDeleteClearsDraft() async throws {
        let dir = k15CTempDir("draft-store")
        let draftStore = RemoteDraftStore(directory: dir)
        let defaults = k15CDefaults()
        let api = FakeRemoteAPI()
        api.infoHandler = { _, _ in
            RemoteServerInfo(
                version: "2.11.0", pid: nil, urls: nil,
                product: "kimi-code-cli", kapVersion: "1.0.0"
            )
        }
        let session = RemoteSession(
            id: "s1", projectID: "p", title: "A", directory: "/repo",
            updatedAt: Date(), idleMilliseconds: nil, viewedMilliseconds: nil,
            model: nil, parentID: nil
        )
        api.sessionsHandler = { _ in [session] }
        api.sessionHandler = { _, _ in session }
        api.eventsHandler = { _ in AsyncThrowingStream { _ in } }
        api.archiveSessionHandler = { _, _, _ in }
        api.deleteSessionHandler = { _, _ in }

        let store = RemoteMonitorStore(
            server: k15CServer(), api: api,
            cache: RemoteCache(root: k15CTempDir("draft-cache")),
            defaults: defaults, persistServer: { _ in }, sleep: { _ in },
            draftStore: draftStore
        )
        await store.connect()
        await store.select("s1")
        await store.saveDraft(scopeKey: "session:s1", text: "未发送草稿", files: [])
        #expect(await store.loadDraft(scopeKey: "session:s1")?.text == "未发送草稿")

        await store.archiveSession(session, archived: true)
        #expect(await store.loadDraft(scopeKey: "session:s1")?.text == "未发送草稿")

        await store.deleteSession(session)
        #expect(await store.loadDraft(scopeKey: "session:s1") == nil)
    }
}

// MARK: - Item 7.2 Prompt history

@Suite("K15 Prompt 历史", .serialized)
@MainActor
struct RemoteKimiPromptHistoryK15Tests {
    private func entry(_ text: String, sessionID: String = "s1", date: Date = Date()) -> PromptHistoryEntry {
        PromptHistoryEntry(
            id: UUID(), text: text, sessionID: sessionID,
            sessionTitle: "标题", date: date
        )
    }

    @Test("容量上限 100、相邻去重、排除斜杠命令与空文本")
    func historyLimitsAndDedupe() async {
        let dir = k15CTempDir("history")
        let store = PromptHistoryStore(directory: dir)
        #expect(PromptHistoryStore.maxEntriesPerServer == 100)
        #expect(PromptHistoryStore.maxBytes == 2 * 1024 * 1024)

        for i in 0..<105 {
            await store.record(
                serverID: "srv", sessionID: "s1", sessionTitle: "会话",
                text: "消息 \(i)", date: Date(timeIntervalSince1970: Double(i))
            )
        }
        let entries = await store.entries(serverID: "srv")
        #expect(entries.count == 100)
        #expect(entries.first?.text == "消息 104")
        #expect(entries.last?.text == "消息 5")

        let dedupeStore = PromptHistoryStore(directory: k15CTempDir("history-dedupe"))
        await dedupeStore.record(serverID: "srv", sessionID: "s1", sessionTitle: nil, text: "a")
        await dedupeStore.record(serverID: "srv", sessionID: "s1", sessionTitle: nil, text: "a")
        await dedupeStore.record(serverID: "srv", sessionID: "s1", sessionTitle: nil, text: "b")
        await dedupeStore.record(serverID: "srv", sessionID: "s1", sessionTitle: nil, text: "a")
        await dedupeStore.record(serverID: "srv", sessionID: "s1", sessionTitle: nil, text: "/compact ")
        await dedupeStore.record(serverID: "srv", sessionID: "s1", sessionTitle: nil, text: "   ")
        let deduped = await dedupeStore.entries(serverID: "srv")
        #expect(deduped.map(\.text) == ["a", "b", "a"])

        // 新实例可重新读取持久化文件
        let reloaded = PromptHistoryStore(directory: dir)
        #expect(await reloaded.entries(serverID: "srv").count == 100)
        #expect(await reloaded.entries(serverID: "other").isEmpty)
    }

    @Test("2MB 容量截断保留最新、按会话/全部与关键字过滤")
    func historyByteCapAndFiltering() async {
        let dir = k15CTempDir("history-bytes")
        let store = PromptHistoryStore(directory: dir, maxEntries: 100, maxBytes: 4_000)
        let big = String(repeating: "x", count: 600)
        for i in 0..<10 {
            await store.record(
                serverID: "srv", sessionID: "s1", sessionTitle: "会话",
                text: "\(i)" + big, date: Date(timeIntervalSince1970: Double(i))
            )
        }
        let entries = await store.entries(serverID: "srv")
        #expect(!entries.isEmpty)
        #expect(entries.first?.text.hasPrefix("9") == true)
        let encoded = try? JSONEncoder().encode(entries)
        #expect((encoded?.count ?? 0) <= 4_000)

        let filterStore = PromptHistoryStore(directory: k15CTempDir("history-filter"))
        await filterStore.record(
            serverID: "srv", sessionID: "s1", sessionTitle: "A", text: "Fix Login Bug"
        )
        await filterStore.record(
            serverID: "srv", sessionID: "s2", sessionTitle: "B", text: "review login flow"
        )
        await filterStore.record(
            serverID: "srv", sessionID: "s1", sessionTitle: "A", text: "unrelated"
        )
        #expect(await filterStore.filtered(serverID: "srv", sessionID: "s1", query: "").count == 2)
        #expect(await filterStore.filtered(serverID: "srv", sessionID: nil, query: "login").count == 2)
        #expect(await filterStore.filtered(serverID: "srv", sessionID: "s1", query: "LOGIN").count == 1)
        #expect(await filterStore.filtered(serverID: "srv", sessionID: "s2", query: "login").count == 1)
    }

    @Test("成功发送文本 prompt 才记录历史，斜杠命令不记录；typeBelow 追加不覆盖")
    func storeRecordsSuccessfulPromptOnly() async throws {
        let dir = k15CTempDir("history-store")
        let historyStore = PromptHistoryStore(directory: dir)
        let defaults = k15CDefaults()
        let api = FakeRemoteAPI()
        api.infoHandler = { _, _ in
            RemoteServerInfo(
                version: "2.11.0", pid: nil, urls: nil,
                product: "kimi-code-cli", kapVersion: "1.0.0"
            )
        }
        let session = RemoteSession(
            id: "s1", projectID: "p", title: "历史会话", directory: "/repo",
            updatedAt: Date(), idleMilliseconds: nil, viewedMilliseconds: nil,
            model: nil, parentID: nil
        )
        api.sessionsHandler = { _ in [session] }
        api.sessionHandler = { _, _ in session }
        api.eventsHandler = { _ in AsyncThrowingStream { _ in } }
        api.promptRequestHandler = { request in
            RemotePromptReceipt(promptID: request.messageID, userMessageID: nil, status: .running)
        }
        let store = RemoteMonitorStore(
            server: k15CServer(), api: api,
            cache: RemoteCache(root: k15CTempDir("history-store-cache")),
            defaults: defaults, persistServer: { _ in }, sleep: { _ in },
            promptHistoryStore: historyStore
        )
        await store.connect()
        await store.select("s1")
        await store.sendDraft(RemoteSendDraft(sessionID: "s1", text: "帮我检查构建"))
        await store.sendDraft(RemoteSendDraft(sessionID: "s1", text: "/command 不是普通文本"))
        let entries = await historyStore.entries(serverID: k15CServer().id)
        #expect(entries.map(\.text) == ["帮我检查构建"])
        #expect(entries.first?.sessionID == "s1")
        #expect(entries.first?.sessionTitle == "历史会话")

        #expect(RemoteOutboxEditMerge.textBelow(existing: "已有", restored: "恢复") == "已有\n\n恢复")
        #expect(RemoteOutboxEditMerge.textBelow(existing: "", restored: "恢复") == "恢复")
    }
}

// MARK: - Item 7.3 Long paste & prompt limit

@Suite("K15 长文本与单次消息上限", .serialized)
struct RemoteKimiLongTextK15Tests {
    @Test("超 2000 字或 40 行显示长文本提示胶囊")
    func longPasteNotice() throws {
        #expect(KimiLongTextPolicy.notice(for: String(repeating: "a", count: 1999)) == nil)
        let notice = try #require(KimiLongTextPolicy.notice(for: String(repeating: "字", count: 2000)))
        #expect(notice.characters == 2000)
        #expect(notice.lines == 1)
        #expect(notice.message == "已粘贴长文本（1 行 / 2000 字），发送时将发送完整原文")

        let fortyLines = Array(repeating: "line", count: 40).joined(separator: "\n")
        let lineNotice = try #require(KimiLongTextPolicy.notice(for: fortyLines))
        #expect(lineNotice.lines == 40)
        let thirtyNine = Array(repeating: "line", count: 39).joined(separator: "\n")
        #expect(KimiLongTextPolicy.notice(for: thirtyNine) == nil)
        #expect(KimiLongTextPolicy.notice(for: "") == nil)
    }

    @Test("2.10.2+ 单次消息上限 8 MiB，更早 1 MiB，超限拦截提示")
    func promptBodyLimits() {
        let old = KimiGates(capabilities: nil, serverVersion: "2.10.1")
        let new = KimiGates(capabilities: nil, serverVersion: "2.10.2")
        #expect(KimiLongTextPolicy.maxPromptBodyBytes(gates: old) == 1 * 1024 * 1024)
        #expect(KimiLongTextPolicy.maxPromptBodyBytes(gates: new) == 8 * 1024 * 1024)

        let onePointOneMB = String(repeating: "a", count: 1_100_000)
        #expect(KimiLongTextPolicy.overLimitMessage(for: onePointOneMB, gates: old)
            == KimiLongTextPolicy.overLimitMessage)
        #expect(KimiLongTextPolicy.overLimitMessage(for: onePointOneMB, gates: new) == nil)

        let eightPointOneMB = String(repeating: "a", count: 8_500_000)
        #expect(KimiLongTextPolicy.overLimitMessage(for: eightPointOneMB, gates: new)
            == KimiLongTextPolicy.overLimitMessage)
        #expect(KimiLongTextPolicy.overLimitMessage == "文本过大（超出服务器单次消息上限），建议将长文本保存为 .txt 文件作为附件发送")
        #expect(KimiLongTextPolicy.overLimitMessage(for: "hello", gates: old) == nil)
    }
}
