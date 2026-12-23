import Foundation

public struct KimiOrigin: Codable, Equatable, Sendable {
    public var kind: String
    public var name: String?
    public var path: String?
    public var args: String?
    public var pluginId: String?
    public var command: String?
    public var jobId: String?
    public var schedule: String?
    public var recurring: Bool?
    public var coalescedCount: Int?
    public var stale: Bool?
    public var hookEvent: String?

    public init(
        kind: String = "",
        name: String? = nil,
        path: String? = nil,
        args: String? = nil,
        pluginId: String? = nil,
        command: String? = nil,
        jobId: String? = nil,
        schedule: String? = nil,
        recurring: Bool? = nil,
        coalescedCount: Int? = nil,
        stale: Bool? = nil,
        hookEvent: String? = nil
    ) {
        self.kind = kind
        self.name = name
        self.path = path
        self.args = args
        self.pluginId = pluginId
        self.command = command
        self.jobId = jobId
        self.schedule = schedule
        self.recurring = recurring
        self.coalescedCount = coalescedCount
        self.stale = stale
        self.hookEvent = hookEvent
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            kind: c.decodeStrictString(forKey: .kind) ?? "",
            name: c.decodeStrictString(forKey: .name),
            path: c.decodeStrictString(forKey: .path),
            args: c.decodeStrictString(forKey: .args),
            pluginId: c.decodeStrictString(forKey: .pluginId),
            command: c.decodeStrictString(forKey: .command),
            jobId: c.decodeStrictString(forKey: .jobId),
            schedule: c.decodeStrictString(forKey: .schedule),
            recurring: c.decodeLenientBool(forKey: .recurring),
            coalescedCount: c.decodeLenientInt(forKey: .coalescedCount),
            stale: c.decodeLenientBool(forKey: .stale),
            hookEvent: c.decodeStrictString(forKey: .hookEvent)
        )
    }

    private enum CodingKeys: String, CodingKey {
        case kind, name, path, args
        case pluginId = "plugin_id"
        case command
        case jobId = "job_id"
        case schedule, recurring
        case coalescedCount = "coalesced_count"
        case stale
        case hookEvent = "hook_event"
    }
}

public struct KimiAttachment: Codable, Equatable, Sendable {
    public var kind: String
    public var fileId: String?
    public var url: String?
    public var name: String?
    public var mediaType: String?
    public var size: Int64?
    public var ordinal: Int?

    public init(
        kind: String = "",
        fileId: String? = nil,
        url: String? = nil,
        name: String? = nil,
        mediaType: String? = nil,
        size: Int64? = nil,
        ordinal: Int? = nil
    ) {
        self.kind = kind
        self.fileId = fileId
        self.url = url
        self.name = name
        self.mediaType = mediaType
        self.size = size
        self.ordinal = ordinal
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            kind: c.decodeStrictString(forKey: .kind) ?? "",
            fileId: c.decodeStrictString(forKey: .fileId),
            url: c.decodeStrictString(forKey: .url),
            name: c.decodeStrictString(forKey: .name),
            mediaType: c.decodeStrictString(forKey: .mediaType),
            size: c.decodeLenientInt64(forKey: .size),
            ordinal: c.decodeLenientInt(forKey: .ordinal)
        )
    }

    private enum CodingKeys: String, CodingKey {
        case kind
        case fileId = "file_id"
        case url, name
        case mediaType = "media_type"
        case size, ordinal
    }
}

public struct KimiMedia: Codable, Equatable, Sendable {
    public var kind: String
    public var fileId: String?
    public var url: String?
    public var mediaType: String?

    public init(kind: String = "", fileId: String? = nil, url: String? = nil, mediaType: String? = nil) {
        self.kind = kind
        self.fileId = fileId
        self.url = url
        self.mediaType = mediaType
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            kind: c.decodeStrictString(forKey: .kind) ?? "",
            fileId: c.decodeStrictString(forKey: .fileId),
            url: c.decodeStrictString(forKey: .url),
            mediaType: c.decodeStrictString(forKey: .mediaType)
        )
    }

    private enum CodingKeys: String, CodingKey {
        case kind
        case fileId = "file_id"
        case url
        case mediaType = "media_type"
    }
}

public struct KimiSkillRef: Codable, Equatable, Sendable {
    public var name: String
    public var path: String?
    public var args: String?

    public init(name: String = "", path: String? = nil, args: String? = nil) {
        self.name = name
        self.path = path
        self.args = args
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            name: c.decodeStrictString(forKey: .name) ?? "",
            path: c.decodeStrictString(forKey: .path),
            args: c.decodeStrictString(forKey: .args)
        )
    }

    private enum CodingKeys: String, CodingKey {
        case name, path, args
    }
}

public struct KimiAgentRef: Codable, Equatable, Sendable {
    public var agentId: String
    public var role: String?
    public var swarmIndex: Int?
    public var taskId: String?

