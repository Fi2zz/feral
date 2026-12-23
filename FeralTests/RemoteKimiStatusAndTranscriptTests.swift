import Foundation
import KimiKit
import Testing

@testable import Feral

// MARK: - Pure formatting / presentation

@Suite("K12 状态与转录格式化")
struct RemoteKimiStatusFormattingTests {
    @Test("token 用量格式化：千分位缩写、缓存命中率、全 0 返回 nil")
    func tokenUsageFormatting() {
        let usage = KimiTokenUsage(
            inputOther: 2_000, output: 1_400, inputCacheRead: 9_000, inputCacheCreation: 1_300
        )
        #expect(RemoteTokenUsageFormatter.text(for: usage) == "↑ 入 12.3k（缓存 73%） · ↓ 出 1.4k")
        #expect(RemoteTokenUsageFormatter.text(
            inputOther: 999, output: 42, inputCacheRead: 0, inputCacheCreation: 0
        ) == "↑ 入 999（缓存 0%） · ↓ 出 42")
        #expect(RemoteTokenUsageFormatter.text(
            inputOther: 0, output: 1_200, inputCacheRead: 0, inputCacheCreation: 0
        ) == "↑ 入 0 · ↓ 出 1.2k")
        #expect(RemoteTokenUsageFormatter.text(for: KimiTokenUsage()) == nil)
        #expect(RemoteTokenUsageFormatter.text(for: nil) == nil)
        #expect(RemoteTokenUsageFormatter.text(
            inputOther: 0, output: 0, inputCacheRead: 0, inputCacheCreation: 0
        ) == nil)
    }

    @Test("Goal 中文状态、时长与 token 缩写")
    func goalFormatting() {
        #expect(RemoteGoalFormatting.statusLabel("active") == "进行中")
        #expect(RemoteGoalFormatting.statusLabel("paused") == "已暂停")
        #expect(RemoteGoalFormatting.statusLabel("blocked") == "已阻塞")
        #expect(RemoteGoalFormatting.statusLabel("complete") == "已完成")
        #expect(RemoteGoalFormatting.statusLabel("weird") == "weird")
        #expect(RemoteGoalFormatting.statusLabel("") == "未知")

        #expect(RemoteGoalFormatting.duration(45_000) == "45s")
        #expect(RemoteGoalFormatting.duration(60_000) == "1分")
        #expect(RemoteGoalFormatting.duration(90_000) == "1分 30秒")
        #expect(RemoteGoalFormatting.duration(4_980_000) == "1小时 23分")
        #expect(RemoteGoalFormatting.duration(3_600_000) == "1小时")
        #expect(RemoteGoalFormatting.duration(0) == "0s")

        #expect(RemoteGoalFormatting.tokens(12_300) == "12.3k")
        #expect(RemoteGoalFormatting.tokens(999) == "999")
        #expect(RemoteGoalFormatting.tokens(0) == "0")
    }

    @Test("Todo 进度文案：有/无 in_progress、全 done、空返回 nil")
    func todoFormatting() {
        let items = [
            KimiTodoItem(title: "调研", status: "done"),
            KimiTodoItem(title: "写测试", status: "in_progress"),
            KimiTodoItem(title: "收尾", status: "pending"),
        ]
        #expect(RemoteTodoFormatting.progressText(items) == "1/3 已完成 · 写测试")
        #expect(RemoteTodoFormatting.listTitle(items) == "任务清单（1/3）")

        let noRunning = [
            KimiTodoItem(title: "A", status: "done"),
            KimiTodoItem(title: "B", status: "pending"),
        ]
        #expect(RemoteTodoFormatting.progressText(noRunning) == "1/2 已完成")

        let allDone = [
            KimiTodoItem(title: "A", status: "done"),
            KimiTodoItem(title: "B", status: "completed"),
        ]
        #expect(RemoteTodoFormatting.progressText(allDone) == "2/2 已完成")
        #expect(RemoteTodoFormatting.progressText([]) == nil)
    }

    @Test("工具展示纯函数：64k 截断、状态标签、reasoning 标题、diff 判定、OAuth 链接、media 构建")
    func toolPresentation() {
        let long = String(repeating: "a", count: 70_000)
        let preview = RemoteToolPresentation.truncate(long)
        #expect(preview.isTruncated)
        #expect(preview.text.count == 64_000)
        #expect(preview.totalCount == 70_000)
        #expect(preview.notice == "内容过长，仅显示前 64,000 字符（共 70000 字符）")
        let short = RemoteToolPresentation.truncate("hello")
        #expect(!short.isTruncated)
        #expect(short.text == "hello")
        #expect(short.notice == nil)

        let interrupted = RemoteTool(
            id: "t-int", name: "Bash", status: .failed, input: nil, output: "partial",
            errorText: "x", note: "已中断"
        )
        #expect(RemoteToolPresentation.isInterrupted(interrupted))
        #expect(RemoteToolPresentation.statusLabel(interrupted) == "已中断")
        let awaiting = RemoteTool(
            id: "t-wait", name: "Edit", status: .running, input: nil, output: nil,
            stage: "awaiting_approval"
        )
        #expect(RemoteToolPresentation.isAwaitingApproval(awaiting))
        #expect(RemoteToolPresentation.statusLabel(awaiting) == "等待审批")
        let running = RemoteTool(id: "t-run", name: "Read", status: .running, input: nil, output: nil)
        #expect(RemoteToolPresentation.statusLabel(running) == "运行中")
        let succeeded = RemoteTool(id: "t-ok", name: "Read", status: .succeeded, input: nil, output: "ok")
        #expect(RemoteToolPresentation.statusLabel(succeeded) == "完成")
        let failed = RemoteTool(
            id: "t-fail", name: "Bash", status: .failed, input: nil, output: nil, errorText: "boom"
        )
        #expect(!RemoteToolPresentation.isInterrupted(failed))
        #expect(RemoteToolPresentation.statusLabel(failed) == "失败")

        #expect(RemoteToolPresentation.reasoningTitle(durationMilliseconds: 3_200)
            == "思考过程（思考了 3 秒）")
        #expect(RemoteToolPresentation.reasoningTitle(durationMilliseconds: nil) == "思考过程")

        #expect(!RemoteToolPresentation.isLongUserText("short"))
        #expect(RemoteToolPresentation.isLongUserText(String(repeating: "x", count: 501)))
        #expect(RemoteToolPresentation.isLongUserText((1...11).map { "行\($0)" }.joined(separator: "\n")))
        #expect(RemoteToolPresentation.isDiffLike("@@ -1 +1 @@\n-a\n+b"))
        #expect(RemoteToolPresentation.isDiffLike("+a\n-b"))
        #expect(!RemoteToolPresentation.isDiffLike("plain text"))
        #expect(RemoteToolPresentation.isPublicHTTPSURL("https://oauth.example.com/authorize"))
        #expect(!RemoteToolPresentation.isPublicHTTPSURL("http://oauth.example.com/authorize"))
        #expect(!RemoteToolPresentation.isPublicHTTPSURL("https://127.0.0.1:3000/callback"))
        #expect(!RemoteToolPresentation.isPublicHTTPSURL("https://localhost/callback"))
        #expect(!RemoteToolPresentation.isPublicHTTPSURL("not a url"))

        let media: [KimiToolMediaItem] = [
            KimiToolMediaItem(
                kind: "image", fileID: nil, url: "data:image/png;base64,AQID", mediaType: nil
            ),
            KimiToolMediaItem(
                kind: "image", fileID: "file-media", url: nil, mediaType: "image/png"
            ),
            KimiToolMediaItem(
                kind: "video", fileID: "vid-1", url: nil, mediaType: "video/mp4"
            ),
        ]
        let images = RemoteToolPresentation.mediaImages(
            media, toolID: "tool-1", rootSessionID: "s1"
        )
        #expect(images.count == 2)
        #expect(images[0].data == Data([1, 2, 3]))
        #expect(images[0].mime == "image/png")
        #expect(images[0].remote == nil)
        #expect(images[1].data == nil)
        #expect(images[1].remote == RemoteImageRef(
            sessionID: "s1", fileID: "file-media", mime: "image/png", name: nil
        ))
    }

    @Test("上下文角色中文映射、百分比、去重与胶囊标题")
    func contextFormatting() {
        #expect(RemoteContextFormatting.roleLabel("system") == "系统提示")
        #expect(RemoteContextFormatting.roleLabel("definition") == "工具定义")
        #expect(RemoteContextFormatting.roleLabel("user") == "用户消息")
        #expect(RemoteContextFormatting.roleLabel("skill") == "技能指令")
        #expect(RemoteContextFormatting.roleLabel("reminder") == "系统提醒")
        #expect(RemoteContextFormatting.roleLabel("compaction") == "压缩摘要")
        #expect(RemoteContextFormatting.roleLabel("tool") == "工具输出")
        #expect(RemoteContextFormatting.roleLabel("assistant") == "助手回复")
        #expect(RemoteContextFormatting.roleLabel("weird") == "weird")
        #expect(RemoteContextFormatting.percent(used: 64_000, limit: 128_000) == 50)
        #expect(RemoteContextFormatting.percent(used: 10, limit: nil) == nil)
        #expect(RemoteContextFormatting.percent(used: 10, limit: 0) == nil)
        #expect(RemoteContextFormatting.chipTitle(used: 64_000, limit: 128_000) == "上下文 50%")
        #expect(RemoteContextFormatting.chipTitle(used: 12_300, limit: nil) == "上下文 12.3k")

        let duplicated = [
            KimiContextItemSummary(id: "i1", role: "user", preview: "a", tokens: 10),
            KimiContextItemSummary(id: "i1", role: "tool", preview: "b", tokens: 10),
            KimiContextItemSummary(id: "i2", role: "assistant", preview: "c", tokens: 20),
        ]
        let deduped = RemoteContextFormatting.dedupeItems(duplicated)
        #expect(deduped.map(\.id) == ["i1", "i2"])
        #expect(deduped.first?.role == "user")
        #expect(deduped.first?.tokens == 10)
    }
}

