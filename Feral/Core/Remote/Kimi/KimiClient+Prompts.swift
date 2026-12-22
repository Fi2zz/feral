import Foundation

extension KimiClient {
    func prompt(
        server: RemoteServer,
        sessionID: String,
        text: String,
        images: [RemoteImage],
        files: [RemoteFileReference],
        delivery: RemoteDelivery?,
        messageID: String
    ) async throws -> RemotePromptReceipt {
        try await prompt(RemotePromptRequest(
            server: server, sessionID: sessionID, text: text, images: images,
            files: files, delivery: delivery, messageID: messageID,
            submissionMode: nil, contentData: nil, allowRouteFallback: true
        ))
    }

    func prompt(_ request: RemotePromptRequest) async throws -> RemotePromptReceipt {
        let mode = request.submissionMode ?? .put
        do {
            return try await performPrompt(request, mode: mode)
        } catch let error as RemoteError
            where mode == .put && request.allowRouteFallback && error.endpointUnavailable {
            return try await performPrompt(request, mode: .post)
        }
    }

    private func performPrompt(
        _ request: RemotePromptRequest, mode: RemoteSubmissionMode
    ) async throws -> RemotePromptReceipt {
        let content = try content(from: request)
        var body: [String: Any] = ["content": content]
        let path: String
        if mode == .post {
            path = request.delivery == .steer
                ? "/api/v1/sessions/\(request.sessionID)/steer"
                : "/api/v1/sessions/\(request.sessionID)/prompts"
            body["prompt_id"] = request.messageID
        } else {
            path = "/api/v1/sessions/\(request.sessionID)/prompts/\(request.messageID)"
            if let delivery = request.delivery {
                body["delivery"] = delivery.rawValue
            }
        }
        let bodyData = try JSONSerialization.data(withJSONObject: body)
        let receipt: KimiPromptReceiptDTO = try await envelope(
            path, method: mode == .post ? "POST" : "PUT", body: bodyData
        )
        return receipt.receipt(fallbackID: request.messageID)
    }

    private func content(from request: RemotePromptRequest) throws -> [[String: Any]] {
        let data = try request.contentData ?? KimiPromptContentBuilder.data(
            text: request.text, images: request.images, files: request.files
        )
        guard let content = try JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            throw RemoteError("无法构造消息内容快照。")
        }
        return content
    }

    func inbox(server: RemoteServer, sessionID: String) async throws -> [RemoteInboxItem] {
        let page: KimiInboxPage = try await envelope("/api/v1/sessions/\(sessionID)/prompts")
        let queued = (page.queued ?? []).map {
            inboxItem($0, sessionID: sessionID, delivery: .queue)
        }
        guard let active = page.active else { return queued }
        return [inboxItem(active, sessionID: sessionID, delivery: .steer)] + queued
    }

    private func inboxItem(
        _ prompt: KimiPromptDTO, sessionID: String, delivery: RemoteDelivery
    ) -> RemoteInboxItem {
        RemoteInboxItem(
            id: prompt.promptID, sessionID: sessionID,
            text: prompt.text, delivery: delivery, isCompaction: false
        )
    }

    func cancelInbox(server: RemoteServer, sessionID: String, inputID: String) async throws {
        try await send("/api/v1/sessions/\(sessionID)/prompts/\(inputID):abort")
    }

    func interrupt(server: RemoteServer, sessionID: String) async throws {
        guard let scoped = KimiSubagentKey.parse(sessionID) else {
            try await send("/api/v1/sessions/\(sessionID):cancel")
            return
        }
        let body = try JSONSerialization.data(withJSONObject: ["agent_id": scoped.agentID])
        try await send("/api/v1/sessions/\(scoped.sessionID):cancel", body: body)
    }
}

private nonisolated struct KimiPromptReceiptDTO: Decodable {
    var promptID: String
    var userMessageID: String?
    var status: String?
    var acceptedAs: String?

    private enum CodingKeys: String, CodingKey {
        case promptID = "prompt_id"
        case userMessageID = "user_message_id"
        case status
        case acceptedAs = "accepted_as"
    }

    func receipt(fallbackID: String) -> RemotePromptReceipt {
        let fallback: RemotePromptStatus = acceptedAs == "queue" ? .queued : .running
        return RemotePromptReceipt(
            promptID: promptID.isEmpty ? fallbackID : promptID,
            userMessageID: userMessageID,
            status: status.flatMap(RemotePromptStatus.init(rawValue:)) ?? fallback
        )
    }
}

private nonisolated struct KimiInboxPage: Decodable {
    var active: KimiPromptDTO?
    var queued: [KimiPromptDTO]?
}

private nonisolated struct KimiPromptDTO: Decodable {
    var promptID: String
    var content: [KimiPromptContentDTO]?

    private enum CodingKeys: String, CodingKey {
        case promptID = "prompt_id"
        case content
    }

    var text: String {
        (content ?? []).filter { $0.type == "text" }
            .compactMap(\.text).joined(separator: "\n")
    }
}

private nonisolated struct KimiPromptContentDTO: Decodable {
    var type: String?
    var text: String?
}
