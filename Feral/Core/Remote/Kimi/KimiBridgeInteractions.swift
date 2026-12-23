import Foundation
import KimiKit

/// 桥接提问编码：与包内 `KimiQuestionLogic` 字段契约完全一致（`other_text` 用于 `multi_with_other`，`skipped` 仅 kind）。
nonisolated enum KimiAnswers {
    static func json(_ answers: [String: RemoteFormValue]) -> [String: Any] {
        var result: [String: Any] = [:]
        for (key, value) in answers {
            result[key] = encodeStandalone(value)
        }
        return result
    }

    static func encodeStandalone(_ value: RemoteFormValue) -> [String: Any] {
        switch value {
        case let .selection(ids, other):
            let cleanIDs = ids.filter { !$0.isEmpty }
            let text = KimiScope.nonBlank(other)
            if cleanIDs.isEmpty {
                guard let text else { return ["kind": "skipped"] }
                return ["kind": "other", "text": text]
            }
            guard let text else {
                return cleanIDs.count == 1
                    ? ["kind": "single", "option_id": cleanIDs[0]]
                    : ["kind": "multi", "option_ids": cleanIDs]
            }
            return ["kind": "multi_with_other", "option_ids": cleanIDs, "other_text": text]
        case let .string(text):
            return text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? ["kind": "skipped"]
                : ["kind": "other", "text": text]
        case let .strings(ids):
            let clean = ids.filter { !$0.isEmpty }
            return clean.isEmpty
                ? ["kind": "skipped"]
                : ["kind": "multi", "option_ids": clean]
        case let .number(number):
            return ["kind": "other", "text": number.formatted()]
        case let .boolean(flag):
            return ["kind": "other", "text": flag ? "true" : "false"]
        }
    }

    static func input(
        for value: RemoteFormValue,
        question: KimiQuestion
    ) -> KimiQuestionAnswerInput {
        switch value {
        case let .string(raw):
            if question.options.contains(where: { $0.id == raw }) {
                return .option(raw)
            }
            return .text(raw)
        case let .strings(ids):
            let clean = ids.filter { !$0.isEmpty }
            if clean.count == 1, question.multiSelect != true { return .option(clean[0]) }
            return .options(clean)
        case let .selection(ids, other):
            let clean = ids.filter { !$0.isEmpty }
            if let text = KimiScope.nonBlank(other) {
                if clean.isEmpty { return .text(text) }
                return .optionsAndText(clean, text)
            }
            if clean.isEmpty { return .skipped }
            if clean.count == 1, question.multiSelect != true { return .option(clean[0]) }
            return .options(clean)
        case let .number(number):
            return .text(number.formatted())
        case let .boolean(flag):
            return .text(flag ? "true" : "false")
        }
    }
}

