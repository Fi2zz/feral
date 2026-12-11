import Foundation

/// 流式文本的发布节流。
///
/// 增量先累积成完整文本，界面最多每 `interval` 秒看到一次最新全文。
/// 换来的是：模型每个 token 不再触发一次视图刷新，Markdown 也不会被按 token 重解析。
struct StreamTextBuffer: Equatable {
    let interval: TimeInterval

    /// 已经收到的完整正文与思考内容。
    private(set) var text = ""
    private(set) var reasoning = ""

    /// 上一次真正发布出去的正文与思考内容。
    private(set) var publishedText = ""
    private(set) var publishedReasoning = ""

    private var lastPublish: TimeInterval?
    private var hasPending = false

    init(interval: TimeInterval = 0.08) {
        self.interval = interval
    }

    mutating func append(text delta: String) {
        guard !delta.isEmpty else { return }
        text += delta
        hasPending = true
    }

    mutating func append(reasoning delta: String) {
        guard !delta.isEmpty else { return }
        reasoning += delta
        hasPending = true
    }

    /// 到点才发布；返回是否真的发布了。
    @discardableResult
    mutating func publishIfDue(at now: TimeInterval) -> Bool {
        guard hasPending else { return false }
        if let lastPublish, now - lastPublish < interval { return false }
        publish(at: now)
        return true
    }

    /// 收尾时强制发布，不看间隔。
    @discardableResult
    mutating func flush(at now: TimeInterval) -> Bool {
        guard hasPending else { return false }
        publish(at: now)
        return true
    }

    /// 距离下一次可以发布还有多久：没有待发布内容返回 nil，首次发布返回 0。
    func publishDelay(at now: TimeInterval) -> TimeInterval? {
        guard hasPending else { return nil }
        guard let lastPublish else { return 0 }
        return max(0, interval - (now - lastPublish))
    }

    mutating func reset() {
        text = ""
        reasoning = ""
        publishedText = ""
        publishedReasoning = ""
        lastPublish = nil
        hasPending = false
    }

    private mutating func publish(at now: TimeInterval) {
        publishedText = text
        publishedReasoning = reasoning
        lastPublish = now
        hasPending = false
    }
}
