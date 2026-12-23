import Foundation

/// 订阅额度的通用展示窗口。OpenCode 和 Kimi 的响应都先映射成这个结构，UI 不认 provider。
struct SubscriptionUsageWindow: Identifiable, Equatable, Sendable {
    let id: String
    let title: String
    let usedFraction: Double
    let resetsAt: Date?
    let status: String?
    let displayPercent: Int?

    init(
        id: String,
        title: String,
        usedFraction: Double,
        resetsAt: Date? = nil,
        status: String? = nil,
        displayPercent: Int? = nil
    ) {
        self.id = id
        self.title = title
        self.usedFraction = min(max(usedFraction, 0), 1)
        self.resetsAt = resetsAt
        self.status = status
        self.displayPercent = displayPercent
    }

    var percent: Int { displayPercent ?? Int((usedFraction * 100).rounded()) }
}

struct SubscriptionUsageExtraLine: Identifiable, Equatable, Sendable {
    let id: String
    let title: String
    let value: String
    let detail: String?
}

struct SubscriptionUsageSnapshot: Equatable, Sendable {
    let windows: [SubscriptionUsageWindow]
    let extraLines: [SubscriptionUsageExtraLine]
    let sourceDescription: String?

    init(
        windows: [SubscriptionUsageWindow],
        extraLines: [SubscriptionUsageExtraLine] = [],
        sourceDescription: String? = nil
    ) {
        self.windows = windows
        self.extraLines = extraLines
        self.sourceDescription = sourceDescription
    }
}

enum SubscriptionUsageAvailability: Equatable, Sendable {
    case available(SubscriptionUsageSnapshot)
    case unavailable
}

/// 各 provider 只需要把响应映射成 snapshot；加载状态、刷新和展示由通用 Section 负责。
protocol SubscriptionUsageSource: Sendable {
    var unavailableMessage: String { get }
    func loadSubscriptionUsage() async throws -> SubscriptionUsageAvailability
}
