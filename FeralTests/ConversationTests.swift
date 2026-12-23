import Foundation
import SwiftData
import Testing

@testable import Feral

@MainActor
@Suite("会话分组", .serialized)
struct ConversationTests {
    @Test("没记录时落在遗留会话上，升级前的消息不会各自成一段")
    func defaultsToLegacyConversation() throws {
        #expect(KimiConversationStore.current(in: try isolated()) == KimiChatMessage.legacyConversation)
    }

    @Test("开新会话换一个 id，而且记得住")
    func startNewPersists() throws {
        let defaults = try isolated()
        let first = KimiConversationStore.startNew(in: defaults)
        #expect(first != KimiChatMessage.legacyConversation)
        #expect(KimiConversationStore.current(in: defaults) == first)

        let second = KimiConversationStore.startNew(in: defaults)
        #expect(second != first)
        #expect(KimiConversationStore.current(in: defaults) == second)
    }

    @Test("生成或搜索中不能再发一句，空闲时才允许")
    func sendOnlyWhenIdle() {
        #expect(ChatStore.allowsSending(isSending: false, isSearching: false))
        #expect(!ChatStore.allowsSending(isSending: true, isSearching: false))
        #expect(!ChatStore.allowsSending(isSending: false, isSearching: true))
    }

    @Test("切到历史会话要记住，下次启动还在这段")
    func selectPersists() throws {
        let defaults = try isolated()
        let target = UUID()
        KimiConversationStore.select(target, in: defaults)

        #expect(KimiConversationStore.current(in: defaults) == target)
    }

    @Test("存了个坏值就退回遗留会话，不崩")
    func corruptValueFallsBack() throws {
        let defaults = try isolated()
        defaults.set("not-a-uuid", forKey: KimiConversationStore.defaultsKey)

        #expect(KimiConversationStore.current(in: defaults) == KimiChatMessage.legacyConversation)
    }

    @Test("界面只显示当前会话，旧的不叠在同一屏上")
    func screenShowsCurrentConversationOnly() throws {
        let store = try makeStore()
        let old = try isolatedConversationID()
        try insert(role: .user, content: "上一段的问", conversation: old)
        try insert(role: .assistant, content: "上一段的答", conversation: old)
        try insert(role: .user, content: "这次的问", conversation: store.conversationID)
        store.reload()

        #expect(store.messages.map(\.content) == ["这次的问"])
        #expect(store.recentTurns().map(\.content) == ["这次的问"])
        #expect(store.conversations.count == 2, "两段都在历史列表里")
    }

    @Test("预算充足时短历史不再硬切 6 条（超长截断由 token 预算测试覆盖）")
    func historyIsCapped() throws {
        let store = try makeStore()
        for index in 1...8 {
            try insert(role: .user, content: "第 \(index) 句", conversation: store.conversationID)
        }
        store.reload()

        let history = store.recentTurns()
        #expect(history.count == 8)
        #expect(history.first?.content == "第 1 句")
        #expect(history.last?.content == "第 8 句")
    }

    @Test("自动重发时历史里不再带上刚问的这句")
    func retryHistoryDropsTrailingUserMessage() throws {
        let store = try makeStore()
        try insert(role: .user, content: "上一问", conversation: store.conversationID)
        try insert(role: .assistant, content: "上一答", conversation: store.conversationID)
        try insert(role: .user, content: "被打断的问", conversation: store.conversationID)
        store.reload()

        let history = store.recentTurns(droppingTrailingUser: true)

        #expect(history.map(\.content) == ["上一问", "上一答"])
    }

    @Test("开新会话：界面清空，旧会话进列表")
    func startNewClearsScreenButKeepsHistory() throws {
        let store = try makeStore()
        try insert(role: .user, content: "旧问题", conversation: store.conversationID)
        store.reload()
        let oldID = store.conversationID

        store.startNewConversation()

        #expect(store.messages.isEmpty, "新会话是干净的一屏")
        #expect(store.recentTurns().isEmpty)
        #expect(store.conversationIsEmpty)
        #expect(store.conversations.map(\.id) == [oldID], "旧的没丢，在历史列表里")
    }

