import Foundation

/// SSE 活动检测：任何一行（事件或 `: heartbeat` 注释）都算活动。
nonisolated struct RemoteStreamActivity: Equatable, Sendable {
    var lastActivity: Date
    var timeout: TimeInterval = 45

    mutating func note(_ now: Date = Date()) {
        lastActivity = now
    }

    func isStale(now: Date = Date()) -> Bool {
        now.timeIntervalSince(lastActivity) > timeout
    }
}

/// 线程安全的活动盒子，供事件流读取任务和看门狗共享。
final class RemoteStreamActivityBox: @unchecked Sendable {
    private let lock = NSLock()
    private var activity = RemoteStreamActivity(lastActivity: Date())

    func note() {
        lock.lock()
        activity.note()
        lock.unlock()
    }

    func isStale() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return activity.isStale()
    }
}
