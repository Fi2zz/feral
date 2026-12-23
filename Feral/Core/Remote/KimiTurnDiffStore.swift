import Foundation

/// 每轮文件改动卡片的状态（由 `RemoteMonitorStore.turnFilesViewState` 产出）。
nonisolated enum RemoteTurnFilesViewState: Equatable, Sendable {
    case hidden
    case needsLoad
    case loading
    case summary(KimiTurnDiffSummary)
    case empty
    case failed(String)
}

/// 按会话缓存 `turnNumber -> KimiTurnDiffSummary`，每会话最多 50 轮 FIFO。
/// 只缓存 `recorded == true` 的 settled 结果；`recorded == false` 不缓存，便于活轮刚结束时重拉正式 checkpoint。
nonisolated final class KimiTurnDiffStore: @unchecked Sendable {
    private struct SessionBucket {
        var entries: [Int: KimiTurnDiffSummary] = [:]
        var order: [Int] = []
    }

    static let defaultMaxTurnsPerSession = 50

    private let maxTurnsPerSession: Int
    private let lock = NSLock()
    private var buckets: [String: SessionBucket] = [:]

    init(maxTurnsPerSession: Int = KimiTurnDiffStore.defaultMaxTurnsPerSession) {
        self.maxTurnsPerSession = max(1, maxTurnsPerSession)
    }

    func cachedSummary(sessionID: String, turnNumber: Int) -> KimiTurnDiffSummary? {
        lock.lock()
        defer { lock.unlock() }
        return buckets[sessionID]?.entries[turnNumber]
    }

    /// 只有 `recorded == true` 的摘要会进入 settled 缓存；返回是否写入。
    @discardableResult
    func store(
        _ summary: KimiTurnDiffSummary, sessionID: String, turnNumber: Int
    ) -> Bool {
        guard summary.recorded else { return false }
        lock.lock()
        defer { lock.unlock() }
        var bucket = buckets[sessionID] ?? SessionBucket()
        if bucket.entries[turnNumber] != nil {
            bucket.order.removeAll { $0 == turnNumber }
        }
        bucket.entries[turnNumber] = summary
        bucket.order.append(turnNumber)
        while bucket.order.count > maxTurnsPerSession {
            let evicted = bucket.order.removeFirst()
            bucket.entries.removeValue(forKey: evicted)
        }
        buckets[sessionID] = bucket
        return true
    }

    func cachedTurnNumbers(sessionID: String) -> [Int] {
        lock.lock()
        defer { lock.unlock() }
        return buckets[sessionID]?.order ?? []
    }

    func removeSession(_ sessionID: String) {
        lock.lock()
        buckets.removeValue(forKey: sessionID)
        lock.unlock()
    }

    func clear() {
        lock.lock()
        buckets.removeAll()
        lock.unlock()
    }
}