// MARK: - Bridge mapping / cache / transcript grouping

@Suite("K12 桥接映射与缓存契约")
struct RemoteKimiBridgeMappingTests {
    @Test("role 映射：user/assistant/system/error → RemoteRole；error 为 system + kindHint/severity")
    func mapsRoles() {
        let user = KimiMessage(id: "u", turnID: "t1", ordinal: 1, role: "user", text: "问")
        let assistant = KimiMessage(id: "a", turnID: "t1", ordinal: 1, role: "assistant", text: "答")
        let system = KimiMessage(id: "s", turnID: "t1", ordinal: 1, role: "system", text: "系统")
        let error = KimiMessage(
            id: "e", turnID: "t1", ordinal: 1, role: "error", text: "失败原因",
            kindHint: "error", severity: "error", isFailed: true
        )
        let notify = KimiMessage(
            id: "n", turnID: "t1", ordinal: 1, role: "user", text: "进展",
            kindHint: "notify_user", progressTitle: "标题"
        )

        #expect(KimiBridgeMapper.message(from: user, rootSessionID: "s1").role == .user)
        #expect(KimiBridgeMapper.message(from: assistant, rootSessionID: "s1").role == .assistant)
        #expect(KimiBridgeMapper.message(from: system, rootSessionID: "s1").role == .system)
        let mappedError = KimiBridgeMapper.message(from: error, rootSessionID: "s1")
        #expect(mappedError.role == .system)
        #expect(mappedError.kindHint == "error")
        #expect(mappedError.severity == "error")
        #expect(mappedError.text == "失败原因")
        let mappedNotify = KimiBridgeMapper.message(from: notify, rootSessionID: "s1")
        #expect(mappedNotify.role == .system)
        #expect(mappedNotify.kindHint == "notify_user")
        #expect(mappedNotify.progressTitle == "标题")
    }

