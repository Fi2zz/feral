import Foundation
import SwiftusCore

/// 语义自动标题：首答成功落库后异步生成，存进独立的 `generatedTitles`，绝不覆盖手动标题。
enum ChatTitleGenerator {
    static let defaultsKey = "feral.chat.autoTitle"

    static let systemPrompt = "为这段对话起一个简短标题。要求：用对话本身的语言、中文 6–16 个字（英文 3–6 个词）、概括核心主题、不要书名号/引号/emoji、不要句末标点、只输出标题本身"

    static func isEnabled(in defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: defaultsKey) == nil ? true : defaults.bool(forKey: defaultsKey)
    }

    /// 首条 user 消息截 400 字；文本为空时补 `[图片/附件]` 占位。
    static func userExcerpt(from message: KimiChatMessage) -> String {
        let trimmed = message.content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "[图片/附件]" }
        return String(trimmed.prefix(400))
    }

    /// 首条 assistant 回复剥掉停止后缀后截 300 字。
    static func assistantExcerpt(from message: KimiChatMessage) -> String {
        String(stripStopSuffix(message.content).prefix(300))
    }

    static func userPrompt(userExcerpt: String, assistantExcerpt: String) -> String {
        var parts: [String] = []
        if !userExcerpt.isEmpty { parts.append("用户：\(userExcerpt)") }
        if !assistantExcerpt.isEmpty { parts.append("助手：\(assistantExcerpt)") }
        return parts.joined(separator: "\n\n")
    }

    /// 清洗模型输出：取首个非空行、去 `#` 前缀、去包裹引号/书名号/反引号/*、去句末标点、截最多 40 字；空则 nil。
    static func sanitize(_ raw: String) -> String? {
        guard let firstLine = raw.components(separatedBy: .newlines)
            .map({ $0.trimmingCharacters(in: .whitespacesAndNewlines) })
            .first(where: { !$0.isEmpty })
        else { return nil }

        let wrapperChars = CharacterSet(charactersIn: "\"'「」『』“”‘’《》*`")
        let sentenceEnders = CharacterSet(charactersIn: "。.．：:！!？?；;")
        var line = firstLine
        for _ in 0..<10 {
            let before = line
            while line.hasPrefix("#") { line.removeFirst() }
            line = line.trimmingCharacters(in: .whitespacesAndNewlines)
            line = line.trimmingCharacters(in: wrapperChars)
            line = line.trimmingCharacters(in: .whitespacesAndNewlines)
            line = line.trimmingCharacters(in: sentenceEnders)
            line = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if line == before { break }
        }
        line = String(line.prefix(40)).trimmingCharacters(in: .whitespacesAndNewlines)
        return line.isEmpty ? nil : line

    }

    /// 生成并写入自动标题（只写 `generatedTitles`）。失败/空结果/被取消均静默返回 nil。
    /// - `force == false`（自动生成）：已有手动或自动标题直接跳过，写回前再次复查两者仍为空，防止用户改名被覆盖或并发互踩。
    /// - `force == true`（手动「重新生成标题」）：忽略已有 `generatedTitles` 重生成，但仍只写 `generatedTitles`，手动 `titles` 始终不动。
    @MainActor
    @discardableResult
    static func generateAndStore(
        for conversationID: UUID,
        messages: [KimiChatMessage],
        force: Bool = false,
        defaults: UserDefaults = .standard,
        timeoutSeconds: TimeInterval = 20,
        runner: @escaping @MainActor (String, String, UUID) async throws -> String,
        shouldContinue: @MainActor () -> Bool = { true }
    ) async -> String? {
        if !force {
            guard ConversationMetadataStore.manualTitle(for: conversationID, in: defaults) == nil,
                  ConversationMetadataStore.generatedTitle(for: conversationID, in: defaults) == nil
            else { return nil }
        }

        let scoped = messages.filter { $0.conversationID == conversationID && $0.role != .failure }
        let firstUser = scoped
            .filter { $0.role == .user }
            .min { $0.createdAt < $1.createdAt }
        let firstAssistant = scoped
            .filter { $0.role == .assistant }
            .min { $0.createdAt < $1.createdAt }
        guard firstUser != nil || firstAssistant != nil else { return nil }

        let userText = firstUser.map(userExcerpt) ?? ""
        let assistantText = firstAssistant.map(assistantExcerpt) ?? ""
        let prompt = userPrompt(userExcerpt: userText, assistantExcerpt: assistantText)
        guard !prompt.isEmpty else { return nil }

        let raw: String
        do {
            raw = try await ChatLightRequest.runWithTimeout(seconds: timeoutSeconds) {
                try await runner(systemPrompt, prompt, conversationID)
            }
        } catch {
            return nil
        }

        guard !_Concurrency.Task.isCancelled, shouldContinue() else { return nil }
        guard let cleaned = sanitize(raw) else { return nil }

        // 写回前二次校验：取消态、外部条件（token/会话仍存在）、手动标题与自动标题现状。
        guard !_Concurrency.Task.isCancelled, shouldContinue() else { return nil }
        if !force {
            guard ConversationMetadataStore.manualTitle(for: conversationID, in: defaults) == nil,
                  ConversationMetadataStore.generatedTitle(for: conversationID, in: defaults) == nil
            else { return nil }
        }

        ConversationMetadataStore.setGeneratedTitle(cleaned, for: conversationID, in: defaults)
        return cleaned
    }

    private static func stripStopSuffix(_ content: String) -> String {
        var text = content
        var didStrip = true
        while didStrip {
            didStrip = false
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            for suffix in ["（已停止）", "(已停止)"] where trimmed.hasSuffix(suffix) {
                text = String(trimmed.dropLast(suffix.count))
                didStrip = true
                break
            }
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// 轻量非流式文本请求通道：复用 `RuntimeStore.askStream` + `lightRequestOptions`（非 nil，防止回落用户 max 档），
/// 并用外层 continuation 竞态盒实现「取消/超时立即返回，即使底层闭包卡在门闸上不响应取消也不悬挂」。
enum ChatLightRequest {
    /// 与 C1 摘要一致的轻量请求闭包：system + prompt + sessionID -> 聚合正文。
    static func defaultRunner(
        runtime: RuntimeStore
    ) -> @MainActor (String, String, UUID) async throws -> String {
        { system, prompt, sessionID in
            let stream = try await runtime.askStream(
                question: prompt,
                conversation: [],
                sessionID: sessionID,
                images: [],
                includesSearchResults: false,
                system: system,
                options: ChatLlmConfig.lightRequestOptions ?? [:]
            )
            return try await ContextCompactor.collectSummaryText(from: stream)
        }
    }

    /// 带超时的可取消执行：超时或外层取消时立即抛出（取消底层子任务但不等待其退出），迟到结果被竞态盒丢弃。
    nonisolated static func runWithTimeout(
        seconds: TimeInterval,
        operation: @escaping @MainActor () async throws -> String
    ) async throws -> String {
        let box = LightRequestRaceBox()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<String, Error>) in
                let child = _Concurrency.Task { @MainActor in
                    do {
                        let value = try await operation()
                        box.resume(with: .success(value))
                    } catch {
                        box.resume(with: .failure(error))
                    }
                }
                let timer = _Concurrency.Task {
                    try? await _Concurrency.Task.sleep(for: .milliseconds(max(1, Int(seconds * 1000))))
                    if !_Concurrency.Task.isCancelled {
                        box.resume(with: .failure(CancellationError()))
                    }
                }
                box.attach(continuation: continuation, child: child, timer: timer)
                if _Concurrency.Task.isCancelled {
                    box.cancel()
                }
            }
        } onCancel: {
            box.cancel()
        }
    }
}