    @Test("切回历史会话：消息回来，历史跟上，还能接着聊")
    func switchBackResumesConversation() throws {
        let store = try makeStore()
        let oldID = try isolatedConversationID()
        try insert(role: .user, content: "帮我想个标题", conversation: oldID)
        try insert(role: .assistant, content: "给你三个方向", conversation: oldID)
        store.reload()
        store.startNewConversation()
        #expect(store.messages.isEmpty)

        store.switchTo(oldID)

        #expect(store.conversationID == oldID)
        #expect(store.messages.map(\.content) == ["帮我想个标题", "给你三个方向"])
        #expect(store.recentTurns().count == 2, "接着聊要带上这段的历史")
    }

    @Test("切到同一段是空操作，不做多余的重载")
    func switchToSameIsNoop() throws {
        let store = try makeStore()
        try insert(role: .user, content: "问题", conversation: store.conversationID)
        store.reload()

        store.switchTo(store.conversationID)

        #expect(store.messages.count == 1)
    }

    @Test("删掉当前会话：消息清掉，并开一段新的")
    func deleteCurrentStartsFresh() throws {
        let store = try makeStore()
        try insert(role: .user, content: "要删的", conversation: store.conversationID)
        store.reload()
        let doomed = store.conversationID

        store.deleteConversation(doomed)

        #expect(store.conversationID != doomed)
        #expect(store.messages.isEmpty)
        #expect(store.conversations.isEmpty)
    }

    @Test("删掉非当前会话不影响当前这段")
    func deleteOtherKeepsCurrent() throws {
        let store = try makeStore()
        let other = try isolatedConversationID()
        try insert(role: .user, content: "别人的", conversation: other)
        try insert(role: .user, content: "我的", conversation: store.conversationID)
        store.reload()
        let mine = store.conversationID

        store.deleteConversation(other)

        #expect(store.conversationID == mine)
        #expect(store.messages.map(\.content) == ["我的"])
        #expect(store.conversations.map(\.id) == [mine])
    }

    @Test("置顶的会话排在最前，并单独归到置顶分组")
    func pinnedSortsFirstAndGetsOwnSection() throws {
        let store = try makeStore()
        let pinnedID = try isolatedConversationID()
        try insert(role: .user, content: "置顶我", conversation: pinnedID)
        try insert(role: .user, content: "最近的", conversation: store.conversationID)
        store.reload()

        store.togglePinned(pinnedID)

        #expect(store.conversations.first?.id == pinnedID)
        #expect(store.conversations.first?.isPinned == true)
        #expect(store.isPinned(pinnedID))
        let sections = ConversationLog.sections(from: store.conversations)
        #expect(sections.first?.title == "置顶")
        #expect(sections.first?.conversations.map(\.id) == [pinnedID])
    }

    @Test("取消置顶后回到按时间排序")
    func unpinRestoresTimeOrder() throws {
        let store = try makeStore()
        let pinnedID = try isolatedConversationID()
        try insert(role: .user, content: "置顶我", conversation: pinnedID)
        try insert(role: .user, content: "最近的", conversation: store.conversationID)
        store.reload()
        store.togglePinned(pinnedID)
        #expect(store.conversations.first?.id == pinnedID)

        store.togglePinned(pinnedID)

        #expect(store.conversations.first?.id == store.conversationID)
        #expect(store.isPinned(pinnedID) == false)
    }

    @Test("重命名覆盖自动标题，留空恢复")
    func renameOverridesTitle() throws {
        let store = try makeStore()
        try insert(role: .user, content: "自动标题", conversation: store.conversationID)
        store.reload()

        store.renameConversation(store.conversationID, to: "我的名字")
        #expect(store.conversations.first?.title == "我的名字")

        store.renameConversation(store.conversationID, to: "  ")
        #expect(store.conversations.first?.title == "自动标题")
    }

    @Test("删会话同时清掉置顶和自定义标题")
    func deleteClearsMetadata() throws {
        let defaults = try isolated()
        let store = ChatStore(
            modelContext: try TestStore.freshContext(),
            runtime: RuntimeStore(),
            defaults: defaults
        )
        try insert(role: .user, content: "要删的", conversation: store.conversationID)
        store.reload()
        let doomed = store.conversationID
        store.togglePinned(doomed)
        store.renameConversation(doomed, to: "临时名字")

        store.deleteConversation(doomed)

        #expect(ConversationMetadataStore.isPinned(doomed, in: defaults) == false)
        #expect(ConversationMetadataStore.title(for: doomed, in: defaults) == nil)
    }

