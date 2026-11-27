import Foundation

/// 一条发给 Web 侧的命令。字段全是可选，合成 `Encodable` 会跳过 nil，
/// 所以 `status` 的 `failure` 要传空字符串而不是 nil，才能保证键被编码。
struct TranscriptCommand: Encodable, Equatable {
    let type: String
    let messages: [TranscriptSnapshot.MessagePayload]?
    let theme: String?
    let fontScale: Double?
    let text: String?
    let reasoning: String?
    let active: Bool?
    let searching: Bool?
    let failure: String?

    static func reset(_ snapshot: TranscriptSnapshot) -> Self {
        TranscriptCommand(
            type: "reset",
            messages: snapshot.messages,
            theme: snapshot.theme,
            fontScale: snapshot.fontScale,
            text: nil,
            reasoning: nil,
            active: nil,
            searching: nil,
            failure: nil
        )
    }

    static func append(_ messages: [TranscriptSnapshot.MessagePayload]) -> Self {
        TranscriptCommand(
            type: "append",
            messages: messages,
            theme: nil,
            fontScale: nil,
            text: nil,
            reasoning: nil,
            active: nil,
            searching: nil,
            failure: nil
        )
    }

    static func stream(text: String, reasoning: String, active: Bool) -> Self {
        TranscriptCommand(
            type: "stream",
            messages: nil,
            theme: nil,
            fontScale: nil,
            text: text,
            reasoning: reasoning,
            active: active,
            searching: nil,
            failure: nil
        )
    }

    static func status(searching: Bool, failure: String) -> Self {
        TranscriptCommand(
            type: "status",
            messages: nil,
            theme: nil,
            fontScale: nil,
            text: nil,
            reasoning: nil,
            active: nil,
            searching: searching,
            failure: failure
        )
    }

    /// 主题/字号更新。工厂名用 `themeUpdate` 而非 `theme`（与存储属性 `theme` 区分），
    /// 但线上字段仍是 Web 侧约定的 `"theme"`。
    static func themeUpdate(_ theme: String, fontScale: Double) -> Self {
        TranscriptCommand(
            type: "theme",
            messages: nil,
            theme: theme,
            fontScale: fontScale,
            text: nil,
            reasoning: nil,
            active: nil,
            searching: nil,
            failure: nil
        )
    }
}

extension TranscriptCommand {
    /// 键有序、斜杠不转义，便于 Web 侧稳定比较与直接内联进 JS。
    static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return encoder
    }()

    func jsonString() throws -> String {
        String(decoding: try Self.encoder.encode(self), as: UTF8.self)
    }
}

/// 串行命令泵：一次只让一条命令在途，其余按 FIFO 排队；
/// 未发送的 `stream` 会被后一条覆盖（流式增量只保留最新）。
///
/// sender 是同步调用、异步回调（completion 回传 error）的闭包，
/// 要求在主线程回调（WKWebView 的 `evaluateJavaScript` completion 默认在主线程）。
@MainActor
final class TranscriptCommandPump {
    typealias Sender = (TranscriptCommand, @escaping (Error?) -> Void) -> Void

    private let send: Sender
    private var queue: [TranscriptCommand] = []
    private var isSending = false

    var onSendFailure: (() -> Void)?

    init(send: @escaping Sender) {
        self.send = send
    }

    func enqueue(_ command: TranscriptCommand) {
        if command.type == "stream", queue.last?.type == "stream" {
            queue[queue.count - 1] = command
        } else {
            queue.append(command)
        }
        pump()
    }

    private func pump() {
        guard !isSending, !queue.isEmpty else { return }
        isSending = true
        let command = queue.removeFirst()
        send(command) { [weak self] error in
            self?.finish(error)
        }
    }

    private func finish(_ error: Error?) {
        isSending = false
        if error != nil {
            onSendFailure?()
        }
        pump()
    }
}
