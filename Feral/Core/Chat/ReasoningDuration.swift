import Foundation

/// 「已思考（用时 N 秒）」里的 N：从开始收流到第一个正文增量，
/// 没有正文就遇到结束。不足一秒按一秒算，避免显示「用时 0 秒」。
enum ReasoningDuration {
    static func seconds(start: Date, firstText: Date?, end: Date) -> Int {
        let finish = firstText ?? end
        return max(1, Int(finish.timeIntervalSince(start)))
    }
}