    @Test("ended assistant 映射完整字段：model/reasoning/duration/completed/tokenUsage/tools 富字段/isInterrupted")
    func mapsFullAssistantMessage() {
        let media = KimiToolMediaItem(kind: "image", fileID: "m1", mediaType: "image/png")
        let todo = [KimiTodoItem(title: "步骤", status: "in_progress")]
        let toolVM = KimiToolViewModel(
            id: "tool-int", name: "Bash", status: "interrupted",
            inputJSONText: "{\"command\":\"sleep 99\"}", inputSummary: "sleep 99",
            writeContent: "echo hi",
            outputText: "partial", errorText: "timed out",
            note: nil,
            media: [media],
            mcpOAuthURL: "https://oauth.example/auth",
            displayKind: "command",
            todoItems: todo,
            skillName: "deploy", skillArgs: "prod",
            notifyUserTitle: "进展标题",
            stage: "executing"
        )
        let usage = KimiTokenUsage(
            inputOther: 2_000, output: 1_400, inputCacheRead: 9_000, inputCacheCreation: 1_300
        )
        let message = KimiMessage(
            id: "t1:step:0", turnID: "t1", turnNumber: 4, ordinal: 2,
            role: "assistant", text: "完成",
            reasoning: ["先看", "再做"], reasoningDurationMs: 2_500,
            modelName: "k2", usage: usage,
            createdAt: Date(timeIntervalSince1970: 10), isStreaming: false,
            badges: ["插话"], skillBadge: "skill-a",
            toolCalls: [toolVM],
            kindHint: "normal", severity: "info", previewText: "预览文本",
            summaryMarkdown: "**摘要**", isFailed: false, canUndo: true,
            progressTitle: "进展", promptIDs: ["p1"], durationMs: 1_200,
            completedAt: Date(timeIntervalSince1970: 11.2)
        )
        let mapped = KimiBridgeMapper.message(
            from: message, rootSessionID: "s1",
            turnEndedMs: 11_200, turnStartedMs: 10_000
        )

        #expect(mapped.id == "t1:step:0")
        #expect(mapped.role == .assistant)
        #expect(mapped.text == "完成")
        #expect(mapped.reasoning == "先看\n\n再做")
        #expect(mapped.reasoningDurationMilliseconds == 2_500)
        #expect(mapped.model?.modelID == "k2")
        #expect(mapped.model?.catalogID == "k2")
        #expect(mapped.durationMilliseconds == 1_200)
        #expect(mapped.createdMilliseconds == 10_000)
        #expect(abs((mapped.completedMilliseconds ?? 0) - 11_200) < 0.01)
        #expect(mapped.promptIDs == ["p1"])
        #expect(mapped.sourceTurnID == "t1")
        #expect(mapped.turnNumber == 4)
        #expect(mapped.ordinal == 2)
        #expect(mapped.kindHint == "normal")
        #expect(mapped.badges == ["插话"])
        #expect(mapped.skillBadge == "skill-a")
        #expect(mapped.progressTitle == "进展")
        #expect(mapped.severity == "info")
        #expect(mapped.previewText == "预览文本")
        #expect(mapped.summaryMarkdown == "**摘要**")
        #expect(mapped.tokenUsageText == "↑ 入 12.3k（缓存 73%） · ↓ 出 1.4k")
        #expect(mapped.canUndo)

        guard let tool = mapped.tools.first else {
            Issue.record("应映射工具"); return
        }
        #expect(tool.id == "tool-int")
        #expect(tool.status == .failed)
        #expect(tool.isInterrupted)
        #expect(tool.output == "partial")
        #expect(tool.errorText == "timed out")
        #expect(tool.stage == "executing")
        #expect(tool.note == "已中断")
        #expect(tool.writeContent == "echo hi")
        #expect(tool.todoItems == todo)
        #expect(tool.skillName == "deploy")
        #expect(tool.skillArgs == "prod")
        #expect(tool.mcpOAuthURL == "https://oauth.example/auth")
        #expect(tool.media == [media])
        #expect(tool.displayKind == "command")
        #expect(tool.progressTitle == "进展标题")
        #expect(tool.input?.contains("sleep 99") == true)

        let user = RemoteMessage(
            id: "u1", role: .user, text: "问", sourceTurnID: "t1", ordinal: 2
        )
        let entries = RemoteTranscriptEntry.rows(from: [user, mapped])
        guard case let .turn(turn)? = entries.last else {
            Issue.record("应聚合为 turn"); return
        }
        #expect(turn.isFinished)
        #expect(turn.durationMilliseconds == 1_200)
        #expect(turn.tokenUsageText == mapped.tokenUsageText)
        #expect(turn.reasoningDurationMilliseconds == 2_500)
    }