    public init(agentId: String = "", role: String? = nil, swarmIndex: Int? = nil, taskId: String? = nil) {
        self.agentId = agentId
        self.role = role
        self.swarmIndex = swarmIndex
        self.taskId = taskId
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            agentId: c.decodeLenientString(forKey: .agentId) ?? "",
            role: c.decodeStrictString(forKey: .role),
            swarmIndex: c.decodeLenientInt(forKey: .swarmIndex),
            taskId: c.decodeStrictString(forKey: .taskId)
        )
    }

    private enum CodingKeys: String, CodingKey {
        case agentId = "agent_id"
        case role
        case swarmIndex = "swarm_index"
        case taskId = "task_id"
    }
}

public struct KimiItemDebug: Codable, Equatable, Sendable {
    public var model: String?
    public var finishReason: String?
    public var usage: KimiTokenUsage?
    public var provider: String?
    public var requestId: String?
    public var timing: JSONValue?

    public init(
        model: String? = nil,
        finishReason: String? = nil,
        usage: KimiTokenUsage? = nil,
        provider: String? = nil,
        requestId: String? = nil,
        timing: JSONValue? = nil
    ) {
        self.model = model
        self.finishReason = finishReason
        self.usage = usage
        self.provider = provider
        self.requestId = requestId
        self.timing = timing
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            model: c.decodeStrictString(forKey: .model),
            finishReason: c.decodeStrictString(forKey: .finishReason),
            usage: try? c.decode(KimiTokenUsage.self, forKey: .usage),
            provider: c.decodeStrictString(forKey: .provider),
            requestId: c.decodeStrictString(forKey: .requestId),
            timing: c.decodeLenientJSON(forKey: .timing)
        )
    }

    private enum CodingKeys: String, CodingKey {
        case model
        case finishReason = "finish_reason"
        case usage, provider
        case requestId = "request_id"
        case timing
    }
}

public struct KimiNotificationSource: Codable, Equatable, Sendable {
    public var kind: String
    public var id: String?

    public init(kind: String = "", id: String? = nil) {
        self.kind = kind
        self.id = id
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            kind: c.decodeStrictString(forKey: .kind) ?? "",
            id: c.decodeStrictString(forKey: .id)
        )
    }

    private enum CodingKeys: String, CodingKey {
        case kind, id
    }
}

public struct KimiNotificationOutput: Codable, Equatable, Sendable {
    public var file: String?
    public var preview: String?
    public var bytes: Int?
    public var truncated: Bool?

    public init(file: String? = nil, preview: String? = nil, bytes: Int? = nil, truncated: Bool? = nil) {
        self.file = file
        self.preview = preview
        self.bytes = bytes
        self.truncated = truncated
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            file: c.decodeStrictString(forKey: .file),
            preview: c.decodeStrictString(forKey: .preview),
            bytes: c.decodeLenientInt(forKey: .bytes),
            truncated: c.decodeLenientBool(forKey: .truncated)
        )
    }

    private enum CodingKeys: String, CodingKey {
        case file, preview, bytes, truncated
    }
}

public struct KimiNotificationAnswer: Codable, Equatable, Sendable {
    public var answers: [String: JSONValue]
    public var note: String?

    public init(answers: [String: JSONValue] = [:], note: String? = nil) {
        self.answers = answers
        self.note = note
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            answers: (try? c.decode([String: JSONValue].self, forKey: .answers)) ?? [:],
            note: c.decodeStrictString(forKey: .note)
        )
    }

    private enum CodingKeys: String, CodingKey {
        case answers, note
    }
}

/// turn / compaction 的 error 对象（`code` 源码 schema 为 string，客户端容错 Int/数字字符串）。
public struct KimiErrorInfo: Codable, Equatable, Sendable {
    public var code: Int?
    public var message: String
    public var statusCode: Int?
    public var name: String?
    public var requestId: String?
    public var retryable: Bool?
    public var providerErrorCode: String?

    public init(
        code: Int? = nil,
        message: String = "",
        statusCode: Int? = nil,
        name: String? = nil,
        requestId: String? = nil,
        retryable: Bool? = nil,
        providerErrorCode: String? = nil
    ) {
        self.code = code
        self.message = message
        self.statusCode = statusCode
        self.name = name
        self.requestId = requestId
        self.retryable = retryable
        self.providerErrorCode = providerErrorCode
    }

    public init(from decoder: any Decoder) throws {
        if let single = try? decoder.singleValueContainer(), let text = try? single.decode(String.self) {
            self.init(message: text)
            return
        }
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            code: c.decodeLenientInt(forKey: .code),
            message: c.decodeStrictString(forKey: .message) ?? "",
            statusCode: c.decodeLenientInt(forKey: .statusCode),
            name: c.decodeStrictString(forKey: .name),
            requestId: c.decodeStrictString(forKey: .requestId),
            retryable: c.decodeLenientBool(forKey: .retryable),
            providerErrorCode: c.decodeLenientString(forKey: .providerErrorCode)
        )
    }

    private enum CodingKeys: String, CodingKey {
        case code, message
        case statusCode = "status_code"
        case name
        case requestId = "request_id"
        case retryable
        case providerErrorCode = "provider_error_code"
    }
}
