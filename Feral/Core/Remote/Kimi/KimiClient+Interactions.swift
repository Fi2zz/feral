import Foundation

extension KimiClient {
    func pendingRequests(
        server: RemoteServer, sessionID: String, directory: String
    ) async throws -> RemotePendingRequests {
        let page: KimiInteractionPage = try await envelope(
            "/api/v1/sessions/\(sessionID)/interactions"
        )
        var permissions: [RemotePermissionRequest] = []
        var forms: [RemoteFormRequest] = []
        for item in page.items {
            switch item.kind {
            case "approval":
                guard let request = item.request else { continue }
                var resources = [request.toolName, request.action].compactMap { $0 }
                if let command = request.toolInputDisplay?.command {
                    resources.append(command)
                }
                if let path = request.toolInputDisplay?.path {
                    resources.append(path)
                }
                permissions.append(RemotePermissionRequest(
                    id: item.interactionID,
                    sessionID: item.sessionID,
                    action: [request.toolName, request.action]
                        .compactMap { $0 }
                        .joined(separator: " "),
                    resources: resources,
                    save: nil,
                    diff: KimiMapping.displayDiff(request.toolInputDisplay)
                ))
            case "question":
                guard let request = item.request else { continue }
                let questions = request.questions ?? []
                forms.append(RemoteFormRequest(
                    id: item.interactionID,
                    sessionID: item.sessionID,
                    title: questions.first?.header ?? questions.first?.question ?? "助手在问你",
                    fields: questions.map { question in
                        RemoteFormField(
                            key: question.id,
                            type: question.multiSelect == true ? .multiselect : .string,
                            title: question.header ?? question.question,
                            description: question.body,
                            required: nil,
                            options: (question.options ?? []).map {
                                RemoteFormOption(
                                    value: $0.id, label: $0.label, description: $0.description
                                )
                            },
                            custom: question.allowOther,
                            defaultValue: nil
                        )
                    },
                    metadata: ["kind": "question"]
                ))
            default:
                break
            }
        }
        return RemotePendingRequests(permissions: permissions, forms: forms)
    }

    func replyPermission(
        server: RemoteServer, sessionID: String, requestID: String,
        decision: RemotePermissionDecision, message: String?
    ) async throws {
        var body: [String: Any] = [
            "kind": "approval",
            "decision": decision == .reject ? "rejected" : "approved",
        ]
        if decision == .always { body["scope"] = "session" }
        if let message {
            let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { body["feedback"] = trimmed }
        }
        try await post(
            "/api/v1/sessions/\(sessionID)/interactions/\(requestID)", body: body
        )
    }

    func replyForm(
        server: RemoteServer, sessionID: String, formID: String,
        answer: [String: RemoteFormValue]
    ) async throws {
        try await post(
            "/api/v1/sessions/\(sessionID)/interactions/\(formID)",
            body: ["kind": "question", "answers": KimiAnswers.json(answer)]
        )
    }

    func cancelForm(server: RemoteServer, sessionID: String, formID: String) async throws {
        try await post(
            "/api/v1/sessions/\(sessionID)/interactions/\(formID)",
            body: ["kind": "question", "dismissed": true]
        )
    }

    private func post(_ path: String, body: [String: Any]) async throws {
        let data = try JSONSerialization.data(withJSONObject: body)
        try await send(path, method: "POST", body: data)
    }
}

nonisolated enum KimiAnswers {
    static func json(_ answers: [String: RemoteFormValue]) -> [String: Any] {
        answers.compactMapValues { value in
            switch value {
            case let .selection(ids, other):
                let text = other?.trimmingCharacters(in: .whitespacesAndNewlines)
                if ids.isEmpty {
                    guard let text, !text.isEmpty else { return ["kind": "skipped"] }
                    return ["kind": "other", "text": text]
                }
                if (text ?? "").isEmpty {
                    return ids.count == 1
                        ? ["kind": "single", "option_id": ids[0]]
                        : ["kind": "multi", "option_ids": ids]
                }
                return [
                    "kind": "multi_with_other",
                    "option_ids": ids,
                    "other_text": text ?? "",
                ]
            case let .string(text):
                return ["kind": "other", "text": text]
            case let .strings(ids):
                return ["kind": "multi", "option_ids": ids]
            case let .number(number):
                return ["kind": "other", "text": number.formatted()]
            case let .boolean(flag):
                return ["kind": "other", "text": flag ? "true" : "false"]
            }
        }
    }
}

private nonisolated struct KimiInteractionPage: Decodable {
    var items: [KimiInteractionDTO]
}

private nonisolated struct KimiInteractionDTO: Decodable {
    var interactionID: String
    var sessionID: String
    var kind: String
    var request: KimiInteractionRequest?

    private enum CodingKeys: String, CodingKey {
        case interactionID = "interaction_id"
        case sessionID = "session_id"
        case kind
        case request
    }
}

private nonisolated struct KimiInteractionRequest: Decodable {
    var toolName: String?
    var action: String?
    var toolInputDisplay: KimiToolDisplayDTO?
    var questions: [KimiQuestionDTO]?

    private enum CodingKeys: String, CodingKey {
        case toolName = "tool_name"
        case action
        case toolInputDisplay = "tool_input_display"
        case questions
    }
}

private nonisolated struct KimiQuestionDTO: Decodable {
    var id: String
    var question: String
    var header: String?
    var body: String?
    var options: [KimiOptionDTO]?
    var multiSelect: Bool?
    var allowOther: Bool?

    private enum CodingKeys: String, CodingKey {
        case id, question, header, body, options
        case multiSelect = "multi_select"
        case allowOther = "allow_other"
    }
}

private nonisolated struct KimiOptionDTO: Decodable {
    var id: String
    var label: String
    var description: String?
}