    @Test("ended 轮次缺 completedAt 时仍用 turnEndedMs 使 RemoteTurn.isFinished 为 true")
    func endedTurnCompletedMillisecondsFallback() {
        let message = KimiMessage(
            id: "t2:step:0", turnID: "t2", ordinal: 3, role: "assistant",
            text: "答", createdAt: Date(timeIntervalSince1970: 20), isStreaming: false
        )
        let mapped = KimiBridgeMapper.message(
            from: message, rootSessionID: "s1", turnEndedMs: 25_000, turnStartedMs: 20_000
        )
        #expect(mapped.completedMilliseconds == 25_000)
        #expect(mapped.createdMilliseconds == 20_000)
        let turn = RemoteTurn(id: mapped.id, assistants: [mapped])
        #expect(turn.isFinished)
    }

    @Test("图片映射：内联 base64 优先于 fileId，纯 fileId 走带鉴权 RemoteImageRef，MIME 推断")
    func mapsImages() {
        let inline = KimiAttachment(
            kind: "image", fileId: "ignored-file", url: "data:image/png;base64,AQID",
            name: "a.png", mediaType: nil, ordinal: 0
        )
        let remote = KimiAttachment(
            kind: "image", fileId: "file-2", url: nil, name: "b.png",
            mediaType: nil, ordinal: 1
        )
        let message = KimiMessage(
            id: "u-img", turnID: "t", ordinal: 0, role: "user", text: "看图",
            attachments: [inline, remote]
        )
        let mapped = KimiBridgeMapper.message(from: message, rootSessionID: "s1")
        #expect(mapped.images.count == 2)
        #expect(mapped.images[0].id == "u-img:image:0")
        #expect(mapped.images[0].data == Data([1, 2, 3]))
        #expect(mapped.images[0].remote == nil)
        #expect(mapped.images[0].mime == "image/png")
        #expect(mapped.images[1].id == "u-img:image:1")
        #expect(mapped.images[1].data == nil)
        #expect(mapped.images[1].remote == RemoteImageRef(
            sessionID: "s1", fileID: "file-2", mime: "image/png", name: "b.png"
        ))
    }

    @Test("文件附件映射 name/mime/path/fileID/byteCount")
    func mapsFiles() {
        let ref = KimiFileAttachmentRef(
            id: "f-id", name: "spec.pdf", fileID: "file-9",
            path: "/repo/spec.pdf", mime: "application/pdf", size: 2048, kind: "file"
        )
        let message = KimiMessage(
            id: "u-file", turnID: "t", ordinal: 0, role: "user", text: "文件",
            attachmentFiles: [ref]
        )
        let mapped = KimiBridgeMapper.message(from: message, rootSessionID: "s1")
        #expect(mapped.files == [RemoteFileReference(
            name: "spec.pdf", mime: "application/pdf", path: "/repo/spec.pdf",
            fileID: "file-9", byteCount: 2048
        )])
    }

    @Test("子代理 description 使用短标题 description 而非长 prompt；fallback 优先 shortTitle")
    func mapsSubagentShortTitle() throws {
        let itemJSON = #"""
        {"type":"tool_call","item_id":"ag1","step_index":0,"name":"Agent","status":"ended","outcome":"completed",
         "input":{"description":"调研支付","subagent_type":"explore","prompt":"这是一段非常长的 prompt 不应成为标题"},
         "agent_refs":[{"agent_id":"child-1","role":"child"}]}
        """#
        let item = try JSONDecoder().decode(KimiItem.self, from: Data(itemJSON.utf8))
        let vm = KimiToolPresenter.viewModel(from: item, sessionID: "s1")
        let tool = KimiBridgeMapper.tool(from: vm, rootSessionID: "s1", sourceItem: item)
        #expect(tool.subagentDescription == "调研支付")
        #expect(tool.subagentAgent == "explore")
        #expect(tool.subagentSessionIDs == ["s1::child-1"])

        let fallbackVM = KimiToolViewModel(
            id: "ag2", name: "Agent", status: "running",
            shortTitle: "短标题", detailPrompt: "很长很长的 prompt"
        )
        let fallback = KimiBridgeMapper.tool(
            from: fallbackVM, rootSessionID: "s1", sourceItem: nil
        )
        #expect(fallback.subagentDescription == "短标题")
    }

    @Test("缓存往返保留 isInterrupted 与 reasoningDurationMilliseconds；旧 JSON 缺省默认 false/nil")
    func cachePreservesNewFieldsAndLegacyDefaults() throws {
        let cache = RemoteCache(
            root: FileManager.default.temporaryDirectory
                .appendingPathComponent("feral-k12-cache-\(UUID().uuidString)")
        )
        let tool = RemoteTool(
            id: "t1", name: "Bash", status: .failed, input: nil, output: "partial",
            isInterrupted: true
        )
        let message = RemoteMessage(
            id: "m1", role: .assistant, text: "x", tools: [tool],
            reasoningDurationMilliseconds: 2_500
        )
        cache.saveMessages([message], sessionID: "s1")
        let loaded = try #require(cache.loadMessages(sessionID: "s1")?.first?.message)
        #expect(loaded == message)
        #expect(loaded.tools.first?.isInterrupted == true)
        #expect(loaded.reasoningDurationMilliseconds == 2_500)

        try FileManager.default.createDirectory(at: cache.root, withIntermediateDirectories: true)
        let legacy = #"""
        [{"id":"m","role":"assistant","text":"","reasoning":"","tools":[
          {"id":"t","name":"Bash","status":"failed","input":null,"output":null,"diff":null,"files":[]}
        ],"files":[]}]
        """#
        try Data(legacy.utf8).write(to: cache.root.appendingPathComponent("messages-legacy.json"))
        let old = try #require(cache.loadMessages(sessionID: "legacy")?.first?.message)
        #expect(old.tools.first?.isInterrupted == false)
        #expect(old.reasoningDurationMilliseconds == nil)
    }

    @Test("新 kindHint 的 system 消息与 user 消息会切断 assistant 轮次聚合")
    func rowsCutTurnsOnSpecialMessages() {
        let hints = [
            "fork_boundary", "goal_continuation", "compaction", "notification",
            "cron", "error", "notify_user",
        ]
        var messages: [RemoteMessage] = []
        for (index, hint) in hints.enumerated() {
            messages.append(RemoteMessage(
                id: "a-\(index)", role: .assistant, text: "前", completedMilliseconds: 1
            ))
            messages.append(RemoteMessage(
                id: "sys-\(index)", role: .system, text: hint, kindHint: hint
            ))
        }
        messages.append(RemoteMessage(id: "user-mid", role: .user, text: "用户插话"))
        messages.append(RemoteMessage(
            id: "a-final", role: .assistant, text: "后", completedMilliseconds: 2
        ))

        let rows = RemoteTranscriptEntry.rows(from: messages)
        let turns = rows.compactMap { entry -> RemoteTurn? in
            if case let .turn(turn) = entry { return turn }
            return nil
        }
        #expect(turns.count == hints.count + 1)
        #expect(turns.allSatisfy { $0.assistants.count == 1 })
        #expect(rows.count == 2 * (hints.count + 1))
    }

    @Test("RemoteTurn 聚合取最后一个非 nil 的 tokenUsageText / reasoningDurationMilliseconds")
    func turnAggregatesLastNonNilUsageAndDuration() {
        let turn = RemoteTurn(id: "t", assistants: [
            RemoteMessage(
                id: "a1", role: .assistant, text: "", tokenUsageText: "u1",
                reasoningDurationMilliseconds: 1_000
            ),
            RemoteMessage(id: "a2", role: .assistant, text: ""),
            RemoteMessage(
                id: "a3", role: .assistant, text: "", tokenUsageText: "u2",
                reasoningDurationMilliseconds: 3_000
            ),
        ])
        #expect(turn.tokenUsageText == "u2")
        #expect(turn.reasoningDurationMilliseconds == 3_000)
    }
}

// MARK: - Store state binding & new store methods

private final class K12Box<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: T
    init(_ value: T) { storage = value }
    func with<R>(_ body: (inout T) -> R) -> R {
        lock.lock()
        defer { lock.unlock() }
        return body(&storage)
    }
    var value: T {
        lock.lock()
        defer { lock.unlock() }
        return storage
    }
    func set(_ value: T) {
        lock.lock()
        storage = value
        lock.unlock()
    }
}

private final class K12EventStream: @unchecked Sendable {
    let stream: AsyncThrowingStream<RemoteEvent, Error>
    private let lock = NSLock()
    private var continuation: AsyncThrowingStream<RemoteEvent, Error>.Continuation?

    init() {
        var captured: AsyncThrowingStream<RemoteEvent, Error>.Continuation?
        stream = AsyncThrowingStream { continuation in captured = continuation }
        continuation = captured
    }

    func yield(_ event: RemoteEvent) {
        lock.lock()
        defer { lock.unlock() }
        continuation?.yield(event)
    }

    func finish() {
        lock.lock()
        defer { lock.unlock() }
        continuation?.finish()
        continuation = nil
    }
}

@MainActor
private func k12Session(
    _ id: String,
    title: String = "S",
    directory: String = "/repo"
) -> RemoteSession {
    RemoteSession(
        id: id, projectID: "p", title: title, directory: directory,
        updatedAt: Date(timeIntervalSince1970: 1), idleMilliseconds: nil,
        viewedMilliseconds: nil, model: nil, parentID: nil
    )
}

@MainActor
private func k12TempCache(_ name: String) -> RemoteCache {
    RemoteCache(root: FileManager.default.temporaryDirectory
        .appendingPathComponent("feral-k12-\(name)-\(UUID().uuidString)"))
}

@MainActor
private func k12Defaults() -> UserDefaults {
    UserDefaults(suiteName: "feral.k12.\(UUID().uuidString)") ?? .standard
}

@MainActor
private func k12BaseAPI(sessions: [RemoteSession]? = nil) -> FakeRemoteAPI {
    let list = sessions ?? [k12Session("s1")]
    let api = FakeRemoteAPI()
    api.infoHandler = { _, _ in
        RemoteServerInfo(
            version: "2.10.1", pid: nil, urls: nil,
            product: "kimi-code-cli", kapVersion: "1.0.0"
        )
    }
    api.sessionsHandler = { _ in list }
    api.sessionHandler = { _, id in
        list.first(where: { $0.id == id }) ?? k12Session(id)
    }
    api.eventsHandler = { _ in AsyncThrowingStream { _ in } }
    api.messagesHandler = { _, _, _ in RemoteMessagesPage(messages: []) }
    api.inboxHandler = { _, _ in [] }
    api.pendingHandler = { _, _, _ in RemotePendingRequests() }
    return api
}

@MainActor
private func k12Store(
    api: FakeRemoteAPI,
    cache: RemoteCache? = nil
) -> RemoteMonitorStore {
    RemoteMonitorStore(
        server: testKimiServer(), api: api, cache: cache ?? k12TempCache("store"),
        defaults: k12Defaults(), persistServer: { _ in }, sleep: { _ in }
    )
}

@MainActor
private func k12Wait(timeoutMs: Int = 2_000, _ condition: () -> Bool) async -> Bool {
    let deadline = Date().addingTimeInterval(TimeInterval(timeoutMs) / 1_000)
    while Date() < deadline {
        if condition() { return true }
        try? await Task.sleep(for: .milliseconds(10))
    }
    return condition()
}

private func k12JSONBody(_ request: URLRequest?) -> [String: Any]? {
    guard let data = MockRemoteServer.body(of: request) else { return nil }
    return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
}

private func k12OK(_ dataJSON: String = "{}") -> (Int, Data) {
    (200, Data("{\"code\":0,\"data\":\(dataJSON)}".utf8))
}

private func k12Envelope(code: Int, message: String, dataJSON: String = "{}") -> (Int, Data) {
    (200, Data("{\"code\":\(code),\"message\":\"\(message)\",\"data\":\(dataJSON)}".utf8))
}

private func k12Respond(
    extra: @escaping (URLRequest) throws -> (Int, Data)? = { _ in nil }
) {
    MockRemoteServer.respond { request in
        if let custom = try extra(request) { return custom }
        let path = request.url?.path ?? ""
        if path.hasSuffix("/api/v1/meta") {
            return (200, Data("""
            {"code":0,"data":{"product":"kimi-code-cli","server_version":"2.10.1","kimi_agent_protocol_version":"1.0.0","experimental_flags":{}}}
            """.utf8))
        }
        if path.hasSuffix("/api/v1/models") {
            return (200, Data(#"{"code":0,"data":{"items":[]}}"#.utf8))
        }
        if path.hasSuffix("/api/v1/sessions"), request.httpMethod == "GET" {
            return (200, Data("""
            {"code":0,"data":{"items":[{"id":"s1","workspace_id":"w1","cwd":"/repo","title":"S","activity":"idle","updated_at":"2026-12-24T00:00:00Z","metadata":{"model":"k1"}}],"has_more":false}}
            """.utf8))
        }
        if path.hasSuffix("/agents/main/turns") {
            return (200, Data(#"{"code":0,"data":{"turns":[],"has_more":false}}"#.utf8))
        }
        if path.hasSuffix("/interactions") {
            return (200, Data(#"{"code":0,"data":{"items":[]}}"#.utf8))
        }
        if path.hasSuffix("/prompts"), request.httpMethod == "GET" {
            return (200, Data(#"{"code":0,"data":{"active":null,"queued":[]}}"#.utf8))
        }
        if path.hasSuffix("/profile") {
            return k12OK(#"{"agent":{"profile_revision":1}}"#)
        }
        return (404, Data())
    }
}

@MainActor
private func k12MakeClient() -> KimiBridgeClient {
    let auth = KimiAuthStore(
        http: TestKimiAuthHTTP(),
        credentials: TestKimiCredentialStore(testKimiCredential()),
        deviceID: "test-device"
    )
    return KimiBridgeClient(
        server: testKimiServer(), auth: auth, session: MockRemoteServer.session(),
        transport: FakeKimiTransport(),
        liveConfiguration: KimiLiveConfiguration(
            responseTimeout: 0.5, reconnectBaseDelay: 0.05, reconnectJitterMax: 0
        )
    )
}

@MainActor
private func k12MakeStore(_ client: KimiBridgeClient) -> RemoteMonitorStore {
    RemoteMonitorStore(
        server: testKimiServer(), api: client, cache: k12TempCache("bridge"),
        defaults: k12Defaults(), persistServer: { _ in }, sleep: { _ in }
    )
}

@Suite("K12 Store 状态绑定与 Goal/Undo", .serialized)
@MainActor
struct RemoteKimiStatusStoreTests {
    @Test("经 api 事件流注入 todo/goal/retry/notice 更新与清除，retry 在 delta 后清掉")
    func eventStreamUpdatesState() async {
        let stream = K12EventStream()
        let api = k12BaseAPI()
        api.eventsHandler = { _ in stream.stream }
        let store = k12Store(api: api)
        await store.connect()
        await store.select("s1")

        stream.yield(.todoUpdated(sessionID: "s1", agentID: "main", items: [
            KimiTodoItem(title: "调研", status: "done"),
            KimiTodoItem(title: "写测试", status: "in_progress"),
        ]))
        stream.yield(.todoUpdated(sessionID: "s1", agentID: "child-1", items: [
            KimiTodoItem(title: "子任务", status: "pending"),
        ]))
        stream.yield(.goalUpdated(
            sessionID: "s1",
            goal: KimiGoal(
                objective: "发布 1.0", status: "active",
                turnsUsed: 2, tokensUsed: 12_300, wallClockMs: 45_000
            )
        ))
        stream.yield(.turnRetryUpdated(
            sessionID: "s1", attempt: 2, maxAttempts: 3, delayMs: 1_000, message: "限流"
        ))
        stream.yield(.kimiNotice(
            sessionID: "s1", level: "error", title: "模型不可用",
            detail: "请选择模型", code: "model.not_configured"
        ))

        let loaded = await k12Wait {
            store.currentTodos.count == 2
                && store.currentGoal?.objective == "发布 1.0"
                && store.currentRetryText != nil
                && store.latestNotice?.title == "模型不可用"
        }
        #expect(loaded)
        #expect(store.currentTodos.first?.title == "调研")
        #expect(store.subagentTodos["s1::child-1"]?.first?.title == "子任务")
        #expect(store.currentGoal?.statusText == "进行中")
        #expect(store.currentRetryText?.contains("第 2/3 次重试中") == true)
        #expect(store.currentRetryText?.contains("限流") == true)
        #expect(store.latestNotice?.code == "model.not_configured")
        #expect(store.currentMissingModel == "请选择模型")

        stream.yield(.textDelta(sessionID: "s1", messageID: "m1", ordinal: 0, delta: "恢复"))
        #expect(await k12Wait { store.currentRetryText == nil })

        stream.yield(.turnRetryUpdated(
            sessionID: "s1", attempt: 1, maxAttempts: 2, delayMs: nil, message: nil
        ))
        #expect(await k12Wait { store.currentRetryText?.contains("第 1/2 次重试中") == true })
        stream.yield(.reasoningDelta(sessionID: "s1", messageID: "m1", ordinal: 0, delta: "想"))
        #expect(await k12Wait { store.currentRetryText == nil })

        stream.yield(.turnRetryUpdated(
            sessionID: "s1", attempt: 1, maxAttempts: 2, delayMs: nil, message: nil
        ))
        #expect(await k12Wait { store.currentRetryText != nil })
        stream.yield(.executionEnded(sessionID: "s1"))
        #expect(await k12Wait { store.currentRetryText == nil })

        stream.yield(.goalUpdated(sessionID: "s1", goal: nil))
        #expect(await k12Wait { store.currentGoal == nil })
        stream.yield(.todoUpdated(sessionID: "s1", agentID: "main", items: []))
        #expect(await k12Wait { store.currentTodos.isEmpty })

        store.dismissNotice()
        #expect(store.latestNotice == nil)
        #expect(store.missingModelBySession["s1"] == "请选择模型")
        stream.finish()
        store.disconnect()
    }

    @Test("contextLimit 使用 maxTokens 分母，上下文胶囊百分比生效")
    func contextLimitPercent() async {
        let api = k12BaseAPI()
        let store = k12Store(api: api)
        await store.connect()
        await store.select("s1")
        store.handle(.contextUsage(RemoteContextUsage(
            tokens: 90_000, modelProviderID: nil, modelID: nil, maxTokens: 100_000
        )))
        #expect(store.contextLimit == 100_000)
        #expect(RemoteContextFormatting.chipTitle(
            used: 90_000, limit: store.contextLimit
        ) == "上下文 90%")
        store.disconnect()
    }

    @Test("media 懒加载复用缓存；downloadRemoteFile 走带鉴权接口")
    func mediaLazyLoadAndDownload() async throws {
        let requested = K12Box<[String]>([])
        let api = k12BaseAPI()
        api.mediaHandler = { _, _, fileID in
            requested.with { $0.append(fileID) }
            return Data([9, 8, 7])
        }
        let store = k12Store(api: api)
        await store.connect()
        await store.select("s1")

        let first = await store.loadMediaData(sessionID: "s1", fileID: "media-1")
        let second = await store.loadMediaData(sessionID: "s1", fileID: "media-1")
        #expect(first == Data([9, 8, 7]))
        #expect(second == Data([9, 8, 7]))
        #expect(requested.value == ["media-1"])
        #expect(api.mediaCalls.count == 1)

        let downloaded = try await store.downloadRemoteFile(fileID: "media-2")
        #expect(downloaded == Data([9, 8, 7]))
        #expect(requested.value == ["media-1", "media-2"])
        store.disconnect()
    }

    @Test("createGoal 两步（profile + prompt）、空/超长本地拦截、40913 返回官方文案")
    func createGoalFlow() async throws {
        let requests = K12Box<[(path: String, config: [String: Any]?)]>([])
        let failCode = K12Box<Int?>(nil)
        k12Respond(extra: { request in
            let path = request.url?.path ?? ""
            if path.hasSuffix("/profile") {
                let config = k12JSONBody(request)?["agent_config"] as? [String: Any]
                requests.with { $0.append((path, config)) }
                if let code = failCode.value {
                    return k12Envelope(code: code, message: "goal err")
                }
                return k12OK(#"{"agent":{"profile_revision":2}}"#)
            }
            if path.contains("/prompts/") {
                requests.with { $0.append((path, k12JSONBody(request))) }
                return k12OK(#"{"prompt_id":"p-goal","accepted_as":"turn"}"#)
            }
            return nil
        })
        let client = k12MakeClient()
        defer { _Concurrency.Task { await client.stopLive() } }
        let store = k12MakeStore(client)
        defer { store.disconnect() }
        await store.connect()
        try #require(store.phase == .connected)
        await store.select("s1")

        let empty = await store.createGoal(objective: "   ")
        guard case let .failure(msgEmpty, codeEmpty) = empty else {
            Issue.record("空目标应失败"); return
        }
        #expect(codeEmpty == 40917)
        #expect(msgEmpty == "目标描述不能为空。")

        let tooLong = await store.createGoal(objective: String(repeating: "长", count: 4_001))
        guard case let .failure(msgLong, codeLong) = tooLong else {
            Issue.record("超长目标应失败"); return
        }
        #expect(codeLong == 40918)
        #expect(msgLong == "目标描述太长了，请精简后重试。")
        #expect(requests.value.isEmpty)

        let ok = await store.createGoal(objective: "发布 1.0")
        #expect(ok == .success)
        #expect(store.sendError == nil)
        #expect(store.commandNotice == "已创建目标")

        let profileConfigs = requests.value.compactMap {
            $0.path.hasSuffix("/profile") ? $0.config : nil
        }
        #expect(profileConfigs.last?["goal_objective"] as? String == "发布 1.0")
        #expect(profileConfigs.last?["plan_mode"] as? Bool == false)
        #expect(profileConfigs.last?["tower_mode"] as? Bool == false)
        let promptBodies = requests.value.compactMap {
            $0.path.contains("/prompts/") ? $0.config : nil
        }
        #expect((promptBodies.last?["content"] as? [[String: Any]])?.first?["text"] as? String
            == "发布 1.0")

        failCode.set(40913)
        let conflict = await store.createGoal(objective: "另一个目标")
        guard case let .failure(msgConflict, codeConflict) = conflict else {
            Issue.record("40913 应失败"); return
        }
        #expect(codeConflict == 40913)
        #expect(msgConflict == "当前会话已有一个进行中的目标，请先取消它再创建新目标。")
        #expect(store.sendError == msgConflict)
    }

    @Test("controlGoal/editGoal 发送正确 goal_control 并映射 40916 官方文案")
    func controlAndEditGoalFlow() async throws {
        let configs = K12Box<[[String: Any]]>([])
        let failCode = K12Box<Int?>(nil)
        k12Respond(extra: { request in
            if request.url?.path.hasSuffix("/profile") == true {
                let config = k12JSONBody(request)?["agent_config"] as? [String: Any] ?? [:]
                configs.with { $0.append(config) }
                if let code = failCode.value {
                    return k12Envelope(code: code, message: "goal err")
                }
                return k12OK(#"{"agent":{"profile_revision":2}}"#)
            }
            return nil
        })
        let client = k12MakeClient()
        defer { _Concurrency.Task { await client.stopLive() } }
        let store = k12MakeStore(client)
        defer { store.disconnect() }
        await store.connect()
        try #require(store.phase == .connected)
        await store.select("s1")

        #expect(await store.controlGoal("pause") == .success)
        #expect(configs.value.last?["goal_control"] as? String == "pause")
        #expect(await store.controlGoal("resume") == .success)
        #expect(configs.value.last?["goal_control"] as? String == "resume")
        #expect(await store.editGoal(objective: "新目标") == .success)
        #expect(configs.value.last?["goal_objective"] as? String == "新目标")
        #expect(configs.value.last?["goal_control"] as? String == "edit")

        failCode.set(40916)
        let failed = await store.controlGoal("resume")
        guard case let .failure(message, code) = failed else {
            Issue.record("40916 应失败"); return
        }
        #expect(code == 40916)
        #expect(message == "这个目标无法恢复（可能已取消或已完成）。")
        #expect(store.sendError == message)
    }

    @Test("undoFromMessage 提交 turn_id、移除该轮消息、原文回填草稿并映射 40911 文案")
    func undoFromMessageFlow() async throws {
        let undoBody = K12Box<[String: Any]?>(nil)
        let removedJSON = K12Box<String>(#"["t1"]"#)
        let failUndo = K12Box(false)
        k12Respond(extra: { request in
            if request.url?.path.hasSuffix(":undo") == true {
                undoBody.set(k12JSONBody(request))
                if failUndo.value {
                    return k12Envelope(
                        code: 40911, message: "undo failed",
                        dataJSON: #"{"reason":"compaction_boundary","requested_count":1,"undoable_count":0}"#
                    )
                }
                return k12OK(#"{"removed_turn_ids":\#(removedJSON.value)}"#)
            }
            return nil
        })
        let client = k12MakeClient()
        defer { _Concurrency.Task { await client.stopLive() } }
        let store = k12MakeStore(client)
        defer { store.disconnect() }
        await store.connect()
        try #require(store.phase == .connected)
        await store.select("s1")

        let userMessage = RemoteMessage(
            id: "u1", role: .user, text: "原始提问",
            sourceTurnID: "t1", canUndo: true
        )
        let assistantMessage = RemoteMessage(
            id: "a1", role: .assistant, text: "回答", completedMilliseconds: 1,
            sourceTurnID: "t1"
        )
        let laterUser = RemoteMessage(
            id: "u2", role: .user, text: "后续", sourceTurnID: "t2", canUndo: true
        )
        store.handle(.snapshot(
            sessionID: "s1", messages: [userMessage, assistantMessage, laterUser], hasMore: false
        ))
        #expect(store.messages.count == 3)

        let drafted = K12Box<String?>(nil)
        let ok = await store.undoFromMessage(userMessage, onDraftText: { drafted.set($0) })
        #expect(ok)
        #expect(undoBody.value?["turn_id"] as? String == "t1")
        #expect(drafted.value == "原始提问")
        #expect(store.messages.map(\.id) == ["u2"])
        #expect(store.sendError == nil)

        removedJSON.set(#"["t2"]"#)
        let okNoCallback = await store.undoFromMessage(laterUser)
        #expect(okNoCallback)
        #expect(store.messages.isEmpty)
        #expect(store.pendingDraftText == "后续")
        store.clearPendingDraftText()

        failUndo.set(true)
        let failed = await store.undoFromMessage(userMessage)
        #expect(!failed)
        #expect(store.sendError == "不能撤销到压缩上下文边界之前的消息")
    }
}
