import Foundation
import SwiftData
import SwiftusLLM

/// 上下文窗口与 token 估算。估算宁大勿小，保证预算判断偏保守。
struct ContextBudget: Sendable {
    /// 模型没有提供 contextLimit 时的保守默认窗口（48k）。
    static let fallbackContextLimit = 48_000
    /// 触发压缩的比例阈值（contextLimit * 0.78）。
    static let triggerRatio = 0.78
    /// 给模型输出预留的 token 数（12k）。
    static let outputReserve = 12_000
    /// 每条消息在角色/封装上的固定 token 开销估计。
    static let perMessageOverhead = 4
    /// 首条用户消息钉住时的 token 当量上限。
    static let pinnedMaxTokens = 2_000

    /// 保守 token 估算公式（同时满足两条保守下界并取较大值，且对前缀严格单调不减）：
    /// - `weighted = ceil(中日韩表意/标点字符数 * 1.0 + 其它字符数 / 3.0)`（中文按约 1 token/字，英文按约 3 字符/token）
    /// - `floor = ceil(总字符数 / 2.0)`（保证不低于「字符数/2」的保守线，英文代码混合也不低估）
    /// - `estimate = max(weighted, floor)`
    /// 字符数与两类字符计数随前缀追加都只增不减，`ceil` 与 `max` 均单调，因此估算对追加字符单调不减。
    static func estimateTokens(_ text: String) -> Int {
        guard !text.isEmpty else { return 0 }
        var cjk = 0
        var other = 0
        for scalar in text.unicodeScalars {
            let v = scalar.value
            if (0x4E00...0x9FFF).contains(v)
                || (0x3400...0x4DBF).contains(v)
                || (0x3000...0x303F).contains(v)
                || (0xFF00...0xFFEF).contains(v) {
                cjk += 1
            } else {
                other += 1
            }
        }
        let weighted = Int(ceil(Double(cjk) + Double(other) / 3.0))
        let halfCharacters = Int(ceil(Double(text.count) / 2.0))
        return max(weighted, halfCharacters)
    }

    /// 当前模型可用的上下文窗口上限：优先 `contextLimit`，缺失时退回保守默认。
    static func limit(for model: ChatModel?) -> Int {
        if let limit = model?.contextLimit, limit > 0 { return limit }
        return fallbackContextLimit
    }

    /// 留给历史（首条/摘要/近期消息）的 token 预算：`contextLimit * 0.78 - 输出预留`，下限兜底防小窗口测试算出负数。
    static func historyBudget(contextLimit: Int) -> Int {
        guard contextLimit > 0 else { return 16_000 }
        let ratioBudget = Int(Double(contextLimit) * triggerRatio)
        let reserve = min(outputReserve, contextLimit / 5)
        return max(256, ratioBudget - reserve)
    }
}

/// 滚动上下文压缩与内存历史组装。纯函数为主，不直接改原始消息；reminder 只在内存出现，绝不落库。
enum ContextCompactor {
    static let emptyUserPlaceholder = "[用户发送了图片或附件]"
    static let emptyAssistantPlaceholder = "[助手暂未留下正文]"

    /// 接棒前缀：改编自 Kimi `compaction-summary-prefix.md` 的纯对话版本，不提 shell / 本地文件 / 工具。
    static let summaryHandoffPrefix = """
    前情接棒摘要：此前的对话已压缩成下面的摘要，用来腾出上下文。请把它当作你自己整理的工作笔记，\
    接着已有思路继续，不要从头重来。摘要中写明已完成的事不必重做，写明已确认的结果可直接沿用；\
    标为「未验证」或不确定的内容在依赖前请先核实。上方保留的首条用户消息与下方后续消息是原文，\
    更早的用户诉求已并入本摘要并注明处理进度。
    """

    /// 中断说明：上一轮被用户打断未完成，下一条 user 消息继续对话，不主动向用户提及提醒本身。
    static let interruptionReminder = """
    <system-reminder>上一轮助手的回答被用户中途停止，内容尚未完成；用户随后直接继续了对话。\
    请承接当前语境自然回应用户的最新消息，需要时再补齐没说完的部分。\
    不要向用户主动提及这条提醒或「被停止」标记本身。</system-reminder>
    """

    // MARK: - 历史组装