    @Test("内容搜索覆盖所有会话，并优先用自定义标题")
    func searchMessagesAcrossConversations() throws {
        let store = try makeStore()
        let other = try isolatedConversationID()
        try insert(role: .user, content: "今天讨论关键词", conversation: store.conversationID)
        try insert(role: .assistant, content: "关键词在另一段", conversation: other)
        store.reload()
        store.renameConversation(other, to: "我的旧会话")

        let results = store.searchMessages("关键词")

        #expect(results.count == 2)
        #expect(Set(results.map(\.conversationID)) == [store.conversationID, other])
        #expect(results.contains {
            $0.conversationID == other && $0.conversationTitle == "我的旧会话"
        })
    }

    @Test("搜索中开新会话：立即空屏，旧回合不再写回")
    func newConversationDuringSearchAbortsIt() async throws {
        let defaults = try isolated()
        KimiConversationStore.startNew(in: defaults)
        let store = ChatStore(
            modelContext: try TestStore.freshContext(),
            runtime: RuntimeStore(),
            search: { _, _ in
                try await _Concurrency.Task.sleep(for: .seconds(5))
                return .empty
            },
            shouldSearch: { _, _ in true },
            defaults: defaults
        )
        store.reload()
        let oldID = store.conversationID

        let send = _Concurrency.Task { await store.send("最近有什么新闻", searchEnabled: true) }
        try await waitUntil { store.isSearching }

        let abortedAt = Date()
        store.startNewConversation()
        store.startNewConversation()

        #expect(store.conversationID != oldID)
        #expect(store.messages.isEmpty, "新会话是空屏")
        #expect(!store.isSending)
        #expect(!store.isSearching)

        await send.value
        #expect(
            Date().timeIntervalSince(abortedAt) < 1,
            "旧搜索要立刻取消，不能等它跑完"
        )

        #expect(store.messages.isEmpty, "被打断的旧回合不能写进新会话")
        store.switchTo(oldID)
        #expect(store.messages.map(\.content) == ["最近有什么新闻"], "旧会话只留已落库的用户消息")
        #expect(store.messages.allSatisfy { $0.role != .failure }, "搜索中断不落失败提示")
    }

    @Test("旧回合收尾不能改掉新一轮的发送状态")
    func abortedRunDoesNotClobberNewTurn() async throws {
        let defaults = try isolated()
        KimiConversationStore.startNew(in: defaults)
        let gate = SearchGate()
        let store = ChatStore(
            modelContext: try TestStore.freshContext(),
            runtime: RuntimeStore(),
            search: { _, _ in
                await gate.wait()
                return .empty
            },
            shouldSearch: { _, _ in true },
            defaults: defaults
        )
        store.reload()

        let first = _Concurrency.Task { await store.send("旧问题", searchEnabled: true) }
        try await waitUntil { gate.started == 1 }

        store.startNewConversation()
        let second = _Concurrency.Task { await store.send("新问题", searchEnabled: true) }
        try await waitUntil { gate.started == 2 }

        // 旧回合在第二轮搜索中才收尾：世代校验必须让它闭嘴。
        gate.releaseFirst()
        await first.value
        #expect(store.isSending, "旧回合收尾不能把新一轮的发送状态关掉")
        #expect(store.isSearching, "旧回合收尾不能关掉新一轮的搜索状态")

        store.stop()
        gate.releaseFirst()
        await second.value
        #expect(!store.isSending)
        #expect(!store.isSearching)
        #expect(store.messages.map(\.content) == ["新问题"], "新会话只留着新一轮的用户消息")
    }

    @Test("后台中断后再开新会话，回前台不重发")
    func backgroundThenNewConversationDoesNotResume() async throws {
        let defaults = try isolated()
        KimiConversationStore.startNew(in: defaults)
        let store = ChatStore(
            modelContext: try TestStore.freshContext(),
            runtime: RuntimeStore(),
            search: { _, _ in
                try await _Concurrency.Task.sleep(for: .seconds(5))
                return .empty
            },
            shouldSearch: { _, _ in true },
            defaults: defaults
        )
        store.reload()

        let send = _Concurrency.Task { await store.send("旧问题", searchEnabled: true) }
        try await waitUntil { store.isSearching }

        store.setAppActive(false)
        store.startNewConversation()
        store.setAppActive(true)

        await send.value
        try await _Concurrency.Task.sleep(for: .milliseconds(50))
        #expect(store.messages.isEmpty, "回前台不能把旧问题重发进新会话")
        #expect(!store.isSending)
    }

    private func waitUntil(
        timeout: TimeInterval = 2,
        _ condition: () -> Bool
    ) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition(), Date() < deadline {
            try await _Concurrency.Task.sleep(for: .milliseconds(20))
        }
        #expect(condition(), "等待条件超时")
    }

    // MARK: - 夹具

    @MainActor
    private func makeStore() throws -> ChatStore {
        ChatStore(
            modelContext: try TestStore.freshContext(),
            runtime: RuntimeStore(),
            defaults: try isolated()
        )
    }

    @MainActor
    private func insert(role: ChatRole, content: String, conversation: UUID) throws {
        TestStore.context.insert(
            KimiChatMessage(role: role, content: content, conversationID: conversation)
        )
        try TestStore.context.save()
    }

    /// 一个跟默认值不同的会话 id，并且把它记进当前值，方便断言。
    private func isolatedConversationID() throws -> UUID {
        KimiConversationStore.startNew(in: try isolated())
    }

    private func isolated() throws -> UserDefaults {
        try #require(UserDefaults(suiteName: "conversation-tests-\(UUID().uuidString)"))
    }
}

