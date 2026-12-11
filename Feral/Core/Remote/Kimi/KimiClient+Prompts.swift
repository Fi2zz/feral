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
        var content: [[String: Any]] = [["type": "text", "text": text]]
        for image in images {
            guard let data = image.data else { continue }
            content.append([
                "type": "image",
                "source": [
                    "kind": "base64",
                    "media_type": image.mime,
                    "data": data.base64EncodedString(),
                ],
            ])
        }
        let body = try JSONSerialization.data(withJSONObject: [
            "prompt_id": messageID,
            "content": content,
        ])
        let path = delivery == .steer
            ? "/api/v1/sessions/\(sessionID)/steer"
            : "/api/v1/sessions/\(sessionID)/prompts"
        let receipt: KimiPromptReceiptDTO = try await envelope(
            path, method: "POST", body: body
        )
        return receipt.receipt(fallbackID: messageID)
    }

    func inbox(server: RemoteServer, sessionID: String) async throws -> [RemoteInboxItem] {
        let page: KimiInboxPage = try await envelope(
            "/api/v1/sessions/\(sessionID)/prompts"
        )
        return (page.queued ?? []).map { prompt in
            RemoteInboxItem(
                id: prompt.promptID,
                sessionID: sessionID,
                text: prompt.text,
                delivery: .queue,
                isCompaction: false
            )
        }
    }

    func cancelInbox(server: RemoteServer, sessionID: String, inputID: String) async throws {
        try await send("/api/v1/sessions/\(sessionID)/prompts/\(inputID):abort")
    }

    func interrupt(server: RemoteServer, sessionID: String) async throws {
        try await send("/api/v1/sessions/\(sessionID):cancel")
    }
}

private nonisolated struct KimiPromptReceiptDTO: Decodable {
    var promptID: String
    var userMessageID: String?
    var status: String?

    private enum CodingKeys: String, CodingKey {
        case promptID = "prompt_id"
        case userMessageID = "user_message_id"
        case status
    }

    func receipt(fallbackID: String) -> RemotePromptReceipt {
        RemotePromptReceipt(
            promptID: promptID.isEmpty ? fallbackID : promptID,
            userMessageID: userMessageID,
            status: RemotePromptStatus(rawValue: status ?? "") ?? .running
        )
    }
}

private nonisolated struct KimiInboxPage: Decodable {
    var queued: [KimiPromptDTO]?
}

private nonisolated struct KimiPromptDTO: Decodable {
    var promptID: String
    var status: String?
    var content: [KimiPromptContentDTO]?

    private enum CodingKeys: String, CodingKey {
        case promptID = "prompt_id"
        case status
        case content
    }

    var text: String {
        (content ?? [])
            .filter { $0.type == "text" }
            .compactMap(\.text)
            .joined(separator: "\n")
    }
}

private nonisolated struct KimiPromptContentDTO: Decodable {
    var type: String?
    var text: String?
}