extension KimiBridgeClient {
    func pendingRequests(
        server: RemoteServer, sessionID: String, directory: String
    ) async throws -> RemotePendingRequests {
        let rootID = KimiScope.root(sessionID)
        let items = try await bridgeCall { try await rest.interactions(sessionID: rootID) }

        var permissions: [RemotePermissionRequest] = []
        var forms: [RemoteFormRequest] = []

        for item in items where item.isPending {
            let effectiveRoot = KimiScope.nonBlank(item.sessionId) ?? rootID
            let scopedKey = KimiSubagentKey.scopeKey(sessionID: effectiveRoot, agentID: item.agentId)

            switch item.kind {
            case "approval":
                let request = item.request
                let display = request?.toolInputDisplay
                let toolName = request?.toolName
                let isPlan = KimiPlanReview.isPlanReview(toolName: toolName, display: display)
                let isGoalStart = display?.kind == "goal_start"

                let route = KimiInteractionRoute(
                    rootSessionID: effectiveRoot,
                    interactionID: item.interactionId,
                    kind: item.kind,
                    questions: [],
                    isPlan: isPlan,
                    isGoalStart: isGoalStart
                )
                box.recordRoute(item.interactionId, route: route)

                var resources: [String] = []
                for raw in [toolName, request?.action, display?.command, display?.path] {
                    guard let value = KimiScope.nonBlank(raw), !resources.contains(value) else { continue }
                    resources.append(value)
                }

                let joinedAction = [toolName, request?.action].compactMap { KimiScope.nonBlank($0) }.joined(separator: " ")
                let actionText = joinedAction.isEmpty ? (toolName ?? "工具审批") : joinedAction
                let isWrite = toolName == "Write" || display?.operation?.lowercased() == "write" || display?.operation?.lowercased() == "create"
                let writeContent = isWrite ? (display?.content ?? display?.after) : nil
                let diff = display.flatMap { KimiToolDisplayHelper.editDiff(for: $0) }
                let command = KimiScope.nonBlank(display?.command)
                let planOptionsRaw = display?.options ?? []
                let planMarkdown = isPlan ? (display?.plan ?? display?.content) : nil

                var originalJSON: String? = nil
                if let display {
                    let encoder = JSONEncoder()
                    encoder.outputFormatting = [.sortedKeys]
                    if let data = try? encoder.encode(display) {
                        originalJSON = String(data: data, encoding: .utf8)
                    }
                }

                permissions.append(RemotePermissionRequest(
                    id: item.interactionId,
                    sessionID: scopedKey,
                    action: actionText,
                    resources: resources,
                    save: nil,
                    diff: diff,
                    sourceAgentID: item.agentId,
                    displayKind: display?.kind,
                    writeContent: writeContent,
                    commandCWD: display?.cwd,
                    planMarkdown: planMarkdown,
                    planOptions: planOptionsRaw.isEmpty
                        ? nil
                        : planOptionsRaw.map { RemotePlanOption(label: $0.label, detail: $0.description) },
                    approvalRisk: request?.approvalDetail?.risk,
                    approvalReason: request?.approvalDetail?.reason,
                    expiresAt: request?.expiresAt,
                    goalObjective: isGoalStart ? display?.objective : nil,
                    goalCriterion: isGoalStart ? display?.completionCriterion : nil,
                    isGoalStart: isGoalStart,
                    supportsSessionScope: !isPlan && !isGoalStart,
                    dangerWarnings: command.map { KimiShellDanger.warnings(in: $0) } ?? [],
                    originalToolInput: originalJSON
                ))

            case "question":
                let questions = item.request?.questions ?? []
                let route = KimiInteractionRoute(
                    rootSessionID: effectiveRoot,
                    interactionID: item.interactionId,
                    kind: item.kind,
                    questions: questions,
                    isPlan: false,
                    isGoalStart: false
                )
                box.recordRoute(item.interactionId, route: route)

                let title = questions.first.flatMap { KimiScope.nonBlank($0.question) } ?? "需要你的回答"
                let fields = questions.map { question in
                    RemoteFormField(
                        key: question.id,
                        type: question.multiSelect == true ? .multiselect : .string,
                        title: question.question,
                        description: question.body ?? question.header,
                        required: true,
                        options: question.options.map {
                            RemoteFormOption(value: $0.id, label: $0.label, description: $0.description)
                        },
                        custom: question.allowOther ?? true,
                        defaultValue: nil,
                        otherLabel: question.otherLabel,
                        otherDescription: question.otherDescription
                    )
                }
                forms.append(RemoteFormRequest(
                    id: item.interactionId,
                    sessionID: scopedKey,
                    title: title,
                    fields: fields,
                    metadata: ["kind": "question"]
                ))

            default:
                continue
            }
        }

        return RemotePendingRequests(permissions: permissions, forms: forms)
    }

    func replyPermission(
        server: RemoteServer, sessionID: String, requestID: String,
        decision: RemotePermissionDecision, message: String?
    ) async throws {
        try await replyPermissionFull(
            server: server, sessionID: sessionID, requestID: requestID,
            decision: decision, message: message, cancelled: false, rawPackageError: false
        )
    }

    func replyPermissionFull(
        server: RemoteServer, sessionID: String, requestID: String,
        decision: RemotePermissionDecision, message: String?, cancelled: Bool
    ) async throws {
        try await replyPermissionFull(
            server: server, sessionID: sessionID, requestID: requestID,
            decision: decision, message: message, cancelled: cancelled, rawPackageError: true
        )
    }

    private func replyPermissionFull(
        server: RemoteServer, sessionID: String, requestID: String,
        decision: RemotePermissionDecision, message: String?, cancelled: Bool,
        rawPackageError: Bool
    ) async throws {
        let route = box.read { $0.routes[requestID] }
        let rootID = route?.rootSessionID ?? KimiScope.root(sessionID)
        let interactionID = route?.interactionID ?? requestID
        // route 缺失时保守禁用 scope：Plan/goal_start 绝不带 scope，普通审批降级为一次批准。
        let supportsScope = route.map { !$0.isPlan && !$0.isGoalStart } ?? false

        let body: [String: Any]
        if cancelled {
            body = KimiApprovalAction.cancel.bodyObject()
        } else {
            let action: KimiApprovalAction
            switch decision {
            case .reject:
                action = .reject(feedback: message)
            case .always where supportsScope:
                action = .approveSession(feedback: message)
            case .always, .once:
                // Plan / goal_start reviewable='never'：绝不发 scope: "session"
                action = .approveOnce(feedback: message)
            }
            body = action.bodyObject()
        }

        if rawPackageError {
            try await rest.replyApproval(sessionID: rootID, interactionID: interactionID, body: body)
        } else {
            try await bridgeCall {
                try await rest.replyApproval(sessionID: rootID, interactionID: interactionID, body: body)
            }
        }
    }