/// 让测试控制搜索何时返回；不响应取消，用来制造「旧回合在新一轮之后才收尾」。
@MainActor
private final class SearchGate {
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private(set) var started = 0

    func wait() async {
        started += 1
        await withCheckedContinuation { continuation in
            waiters.append(continuation)
        }
    }

    func releaseFirst() {
        guard !waiters.isEmpty else { return }
        waiters.removeFirst().resume()
    }
}

@Suite("历史会话列表")
struct ConversationLogTests {
    @Test("标题取第一条用户消息，截到 24 字")
    func titleFromFirstUserMessage() throws {
        let id = UUID()
        let messages = [
            message(.user, "帮我想个标题", id, at: 100),
            message(.assistant, "给你三个方向", id, at: 200),
        ]

        #expect(ConversationLog.summaries(from: messages).first?.title == "帮我想个标题")
    }

    @Test("标题过长要截断")
    func titleIsTruncated() throws {
        let long = String(repeating: "长", count: 40)
        let summaries = ConversationLog.summaries(from: [message(.user, long, UUID(), at: 100)])

        let title = try #require(summaries.first?.title)
        #expect(title.count == 25, "24 个字加一个省略号")
        #expect(title.hasSuffix("…"))
    }

    @Test("只有回答没有提问时不空白")
    func titleFallback() throws {
        let summaries = ConversationLog.summaries(from: [message(.assistant, "我先说的", UUID(), at: 100)])

        #expect(summaries.first?.title == "（只有回答）")
    }

    @Test("标题取第一行，不带换行")
    func titleUsesFirstLine() throws {
        let text = "第一行\n第二行"
        let summaries = ConversationLog.summaries(from: [message(.user, text, UUID(), at: 100)])

        #expect(summaries.first?.title == "第一行")
    }

    @Test("按最近活动倒序，条数对得上")
    func sortedByRecentActivity() throws {
        let old = UUID()
        let fresh = UUID()
        let messages = [
            message(.user, "旧的", old, at: 100),
            message(.user, "新的", fresh, at: 300),
            message(.assistant, "新的回答", fresh, at: 400),
        ]

        let summaries = ConversationLog.summaries(from: messages)

        #expect(summaries.map(\.id) == [fresh, old])
        #expect(summaries.first?.messageCount == 2)
        #expect(summaries.last?.messageCount == 1)
    }

