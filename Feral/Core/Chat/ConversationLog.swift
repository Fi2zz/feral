import FeralSharedCore
import Foundation

/// 一次会话的摘要。列表里显示它就是这些，标题取第一条用户消息。
struct ConversationSummary: Identifiable, Equatable {
    var id: UUID
    var title: String
    var messageCount: Int
    var lastActiveAt: Date
    /// 最后一条消息的第一行，列表里当副标题用。
    var preview: String = ""
    /// 用户置顶过；列表会把它排在最前面，并单独归到「置顶」分组。
    var isPinned = false

    /// 列表里的时间：今天给时分，更早给月日。
    var timeText: String {
        Calendar.current.isDateInToday(lastActiveAt)
            ? Self.timeFormatter.string(from: lastActiveAt)
            : DateFormat.monthDayText(lastActiveAt)
    }

    private static let timeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "HH:mm"
        return formatter
    }()
}

struct ConversationSection: Identifiable, Equatable {
    let title: String
    let conversations: [ConversationSummary]
    var id: String { title }
}

/// 会话从消息里推导，不另建一张表——省掉「会话表与消息不同步」这类问题。
///
/// 空会话（开了还没说话）不会出现在列表里：它没有消息，也就没什么可显示的。
/// 当前会话由 `KimiConversationStore` 记住，不靠列表推断。
enum ConversationLog {
    /// 置顶排最前，其余按最近活动倒序。`limit` 默认 500 防止列表无限长又不轻易截断历史。
    static func summaries(
        from messages: [KimiChatMessage],
        limit: Int = 500,
        pinned: Set<UUID> = [],
        titles: [UUID: String] = [:],
        generatedTitles: [UUID: String] = [:]
    ) -> [ConversationSummary] {
        let grouped = Dictionary(grouping: messages, by: \.conversationID)
        let summaries = grouped.compactMap { id, items -> ConversationSummary? in
            guard let lastActiveAt = items.map(\.createdAt).max() else { return nil }
            return ConversationSummary(
                id: id,
                title: titles[id] ?? generatedTitles[id] ?? fallbackTitle(of: items),
                messageCount: items.count,
                lastActiveAt: lastActiveAt,
                preview: preview(of: items),
                isPinned: pinned.contains(id)
            )
        }
        let sorted = summaries.sorted {
            if $0.isPinned != $1.isPinned { return $0.isPinned }
            return $0.lastActiveAt > $1.lastActiveAt
        }
        return Array(sorted.prefix(limit))
    }

    static func sections(
        from summaries: [ConversationSummary],
        now: Date = .init(),
        calendar: Calendar = .current
    ) -> [ConversationSection] {
        let pinned = summaries.filter(\.isPinned)
        let rest = summaries.filter { !$0.isPinned }
        let todayStart = calendar.startOfDay(for: now)
        let yesterdayStart = calendar.date(byAdding: .day, value: -1, to: todayStart) ?? todayStart
        let recentStart = calendar.date(byAdding: .day, value: -7, to: todayStart) ?? todayStart
        let today = rest.filter { calendar.isDate($0.lastActiveAt, inSameDayAs: now) }
        let yesterday = rest.filter { $0.lastActiveAt >= yesterdayStart && $0.lastActiveAt < todayStart }
        let recent = rest.filter { $0.lastActiveAt >= recentStart && $0.lastActiveAt < yesterdayStart }
        let older = rest.filter { $0.lastActiveAt < recentStart }
        let monthGroups = Dictionary(grouping: older) { monthStart(for: $0.lastActiveAt, calendar: calendar) }
        let monthSections = monthGroups.keys.sorted(by: >).map {
            makeSection(DateFormat.monthTitleText($0), monthGroups[$0] ?? [])
        }
        return ([
            makeSection("置顶", pinned),
            makeSection("今天", today),
            makeSection("昨天", yesterday),
            makeSection("7 天内", recent),
        ] + monthSections).filter { !$0.conversations.isEmpty }
    }

    private static func makeSection(_ title: String, _ conversations: [ConversationSummary]) -> ConversationSection {
        ConversationSection(title: title, conversations: conversations)
    }

    private static func monthStart(for date: Date, calendar: Calendar) -> Date {
        let components = calendar.dateComponents([.year, .month], from: date)
        return calendar.date(from: components) ?? date
    }

    static func messages(_ all: [KimiChatMessage], in conversationID: UUID) -> [KimiChatMessage] {
        all.filter { $0.conversationID == conversationID }
    }

    /// 最后一条消息的第一行，最多 40 字；没有正文时用附件占位。
    private static func preview(of messages: [KimiChatMessage]) -> String {
        guard let last = messages
            .filter({ $0.role != .failure })
            .max(by: { $0.createdAt < $1.createdAt })
        else { return "" }

        let firstLine = last.content
            .components(separatedBy: .newlines)
            .first { !$0.trimmingCharacters(in: .whitespaces).isEmpty }?
            .trimmingCharacters(in: .whitespaces) ?? ""

        if firstLine.isEmpty {
            if last.attachments.contains(where: { $0.kind == .image }) { return "[图片]" }
            if !last.attachments.isEmpty { return "[文件]" }
            return ""
        }
        return firstLine.count <= 40 ? firstLine : String(firstLine.prefix(40)) + "…"
    }

    /// 统一展示标题：手动 `titles` → `generatedTitles` → 首条用户消息前 24 字兜底。
    static func displayTitle(
        for id: UUID,
        in messages: [KimiChatMessage],
        titles: [UUID: String] = [:],
        generatedTitles: [UUID: String] = [:]
    ) -> String {
        titles[id] ?? generatedTitles[id]
            ?? fallbackTitle(of: messages.filter { $0.conversationID == id })
    }

    /// 兜底标题：第一条用户消息的第一行，截断到 24 个字。
    static func fallbackTitle(of messages: [KimiChatMessage]) -> String {
        let first = messages
            .filter { $0.role == .user }
            .min { $0.createdAt < $1.createdAt }?
            .content
            .components(separatedBy: .newlines)
            .first { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        guard let first, !first.isEmpty else { return "（只有回答）" }
        let trimmed = first.trimmingCharacters(in: .whitespaces)
        return trimmed.count <= 24 ? trimmed : String(trimmed.prefix(24)) + "…"
    }
}
