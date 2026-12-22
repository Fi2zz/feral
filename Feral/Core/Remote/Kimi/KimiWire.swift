import Foundation

nonisolated enum KimiDate {
    private static let fractional: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()

    private static let plain: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter
    }()

    static func parse(_ raw: String?) -> Date {
        optional(raw) ?? .distantPast
    }

    static func optional(_ raw: String?) -> Date? {
        guard let raw, !raw.isEmpty else { return nil }
        return fractional.date(from: raw) ?? plain.date(from: raw)
    }
}

nonisolated struct KimiSessionDTO: Decodable {
    var id: String
    var workspaceID: String
    var workspaceRoot: String?
    var environmentCwd: String?
    var cwd: String?
    var title: String?
    var createdAt: String?
    var updatedAt: String?
    var activity: String?
    var pendingInteraction: String?
    var archived: Bool?
    var lastPrompt: String?

    private enum CodingKeys: String, CodingKey {
        case id
        case workspaceID = "workspace_id"
        case workspaceRoot = "workspace_root"
        case environmentCwd = "environment_cwd"
        case cwd
        case title
        case createdAt = "created_at"
        case updatedAt = "updated_at"
        case activity
        case pendingInteraction = "pending_interaction"
        case archived
        case lastPrompt = "last_prompt"
    }
}

nonisolated struct KimiSessionPage: Decodable {
    var items: [KimiSessionDTO]
    var nextPageToken: String?
    var hasMore: Bool?

    private enum CodingKeys: String, CodingKey {
        case items
        case nextPageToken = "next_page_token"
        case hasMore = "has_more"
    }
}

nonisolated struct KimiWorkspaceDTO: Decodable {
    var id: String
    var root: String
    var name: String?
    var kind: String?
}

nonisolated struct KimiWorkspacePage: Decodable {
    var items: [KimiWorkspaceDTO]
}

nonisolated struct KimiModelDTO: Decodable {
    var provider: String
    var model: String
    var displayName: String?
    var maxContextSize: Int?

    private enum CodingKeys: String, CodingKey {
        case provider
        case model
        case displayName = "display_name"
        case maxContextSize = "max_context_size"
    }
}

nonisolated struct KimiModelPage: Decodable {
    var items: [KimiModelDTO]
}

nonisolated struct KimiMCPServerDTO: Decodable {
    var name: String
    var config: Config?

    struct Config: Decodable {
        var enabled: Bool?
    }
}

indirect nonisolated enum KimiJSON: Decodable, Equatable, Sendable {
    case string(String)
    case number(Double)
    case bool(Bool)
    case object([String: KimiJSON])
    case array([KimiJSON])
    case null

    init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let value = try? container.decode(Bool.self) {
            self = .bool(value)
        } else if let value = try? container.decode(Double.self) {
            self = .number(value)
        } else if let value = try? container.decode(String.self) {
            self = .string(value)
        } else if let value = try? container.decode([KimiJSON].self) {
            self = .array(value)
        } else {
            self = .object(try container.decode([String: KimiJSON].self))
        }
    }

    var text: String? {
        switch self {
        case let .string(value): return value
        case let .number(value): return value.formatted()
        case let .bool(value): return value ? "true" : "false"
        case .null: return nil
        case .object, .array:
            guard JSONSerialization.isValidJSONObject(any),
                  let data = try? JSONSerialization.data(
                      withJSONObject: any, options: [.prettyPrinted, .sortedKeys]
                  )
            else { return nil }
            return String(data: data, encoding: .utf8)
        }
    }

    var any: Any {
        switch self {
        case let .string(value): value
        case let .number(value): value
        case let .bool(value): value
        case let .object(value): value.mapValues(\.any)
        case let .array(value): value.map(\.any)
        case .null: NSNull()
        }
    }
}

nonisolated struct KimiTurnDTO: Decodable {
    var turnID: String
    var ordinal: Int
    var status: String?
    var outcome: String?
    var startedAt: String?
    var endedAt: String?
    var durationMS: Int?
    var items: [KimiItemDTO]

    private enum CodingKeys: String, CodingKey {
        case turnID = "turn_id"
        case ordinal
        case status
        case outcome
        case startedAt = "started_at"
        case endedAt = "ended_at"
        case durationMS = "duration_ms"
        case items
    }
}

nonisolated struct KimiTurnsPage: Decodable {
    var turns: [KimiTurnDTO]
    var hasMore: Bool?

    private enum CodingKeys: String, CodingKey {
        case turns
        case hasMore = "has_more"
    }
}

nonisolated struct KimiItemDTO: Decodable {
    var type: String
    var itemID: String
    var stepIndex: Int?
    var text: String?
    var name: String?
    var status: String?
    var outcome: String?
    var input: KimiJSON?
    var output: KimiJSON?
    var error: KimiJSON?
    var display: KimiToolDisplayDTO?
    var attachments: [KimiAttachmentDTO]?
    var title: String?
    var body: String?
    var severity: String?
    var kind: String?
    var promptIDs: [String]?
    var createdAt: String?
    var endedAt: String?
    var agentRefs: [KimiAgentRefDTO]?

    private enum CodingKeys: String, CodingKey {
        case type
        case itemID = "item_id"
        case stepIndex = "step_index"
        case text
        case name
        case status
        case outcome
        case input
        case output
        case error
        case display
        case attachments
        case title
        case body
        case severity
        case kind
        case promptIDs = "prompt_ids"
        case createdAt = "created_at"
        case endedAt = "ended_at"
        case agentRefs = "agent_refs"
    }
}

nonisolated struct KimiToolDisplayDTO: Decodable {
    var kind: String?
    var command: String?
    var path: String?
    var before: String?
    var after: String?
    var operation: String?
    var content: String?
    var query: String?
    var url: String?
    var summary: String?
    var agentName: String?
    var prompt: String?

    private enum CodingKeys: String, CodingKey {
        case kind, command, path, before, after, operation, content, query, url, summary, prompt
        case agentName = "agent_name"
    }
}

nonisolated struct KimiAttachmentDTO: Decodable {
    var kind: String?
    var fileID: String?
    var url: String?
    var name: String?
    var mediaType: String?

    private enum CodingKeys: String, CodingKey {
        case kind
        case fileID = "file_id"
        case url
        case name
        case mediaType = "media_type"
    }
}

nonisolated struct KimiTurnsFrame: Decodable {
    var sessionID: String
    var agentID: String?
    var turns: [KimiTurnDTO]
    var hasMore: Bool?

    private enum CodingKeys: String, CodingKey {
        case sessionID = "session_id"
        case agentID = "agent_id"
        case turns
        case hasMore = "has_more"
    }
}

nonisolated struct KimiTaskDTO: Decodable {
    var taskID: String
    var kind: String?
    var status: String?
    var command: String?
    var description: String?

    private enum CodingKeys: String, CodingKey {
        case taskID = "task_id"
        case kind
        case status
        case command
        case description
    }
}

extension KimiTaskDTO {
    func shell() -> RemoteShell? {
        guard kind == "shell" else { return nil }
        return RemoteShell(id: taskID, command: command ?? description ?? "shell", status: status ?? "")
    }
}