    @Test("超过上限只留最近的")
    func respectsLimit() throws {
        let messages = (0..<5).map { index in
            message(.user, "第 \(index) 句", UUID(), at: TimeInterval(index))
        }

        #expect(ConversationLog.summaries(from: messages, limit: 3).count == 3)
    }

    @Test("空输入不出列表")
    func emptyInput() {
        #expect(ConversationLog.summaries(from: []).isEmpty)
        #expect(ConversationLog.sections(from: []).isEmpty)
    }

    @Test("按今天昨天近七天和月份分组")
    func groupsByRelativeDayAndMonth() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "Asia/Shanghai"))
        let now = try #require(calendar.date(from: DateComponents(
            timeZone: calendar.timeZone,
            year: 2026,
            month: 12,
            day: 3,
            hour: 12
        )))
        let today = UUID()
        let yesterday = UUID()
        let recent = UUID()
        let november = UUID()
        let lastYear = UUID()
        let messages = [
            message(.user, "今天", today, at: now.timeIntervalSince1970),
            message(.user, "昨天", yesterday, at: now.addingTimeInterval(-86_400).timeIntervalSince1970),
            message(.user, "近七天", recent, at: now.addingTimeInterval(-3 * 86_400).timeIntervalSince1970),
            message(.user, "十一月", november, at: now.addingTimeInterval(-20 * 86_400).timeIntervalSince1970),
            message(.user, "去年", lastYear, at: now.addingTimeInterval(-350 * 86_400).timeIntervalSince1970),
        ]

        let sections = ConversationLog.sections(
            from: ConversationLog.summaries(from: messages),
            now: now,
            calendar: calendar
        )

        #expect(sections.map(\.title) == ["今天", "昨天", "7 天内", "2026年11月", "2025年12月"])
        #expect(sections[0].conversations.map(\.id) == [today])
        #expect(sections[1].conversations.map(\.id) == [yesterday])
        #expect(sections[2].conversations.map(\.id) == [recent])
        #expect(sections[3].conversations.map(\.id) == [november])
        #expect(sections[4].conversations.map(\.id) == [lastYear])
    }

    @Test("摘要取最后一条消息的第一行")
    func previewFromLastMessage() throws {
        let id = UUID()
        let messages = [
            message(.user, "第一句", id, at: 100),
            message(.assistant, "最后一句\n还有下一行", id, at: 200),
        ]

        #expect(ConversationLog.summaries(from: messages).first?.preview == "最后一句")
    }

    @Test("摘要超长截到 40 字")
    func previewIsTruncated() {
        let long = String(repeating: "长", count: 60)
        let summaries = ConversationLog.summaries(from: [message(.user, long, UUID(), at: 100)])
        let preview = summaries.first?.preview ?? ""

        #expect(preview.count == 41, "40 个字加一个省略号")
        #expect(preview.hasSuffix("…"))
    }

    @Test("只有图片附件时摘要显示占位")
    func previewShowsImagePlaceholder() {
        let id = UUID()
        let message = message(.user, "", id, at: 100)
        message.attachments = [ChatAttachment(kind: .image, fileName: "a.png")]

        #expect(ConversationLog.summaries(from: [message]).first?.preview == "[图片]")
    }

    @Test("失败消息不参与摘要")
    func previewSkipsFailure() {
        let id = UUID()
        let messages = [
            message(.assistant, "正常回答", id, at: 100),
            message(.failure, "网络错误", id, at: 200),
        ]

        #expect(ConversationLog.summaries(from: messages).first?.preview == "正常回答")
    }

    private func message(
        _ role: ChatRole,
        _ content: String,
        _ conversation: UUID,
        at offset: TimeInterval
    ) -> KimiChatMessage {
        KimiChatMessage(
            role: role,
            content: content,
            createdAt: Date(timeIntervalSince1970: offset),
            conversationID: conversation
        )
    }
}

@Suite("语音播报设置")
struct SpeechSettingsTests {
    @Test("默认关闭，存了就能读回来")
    func defaultsOffAndPersists() throws {
        let defaults = try #require(UserDefaults(suiteName: "speech-tests-\(UUID().uuidString)"))

        #expect(SpeechSettings.enabled(in: defaults) == false)

        SpeechSettings.save(enabled: true, to: defaults)
        #expect(SpeechSettings.enabled(in: defaults))
    }
}