/// 保证 continuation 恰好结算一次；超时/取消时立即结算外层并取消子任务与计时器，不等挂死的子任务。
private final class LightRequestRaceBox: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<String, Error>?
    private var child: _Concurrency.Task<Void, Never>?
    private var timer: _Concurrency.Task<Void, Never>?
    private var deliveredResult: Result<String, Error>?
    private var cancelledBeforeAttach = false

    func attach(
        continuation: CheckedContinuation<String, Error>,
        child: _Concurrency.Task<Void, Never>,
        timer: _Concurrency.Task<Void, Never>
    ) {
        lock.lock()
        if let result = deliveredResult {
            lock.unlock()
            timer.cancel()
            child.cancel()
            continuation.resume(with: result)
            return
        }
        if cancelledBeforeAttach {
            lock.unlock()
            timer.cancel()
            child.cancel()
            continuation.resume(throwing: CancellationError())
            return
        }
        self.continuation = continuation
        self.child = child
        self.timer = timer
        lock.unlock()
    }

    func resume(with result: Result<String, Error>) {
        lock.lock()
        guard deliveredResult == nil, !cancelledBeforeAttach else {
            lock.unlock()
            return
        }
        deliveredResult = result
        let cont = continuation
        continuation = nil
        let runningChild = child
        child = nil
        let runningTimer = timer
        timer = nil
        lock.unlock()
        runningTimer?.cancel()
        runningChild?.cancel()
        cont?.resume(with: result)
    }

    func cancel() {
        lock.lock()
        if deliveredResult != nil || cancelledBeforeAttach {
            lock.unlock()
            return
        }
        cancelledBeforeAttach = true
        let cont = continuation
        continuation = nil
        let runningChild = child
        child = nil
        let runningTimer = timer
        timer = nil
        lock.unlock()
        runningTimer?.cancel()
        runningChild?.cancel()
        cont?.resume(throwing: CancellationError())
    }
}
