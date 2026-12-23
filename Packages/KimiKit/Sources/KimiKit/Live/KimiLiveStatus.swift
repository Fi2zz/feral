import Foundation

/// 实时连接诊断状态快照（迁移自 Feral `KimiLiveStatus`，保持原字段与标签兼容并补充连接态字段）。
public struct KimiLiveStatus: Equatable, Sendable {
    public var openRequested: Bool
    public var lastFrameAt: Date?
    public var subscriptionPending: Bool
    public var subscriptionAcknowledged: Bool
    public var lastError: String?
    public var opened: Bool
    public var focusedSessionID: String?
    public var subscribedAgentCount: Int

    public init(
        openRequested: Bool = false,
        lastFrameAt: Date? = nil,
        subscriptionPending: Bool = false,
        subscriptionAcknowledged: Bool = false,
        lastError: String? = nil,
        opened: Bool = false,
        focusedSessionID: String? = nil,
        subscribedAgentCount: Int = 0
    ) {
        self.openRequested = openRequested
        self.lastFrameAt = lastFrameAt
        self.subscriptionPending = subscriptionPending
        self.subscriptionAcknowledged = subscriptionAcknowledged
        self.lastError = lastError
        self.opened = opened
        self.focusedSessionID = focusedSessionID
        self.subscribedAgentCount = subscribedAgentCount
    }

    /// `opened` 的别名（诊断/桥接层可读 `status.connected`）。
    public var connected: Bool { opened }

    /// `focusedSessionID` 的别名。
    public var focused: String? { focusedSessionID }
}
