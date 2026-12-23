import Foundation

public enum KimiQuestionAnswerInput: Sendable, Equatable {
    case option(String)
    case options([String])
    case text(String)
    case optionAndText(String, String)
    case optionsAndText([String], String)
    case skipped
}

/// 提问（AskUserQuestion）校验与回答编码。
///
/// 字段名已与官方 `packages/kap-server/src/protocol/question.ts` 及 Feral `KimiAnswers.json` 核对：
/// - `single` → `option_id`
/// - `multi` → `option_ids`（非空，最少 1 个元素）
/// - `other` → `text`
/// - `multi_with_other` → `option_ids` + **`other_text`**（注意不是 `text`！）
/// - `skipped` → 仅 `kind`
public enum KimiQuestionLogic {
    public static func validate(
        questions: [KimiQuestion],
        answers: [String: KimiQuestionAnswerInput],
        allowPartialAsSkipped: Bool = true
    ) -> Bool {
        if allowPartialAsSkipped { return true }
        for q in questions {
            guard let answer = answers[q.id], isCompleteAnswer(answer) else { return false }
        }
        return true
    }

    public static func answersPayload(
        questions: [KimiQuestion],
        answers: [String: KimiQuestionAnswerInput]
    ) -> [String: Any] {
        var payload: [String: Any] = [:]
        payload.reserveCapacity(questions.count)
        for q in questions {
            payload[q.id] = encodeAnswer(answers[q.id] ?? .skipped)
        }
        return payload
    }

    /// `POST /sessions/{sid}/interactions/{iid}` 回答 body。
    /// `questionInteractionRespondSchema` 要求 `answers` 与 `dismissed` 二选一（本函数只发 `answers`）。
    public static func replyBody(
        questions: [KimiQuestion],
        answers: [String: KimiQuestionAnswerInput],
        method: String? = nil
    ) -> [String: Any] {
        var body: [String: Any] = [
            "kind": "question",
            "answers": answersPayload(questions: questions, answers: answers),
        ]
        if let method, ["enter", "space", "number_key", "click"].contains(method) {
            body["method"] = method
        }
        return body
    }

    /// 取消/搁置提问 body（只发 `dismissed: true`，不带 `answers`）。
    public static func dismissBody() -> [String: Any] {
        ["kind": "question", "dismissed": true]
    }

    /// 自定义「其他」选项的展示文案：`other_label` 仅用于 UI 显示，不进 answers。
    public static func displayOtherLabel(_ q: KimiQuestion) -> String {
        q.otherLabel ?? "其他"
    }

    // MARK: - Private

    private static func encodeAnswer(_ input: KimiQuestionAnswerInput) -> [String: Any] {
        switch input {
        case .skipped:
            return ["kind": "skipped"]
        case .option(let id):
            guard !id.isEmpty else { return ["kind": "skipped"] }
            return ["kind": "single", "option_id": id]
        case .options(let ids):
            let cleanIds = ids.filter { !$0.isEmpty }
            guard !cleanIds.isEmpty else { return ["kind": "skipped"] }
            return ["kind": "multi", "option_ids": cleanIds]
        case .text(let text):
            guard let trimmed = trimmedNonEmpty(text) else { return ["kind": "skipped"] }
            return ["kind": "other", "text": trimmed]
        case .optionAndText(let id, let text):
            if let trimmed = trimmedNonEmpty(text) {
                if !id.isEmpty {
                    return [
                        "kind": "multi_with_other",
                        "option_ids": [id],
                        "other_text": trimmed,
                    ]
                }
                return ["kind": "other", "text": trimmed]
            }
            return id.isEmpty
                ? ["kind": "skipped"]
                : ["kind": "single", "option_id": id]
        case .optionsAndText(let ids, let text):
            let cleanIds = ids.filter { !$0.isEmpty }
            if let trimmed = trimmedNonEmpty(text) {
                guard !cleanIds.isEmpty else { return ["kind": "other", "text": trimmed] }
                return [
                    "kind": "multi_with_other",
                    "option_ids": cleanIds,
                    "other_text": trimmed,
                ]
            }
            if cleanIds.isEmpty { return ["kind": "skipped"] }
            return cleanIds.count == 1
                ? ["kind": "single", "option_id": cleanIds[0]]
                : ["kind": "multi", "option_ids": cleanIds]
        }
    }

    private static func isCompleteAnswer(_ input: KimiQuestionAnswerInput) -> Bool {
        switch input {
        case .skipped:
            return false
        case .option(let id):
            return !id.isEmpty
        case .options(let ids):
            return ids.contains { !$0.isEmpty }
        case .text(let text):
            return trimmedNonEmpty(text) != nil
        case .optionAndText(let id, let text):
            return !id.isEmpty || trimmedNonEmpty(text) != nil
        case .optionsAndText(let ids, let text):
            return ids.contains { !$0.isEmpty } || trimmedNonEmpty(text) != nil
        }
    }

    private static func trimmedNonEmpty(_ value: String) -> String? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