    /// 组装发给模型的历史（不含 system 与本轮最后的 question）：
    /// - 有有效摘要：`[首条用户消息(保头截断)] + [user 接棒摘要] + [按 summarizedThroughDate 未覆盖、且再按剩余预算从尾往头截断的尾部]`。
    /// - 无摘要：按 token 预算（`contextLimit * 0.78 - 输出预留`）从最新往旧连续选消息，不再硬切 6 条。
    /// - 清理历史尾部 `（已停止）` 后缀；被停止的 assistant 后（下一条 user 文本前，或末尾独立的 user reminder）附 `<system-reminder>`。
    /// - 任何 `LlmMessage.content` 都保证非空。
    static func assembleHistory(
        messages: [KimiChatMessage],
        summary: ChatContextSummary?,
        contextLimit: Int
    ) -> [LlmMessage] {
        let budget = ContextBudget.historyBudget(contextLimit: contextLimit)
        let turns = messages.filter { $0.role != .failure }
        guard !turns.isEmpty else { return [] }

        if let summary, !summary.summaryText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let pinnedSource = turns.first(where: { $0.role == .user })
            let pinnedCap = min(ContextBudget.pinnedMaxTokens, max(128, budget / 2))

            var head: [LlmMessage] = []
            var pinnedTokens = 0
            if let pinnedSource {
                let pinnedText = truncateToTokenBudget(cleanedText(for: pinnedSource), maxTokens: pinnedCap)
                pinnedTokens = ContextBudget.estimateTokens(pinnedText) + ContextBudget.perMessageOverhead
                head.append(LlmMessage("user", pinnedText))
            }

            let summaryText = summaryHandoffPrefix + "\n\n" + summary.summaryText.trimmingCharacters(in: .whitespacesAndNewlines)
            let summaryTokens = ContextBudget.estimateTokens(summaryText) + ContextBudget.perMessageOverhead
            head.append(LlmMessage("user", summaryText))

            // 剩余预算严格留给尾部，防尾部本身超窗。
            let remaining = max(0, budget - pinnedTokens - summaryTokens)
            let uncovered = turns.filter { message in
                message.createdAt > summary.summarizedThroughDate && message.id != pinnedSource?.id
            }
            let packed = packNewestToOldest(uncovered, budget: remaining, forceNewest: false)
            var tail = packed.messages
            if packed.truncated {
                // 因预算截掉更老内容后，若尾部开头成了没头没尾的孤儿回答，去掉开头的连续 assistant。
                while tail.count > 1, tail.first?.role == .assistant {
                    tail.removeFirst()
                }
            }
            return head + renderWithInterruptionReminders(tail)
        }

