import Foundation

/// 用量区的加载状态。抽出来是为了让失败保留旧数据、未登录清空等行为可单测，
/// OpenCode 和 Kimi 共用同一套状态机。
struct UsageLoadState<Value: Equatable>: Equatable {
    enum Phase: Equatable {
        case loading
        case loaded(Value)
        case unavailable
        case failed(String)
    }

    private(set) var phase: Phase = .loading
    private(set) var isRefreshing = false
    private(set) var refreshError: String?
    private var refreshID: UUID?

    mutating func reset() {
        phase = .loading
        refreshError = nil
        isRefreshing = false
        refreshID = nil
    }

    mutating func beginRefresh(replacing: Bool = false) -> UUID? {
        guard replacing || !isRefreshing else { return nil }
        let id = UUID()
        refreshID = id
        isRefreshing = true
        return id
    }

    func isCurrent(_ id: UUID) -> Bool {
        refreshID == id
    }

    mutating func endRefresh(_ id: UUID) {
        guard refreshID == id else { return }
        refreshID = nil
        isRefreshing = false
    }

    mutating func succeed(_ value: Value) {
        phase = .loaded(value)
        refreshError = nil
    }

    mutating func fail(_ message: String) {
        switch phase {
        case .loaded:
            refreshError = message
        default:
            phase = .failed(message)
        }
    }

    mutating func markUnavailable() {
        phase = .unavailable
        refreshError = nil
    }
}
