import Foundation

/// 主代理抛给用户的一个澄清问题。
struct AgentQuestion: Identifiable, Equatable, Sendable {
    let id: UUID
    let question: String
    let options: [String]

    init(id: UUID = UUID(), question: String, options: [String] = []) {
        self.id = id
        self.question = question
        self.options = options
    }
}

enum AgentQuestionError: LocalizedError, Equatable {
    case busy
    case cancelled

    var errorDescription: String? {
        switch self {
        case .busy: "已经有一个问题在等用户回答。"
        case .cancelled: "用户取消了提问。"
        }
    }
}

/// 把 AgentLoop 的 ask_user 工具桥到聊天界面：挂起等待用户回答。
@MainActor
final class AgentQuestionBroker {
    /// 当前等待回答的问题；UI 用它决定是否显示提问卡。
    private(set) var pendingQuestion: AgentQuestion?
    /// 问题出现 / 消失时通知 ChatStore。
    var onChange: ((AgentQuestion?) -> Void)?

    private var continuation: CheckedContinuation<String, Error>?
    private var timeoutTask: Task<Void, Never>?

    func ask(question: String, options: [String]) async throws -> String {
        guard pendingQuestion == nil else {
            throw AgentQuestionError.busy
        }

        let item = AgentQuestion(question: question, options: options)
        pendingQuestion = item

        let timeout = Task { [weak self] in
            try? await Task.sleep(for: .seconds(600))
            guard !Task.isCancelled else { return }
            self?.cancel()
        }
        timeoutTask = timeout

        defer {
            timeout.cancel()
            timeoutTask = nil
            pendingQuestion = nil
            onChange?(nil)
        }

        return try await withCheckedThrowingContinuation { continuation in
            self.continuation = continuation
            onChange?(item)
        }
    }

    func answer(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let continuation else { return }
        self.continuation = nil
        continuation.resume(returning: trimmed)
    }

    func cancel() {
        guard let continuation else { return }
        self.continuation = nil
        continuation.resume(throwing: AgentQuestionError.cancelled)
    }
}