        let packed = packNewestToOldest(turns, budget: budget, forceNewest: true)
        return renderWithInterruptionReminders(packed.messages)
    }

    /// 压缩触发判断：`used >= contextLimit * 0.78` 或 `used + 输出预留(12k) >= contextLimit`。
    /// 有摘要时只统计「摘要本身 + 摘要未覆盖的尾部」，因此压缩生效后会回落到阈值以下，不会死循环。
    static func shouldCompact(
        messages: [KimiChatMessage],
        summary: ChatContextSummary?,
        contextLimit: Int
    ) -> Bool {
        let limit = contextLimit > 0 ? contextLimit : ContextBudget.fallbackContextLimit
        let turns = messages.filter { $0.role != .failure }
        guard !turns.isEmpty else { return false }

        let used: Int
        if let summary, !summary.summaryText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let summaryTokens = ContextBudget.estimateTokens(summary.summaryText)
            let tail = turns.filter { $0.createdAt > summary.summarizedThroughDate }
            used = summaryTokens + messageTokens(tail)
        } else {
            used = messageTokens(turns)
        }

        let ratioHit = Double(used) >= Double(limit) * ContextBudget.triggerRatio
        let reserveHit = limit > ContextBudget.outputReserve
            && used + ContextBudget.outputReserve >= limit
        return ratioHit || reserveHit
    }

    // MARK: - 摘要请求 prompt

    /// 组装压缩请求。`messages` 传本次要纳入摘要的对话；`priorSummary` 是上一版摘要（用于滚动合并，避免丢更早事实）。
    static func compactionRequest(
        messages: [KimiChatMessage],
        priorSummary: String?,
        customInstruction: String?
    ) -> (system: String, prompt: String, throughDate: Date, tokensBefore: Int) {
        let turns = messages.filter { $0.role != .failure }
        let throughDate = turns.map(\.createdAt).max() ?? Date()

        let transcript = turns.map { message -> String in
            let body = cleanedText(for: message)
            if message.role == .user {
                return "【用户】\(body)"
            }
            if isStopped(message) {
                return "【助手】\(body)\n（注：这条回答被用户中途停止，内容可能不完整）"
            }
            return "【助手】\(body)"
        }.joined(separator: "\n\n")

        var sections: [String] = []
        if let prior = priorSummary?.trimmingCharacters(in: .whitespacesAndNewlines), !prior.isEmpty {
            sections.append(
                """
                下面是上一版前情摘要。请把它与后续新对话合并成一份完整的新接棒摘要：\
                仍然有效的结论、约束、关键数字与来源 URL 要保留或更新，已经过时的安排可以淘汰；不要只做增量附录。

                <prior_summary>
                \(prior)
                </prior_summary>
                """
            )
        }
        sections.append("<conversation_to_summarize>\n\(transcript)\n</conversation_to_summarize>")
        sections.append("请直接输出一份新的接棒摘要正文（纯文本，不要调用任何工具）。")

        let prompt = sections.joined(separator: "\n\n")
        var tokensBefore = turns.reduce(0) {
            $0 + ContextBudget.estimateTokens(cleanedText(for: $1)) + ContextBudget.perMessageOverhead
        }
        if let prior = priorSummary?.trimmingCharacters(in: .whitespacesAndNewlines), !prior.isEmpty {
            tokensBefore += ContextBudget.estimateTokens(prior)
        }

        return (
            system: compactionSystemPrompt(customInstruction: customInstruction),
            prompt: prompt,
            throughDate: throughDate,
            tokensBefore: tokensBefore
        )
    }

    /// 摘要 system prompt：改编自 Kimi `compaction-instruction.md` 的纯对话版。
    static func compactionSystemPrompt(customInstruction: String?) -> String {
        var text = """
        你正在把一段长对话整理成一份「接棒摘要」，交给接下来接手这段对话的模型（也就是之后的你自己）继续使用。\
        这不是写给读者看的读后感，而是让下一个接手的人不必重读被压缩掉的原文就能无缝继续工作的交接笔记。

        写作要求：
        - 用这段对话原本使用的语言来写（对话是中文就用中文），不要切换成指令所用的语言。
        - 不必套用死板的固定标题格式，让结构贴合对话内容，但下面五类核心信息都要覆盖到位：
          1. 最新诉求与真实意图：用户最新真正想要什么、已经消除的歧义；如果同时存在多个诉求，说清哪一个主导下一步；\
             仍然相关但可能滚出保留区的早期用户要求，把要点（尤其是原始诉求本身）保留下来。
          2. 已拍板的决策与约束，对比未决问题：当前仍然生效的用户偏好、口味禁忌、篇幅与格式要求、环境或条件限制；\
             把已经定下来的选择与理由、和仍悬而未决的问题分开写，既不悄悄重开已定的选择，也不把没定的当成已定。
          3. 已完成的高保真事实：对话里已经给出、查证或确认过的具体结果——关键数字、日期、名称、价格、参数、结论、\
             对比数据、来源 URL 或链接、最终可用版本的文案/代码片段等。保留结果本身而不只是过程；只保留最终可用版本，\
             丢掉中间被推翻的草稿猜测和早已解决的波折。
          4. 尚不知道的缺口：下一步依赖、但这段对话从未确认的信息——没读过的材料、没核实过的数字、用户还没回答的问题。\
             明确点名列出这些缺口，让接手方先去查证或追问，而不是凭猜测填补。
          5. 后续计划与已定细节：接下来先做什么、再做什么；后续步骤的顺序、每一步已定的选择与理由、最终答案应有的形式；\
             已经预见的难点或边界情况及应对办法。你现在掌握的上下文比之后任何一轮都多，把这里能定的事先定下来。
        - 诚实标注不确定性：如果前文只是声称某件事已确认/已完成，但其实并未真正核实（例如未验证的效果、只是口头推测的数字），\
          要明写「未验证」或「待核实」，让接手方核实后再依赖，不能当成既定事实。
        - 篇幅与对话复杂度成正比：长而多轮的讨论值得写细，简单或接近收尾的对话一两句话就够，绝不凑字数。\
          保留下一步真正需要的关键标识、数字、URL 与约束，删掉不影响下一步行动的废话。
        - 只输出摘要正文本身，不要写「以下是摘要」之类的客套开场白，不要调用任何工具——所需信息都在上面的对话材料里。
        """
        if let custom = customInstruction?.trimmingCharacters(in: .whitespacesAndNewlines), !custom.isEmpty {
            text += """


            用户额外指定的本次摘要侧重（在不违背上述诚实与完整性原则的前提下优先满足）：
            \(custom)
            """
        }
        return text
    }

    // MARK: - 溢出识别

    /// 识别上下文窗口溢出：context length / context window / maximum context / too many tokens /
    /// token limit / context_length_exceeded 等，或 HTTP 413。避免把 41300 之类的普通数字或限流误判成溢出。
    static func isContextOverflowError(_ error: Error) -> Bool {
        if let llm = error as? LlmException, llm.statusCode == 413 {
            return true
        }
        let rawStrings = [
            ErrorText.reason(error),
            error.localizedDescription,
            String(describing: error),
            (error as? LlmException)?.message ?? "",
        ]
        let keywords = [
            "context length",
            "context_length",
            "context window",
            "context_window",
            "maximum context",
            "max context",
            "too many tokens",
            "token limit",
            "tokens limit",
            "context limit",
        ]
        let http413Patterns = [
            "http 413", "http/1.1 413", "status 413", "status: 413", "status code 413",
            "statuscode 413", "statuscode: 413", "statuscode=413", "code=413", "error 413",
            "(413)", " 413 ",
        ]
        for raw in rawStrings where !raw.isEmpty {
            let text = raw.lowercased()
            if keywords.contains(where: { text.contains($0) }) { return true }
            if http413Patterns.contains(where: { text.contains($0) }) { return true }
            if text.hasPrefix("413 ") || text.hasPrefix("413:") { return true }
        }
        return false
    }

    // MARK: - 状态展示与提醒辅助

    static func isStopped(_ message: KimiChatMessage) -> Bool {
        message.wasStopped || hasLegacyStoppedSuffix(message.content)
    }

    static func hasLegacyStoppedSuffix(_ content: String) -> Bool {
        legacyStoppedSuffixes.contains { content.hasSuffix($0) }
    }

    /// UI 展示与历史组装共用的正文：剥掉尾部 `\n\n（已停止）`（或半角变体），其余原文不动。
    static func displayContent(for message: KimiChatMessage) -> String {
        strippedStoppedSuffix(message.content)
    }

    /// 日期 + 时区锚点 reminder（含当前日期与 TimeZone.current.identifier），只用于内存组装。
    static func dateTimeReminder(now: Date = Date(), timeZone: TimeZone = .current) -> String {
        let zhFormatter = DateFormatter()
        zhFormatter.locale = Locale(identifier: "zh_CN")
        zhFormatter.timeZone = timeZone
        zhFormatter.dateFormat = "yyyy年M月d日 EEEE"

        let isoFormatter = DateFormatter()
        isoFormatter.locale = Locale(identifier: "en_US_POSIX")
        isoFormatter.timeZone = timeZone
        isoFormatter.dateFormat = "yyyy-MM-dd"

        let dayText = zhFormatter.string(from: now)
        let isoText = isoFormatter.string(from: now)
        return "<system-reminder>当前日期：\(dayText)（\(isoText)）；当前时区：\(timeZone.identifier)。"
            + "涉及「今天、明天、昨天、最近、本周」等相对时间时请以此日期与时区为准。"
            + "这只是时间校准信息，无需向用户提及本提醒。</system-reminder>"
    }

    /// 把日期/时区 reminder 放在末尾 user 正文之前（近因位置，保持 system 与历史前缀缓存不变，且不写入 SwiftData）。
    static func attachingDateTimeReminder(
        to question: String,
        now: Date = Date(),
        timeZone: TimeZone = .current
    ) -> String {
        let reminder = dateTimeReminder(now: now, timeZone: timeZone)
        guard !question.isEmpty else { return reminder }
        return reminder + "\n\n" + question
    }

    // MARK: - 持久化辅助（只动 ChatContextSummary，绝不动 KimiChatMessage）

    @MainActor
    static func latestSummary(for conversationID: UUID, in modelContext: ModelContext) -> ChatContextSummary? {
        sortedSummaries(for: conversationID, in: modelContext).first
    }

    @MainActor
    @discardableResult
    static func upsertSummary(
        for conversationID: UUID,
        summaryText: String,
        summarizedThroughDate: Date,
        tokensBefore: Int,
        tokensAfter: Int,
        in modelContext: ModelContext
    ) -> ChatContextSummary {
        let existing = sortedSummaries(for: conversationID, in: modelContext)
        let now = Date()
        let target: ChatContextSummary
        if let first = existing.first {
            target = first
            target.summaryText = summaryText
            target.summarizedThroughDate = summarizedThroughDate
            target.tokensBefore = tokensBefore
            target.tokensAfter = tokensAfter
            target.updatedAt = now
            for extra in existing.dropFirst() {
                modelContext.delete(extra)
            }
        } else {
            target = ChatContextSummary(
                conversationID: conversationID,
                summaryText: summaryText,
                summarizedThroughDate: summarizedThroughDate,
                tokensBefore: tokensBefore,
                tokensAfter: tokensAfter,
                createdAt: now,
                updatedAt: now
            )
            modelContext.insert(target)
        }
        try? modelContext.save()
        return target
    }

    @MainActor
    static func deleteSummaries(for conversationID: UUID, in modelContext: ModelContext) {
        for summary in sortedSummaries(for: conversationID, in: modelContext) {
            modelContext.delete(summary)
        }
        try? modelContext.save()
    }

    // MARK: - 私有工具

    private static let legacyStoppedSuffixes = ["\n\n（已停止）", "\n\n(已停止)"]

    private static func strippedStoppedSuffix(_ content: String) -> String {
        for suffix in legacyStoppedSuffixes where content.hasSuffix(suffix) {
            return String(content.dropLast(suffix.count))
        }
        return content
    }

    private static func cleanedText(for message: KimiChatMessage) -> String {
        let text = strippedStoppedSuffix(message.content)
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return message.role == .user ? emptyUserPlaceholder : emptyAssistantPlaceholder
        }
        return text
    }

    private static func messageTokens(_ messages: [KimiChatMessage]) -> Int {
        messages.reduce(0) {
            $0 + ContextBudget.estimateTokens(cleanedText(for: $1)) + ContextBudget.perMessageOverhead
        }
    }

    private static func packNewestToOldest(
        _ candidates: [KimiChatMessage],
        budget: Int,
        forceNewest: Bool
    ) -> (messages: [KimiChatMessage], truncated: Bool) {
        var remaining = budget
        var pickedReversed: [KimiChatMessage] = []
        var truncated = false

        for message in candidates.reversed() {
            let cost = ContextBudget.estimateTokens(cleanedText(for: message)) + ContextBudget.perMessageOverhead
            if cost <= remaining || (forceNewest && pickedReversed.isEmpty) {
                pickedReversed.append(message)
                remaining = max(0, remaining - cost)
            } else {
                truncated = true
                break
            }
        }
        if pickedReversed.count < candidates.count { truncated = true }
        return (Array(pickedReversed.reversed()), truncated)
    }

    private static func renderWithInterruptionReminders(_ items: [KimiChatMessage]) -> [LlmMessage] {
        var output: [LlmMessage] = []
        var pendingInterruption = false
        for message in items {
            if message.role == .user {
                var text = cleanedText(for: message)
                if pendingInterruption {
                    text = interruptionReminder + "\n\n" + text
                    pendingInterruption = false
                }
                output.append(LlmMessage("user", text))
            } else {
                output.append(LlmMessage("assistant", cleanedText(for: message)))
                if isStopped(message) { pendingInterruption = true }
            }
        }
        if pendingInterruption {
            // 尾部最后一条本身就是被打断的回答：在 history 末尾补一条 user 角色 reminder，仍在 question 之前。
            output.append(LlmMessage("user", interruptionReminder))
        }
        return output
    }

    private static func truncateToTokenBudget(_ text: String, maxTokens: Int) -> String {
        guard maxTokens > 0 else { return "…" }
        guard ContextBudget.estimateTokens(text) > maxTokens else { return text }
        let characters = Array(text)
        var low = 0
        var high = characters.count
        while low < high {
            let mid = (low + high + 1) / 2
            let candidate = String(characters.prefix(mid)) + "…"
            if ContextBudget.estimateTokens(candidate) <= maxTokens {
                low = mid
            } else {
                high = mid - 1
            }
        }
        return String(characters.prefix(low)) + "…"
    }

    @MainActor
    private static func sortedSummaries(for conversationID: UUID, in modelContext: ModelContext) -> [ChatContextSummary] {
        let predicate = #Predicate<ChatContextSummary> { $0.conversationID == conversationID }
        let descriptor = FetchDescriptor<ChatContextSummary>(predicate: predicate)
        let fetched = (try? modelContext.fetch(descriptor)) ?? []
        return fetched.sorted { lhs, rhs in
            if lhs.updatedAt != rhs.updatedAt { return lhs.updatedAt > rhs.updatedAt }
            return lhs.createdAt > rhs.createdAt
        }
    }
}