    func replyApprovalBody(
        server: RemoteServer, sessionID: String, interactionID: String, body: [String: Any]
    ) async throws {
        let route = box.read { $0.routes[interactionID] }
        let rootID = route?.rootSessionID ?? KimiScope.root(sessionID)
        try await rest.replyApproval(sessionID: rootID, interactionID: interactionID, body: body)
    }

    func replyQuestionRaw(
        server: RemoteServer, sessionID: String, interactionID: String, body: [String: Any]
    ) async throws {
        let route = box.read { $0.routes[interactionID] }
        let rootID = route?.rootSessionID ?? KimiScope.root(sessionID)
        try await rest.replyQuestion(sessionID: rootID, interactionID: interactionID, body: body)
    }

    func replyForm(
        server: RemoteServer, sessionID: String, formID: String,
        answer: [String: RemoteFormValue]
    ) async throws {
        try await replyFormImpl(
            server: server, sessionID: sessionID, formID: formID, answer: answer, rawPackageError: false
        )
    }

    private func replyFormImpl(
        server: RemoteServer, sessionID: String, formID: String,
        answer: [String: RemoteFormValue], rawPackageError: Bool
    ) async throws {
        let route = box.read { $0.routes[formID] }
        let rootID = route?.rootSessionID ?? KimiScope.root(sessionID)
        let interactionID = route?.interactionID ?? formID

        let body: [String: Any]
        if let questions = route?.questions, !questions.isEmpty {
            var inputs: [String: KimiQuestionAnswerInput] = [:]
            for (key, value) in answer {
                if let question = questions.first(where: { $0.id == key }) {
                    inputs[key] = KimiAnswers.input(for: value, question: question)
                } else {
                    // 未缓存到具体 question 模型时走精确等价编码（兜底放进 answers）
                    inputs[key] = fallbackInput(from: value)
                }
            }
            var encoded = KimiQuestionLogic.replyBody(questions: questions, answers: inputs, method: "click")
            // 若传入了缓存 questions 之外的 key，也一并合入（不丢调用方显式答案）
            var answers = (encoded["answers"] as? [String: Any]) ?? [:]
            for (key, value) in answer where questions.first(where: { $0.id == key }) == nil {
                answers[key] = KimiAnswers.encodeStandalone(value)
            }
            encoded["answers"] = answers
            body = encoded
        } else {
            body = ["kind": "question", "answers": KimiAnswers.json(answer)]
        }

        if rawPackageError {
            try await rest.replyQuestion(sessionID: rootID, interactionID: interactionID, body: body)
        } else {
            try await bridgeCall {
                try await rest.replyQuestion(sessionID: rootID, interactionID: interactionID, body: body)
            }
        }
    }

    private func fallbackInput(from value: RemoteFormValue) -> KimiQuestionAnswerInput {
        switch value {
        case let .string(text): return .text(text)
        case let .strings(ids): return .options(ids)
        case let .selection(ids, other):
            let clean = ids.filter { !$0.isEmpty }
            if let text = KimiScope.nonBlank(other) {
                return clean.isEmpty ? .text(text) : .optionsAndText(clean, text)
            }
            if clean.isEmpty { return .skipped }
            return clean.count == 1 ? .option(clean[0]) : .options(clean)
        case let .number(number): return .text(number.formatted())
        case let .boolean(flag): return .text(flag ? "true" : "false")
        }
    }

    func cancelForm(server: RemoteServer, sessionID: String, formID: String) async throws {
        let route = box.read { $0.routes[formID] }
        let rootID = route?.rootSessionID ?? KimiScope.root(sessionID)
        let interactionID = route?.interactionID ?? formID
        try await bridgeCall {
            try await rest.replyQuestion(
                sessionID: rootID,
                interactionID: interactionID,
                body: KimiQuestionLogic.dismissBody()
            )
        }
    }
}
