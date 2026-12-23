import Foundation

public struct KimiPromptImage: Sendable, Equatable {
    public var data: Data?
    public var fileID: String?
    public var mime: String
    public var name: String?

    public init(
        data: Data? = nil,
        fileID: String? = nil,
        mime: String = "image/jpeg",
        name: String? = nil
    ) {
        self.data = data
        self.fileID = fileID
        self.mime = mime
        self.name = name
    }
}

public struct KimiPromptFile: Sendable, Equatable {
    public var fileID: String?
    public var path: String?
    public var name: String?
    public var mime: String?
    public var byteCount: Int64?

    public init(
        fileID: String? = nil,
        path: String? = nil,
        name: String? = nil,
        mime: String? = nil,
        byteCount: Int64? = nil
    ) {
        self.fileID = fileID
        self.path = path
        self.name = name
        self.mime = mime
        self.byteCount = byteCount
    }
}

public struct KimiPromptInput: Sendable, Equatable {
    public var text: String
    public var images: [KimiPromptImage]
    public var files: [KimiPromptFile]
    public var skills: [KimiSkillRef]
    public var agentID: String?

    public init(
        text: String = "",
        images: [KimiPromptImage] = [],
        files: [KimiPromptFile] = [],
        skills: [KimiSkillRef] = [],
        agentID: String? = nil
    ) {
        self.text = text
        self.images = images
        self.files = files
        self.skills = skills
        self.agentID = agentID
    }
}

public enum KimiPromptBuilder {
    /// 构建 `messageContentSchema` content 块数组。
    ///
    /// 约定（全部与官方 `message.ts` schema 核对）：
    /// - `image` source `kind` 支持 `base64`（需 `media_type`+非空 `data`）、`file`（需 `file_id`）、`path`（需 `path`）等。
    /// - `video` source 与 `image` 同一 `imageSourceSchema`。
    /// - 普通 `type:"file"` 块：`file_id` 与 `path` 严格二选一；带 `file_id` 时 `name`、`media_type`、`size` 三个必填
    ///   （`size` 允许 schema 意义的非负整数，但客户端绝不在 `byteCount == nil` 时瞎填 0，缺大小直接抛错）。
    /// - `image`/`video` 的 `name` 仅在非空白时附带（schema 要求 `name` 若存在须 `min(1)`）。
    /// - `skills` 非空且没有非空白 `text` 块时，自动追加一个 `/skill` 简短 `text` 块（满足 `promptWithSkills` 非空约束）。
    /// - 完全空输入抛 `KimiError`「消息内容不能为空」；图片/附件缺数据抛带明确中文说明的 `KimiError`，绝不静默丢弃。
    public static func contentBlocks(input: KimiPromptInput) throws -> [[String: Any]] {
        var blocks: [[String: Any]] = []
        if !input.text.isEmpty {
            blocks.append(["type": "text", "text": input.text])
        }

        for image in input.images {
            if let data = image.data, !data.isEmpty {
                var block: [String: Any] = [
                    "type": "image",
                    "source": [
                        "kind": "base64",
                        "media_type": nonBlank(image.mime) ?? "image/jpeg",
                        "data": data.base64EncodedString(),
                    ],
                ]
                putName(image.name, into: &block)
                blocks.append(block)
            } else if let fileID = nonBlank(image.fileID) {
                var block: [String: Any] = [
                    "type": "image",
                    "source": ["kind": "file", "file_id": fileID],
                ]
                putName(image.name, into: &block)
                blocks.append(block)
            } else {
                throw KimiError(message: "有图片缺少可读取的数据，请重新选择后再发送")
            }
        }

        for file in input.files {
            let mimeLower = (file.mime ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let fileID = nonBlank(file.fileID)
            let path = nonBlank(file.path)

            if mimeLower.hasPrefix("image/") {
                if let fileID {
                    var block: [String: Any] = [
                        "type": "image",
                        "source": ["kind": "file", "file_id": fileID],
                    ]
                    putName(file.name, into: &block)
                    blocks.append(block)
                } else if let path {
                    var block: [String: Any] = [
                        "type": "image",
                        "source": ["kind": "path", "path": path],
                    ]
                    putName(file.name, into: &block)
                    blocks.append(block)
                } else {
                    throw KimiError(message: "图片附件缺少可读取的文件信息，请重新选择")
                }
            } else if mimeLower.hasPrefix("video/") {
                if let fileID {
                    var block: [String: Any] = [
                        "type": "video",
                        "source": ["kind": "file", "file_id": fileID],
                    ]
                    putName(file.name, into: &block)
                    blocks.append(block)
                } else if let path {
                    var block: [String: Any] = [
                        "type": "video",
                        "source": ["kind": "path", "path": path],
                    ]
                    putName(file.name, into: &block)
                    blocks.append(block)
                } else {
                    throw KimiError(message: "视频附件缺少可读取的文件信息，请重新选择")
                }
            } else {
                if let fileID {
                    guard let size = file.byteCount, size >= 0 else {
                        throw KimiError(message: "附件缺少文件大小信息，请重新选择")
                    }
                    let name = nonBlank(file.name) ?? basename(of: file.path) ?? "file"
                    let mediaType = nonBlank(file.mime) ?? "application/octet-stream"
                    blocks.append([
                        "type": "file",
                        "file_id": fileID,
                        "name": name,
                        "media_type": mediaType,
                        "size": Int(size),
                    ])
                } else if let path {
                    var block: [String: Any] = ["type": "file", "path": path]
                    putName(file.name, into: &block)
                    blocks.append(block)
                } else {
                    throw KimiError(message: "附件缺少文件信息，请重新选择")
                }
            }
        }

        let hasNonBlankTextBlock = blocks.contains { block in
            guard block["type"] as? String == "text" else { return false }
            return nonBlank(block["text"] as? String) != nil
        }
        if !input.skills.isEmpty, !hasNonBlankTextBlock {
            let fallbackText = "/" + input.skills.map(\.name).joined(separator: ", ")
            blocks.append(["type": "text", "text": fallbackText])
        }

        guard !blocks.isEmpty else {
            throw KimiError(message: "消息内容不能为空")
        }
        return blocks
    }

    /// 构造提交 prompt 的 body：
    /// - 默认 PUT `/prompts/{prompt_id}`：`legacyIncludePromptID` 为 `false`，body **不含** `prompt_id`；
    ///   legacy `POST /prompts` 传 `legacyIncludePromptID: true` 才加 `prompt_id`。
    /// - `agent_id` 若传入形如 `session::agent` 的作用域字符串，自动拆出纯 `agent` 部分（绝不把 `::` 发给服务器）。
    /// - `promptID` 校验 `^[A-Za-z0-9_-]{1,128}$`，不合规抛 `KimiError`。
    public static func promptBody(
        promptID: String,
        input: KimiPromptInput,
        delivery: String? = nil,
        includeSkillsAndAgent: Bool = true,
        legacyIncludePromptID: Bool = false
    ) throws -> [String: Any] {
        guard isValidPromptID(promptID) else {
            throw KimiError(message: "prompt_id 格式不合法（需为 1–128 位字母、数字、下划线或短横线）")
        }
        if let delivery, !["queue", "steer"].contains(delivery) {
            throw KimiError(message: "delivery 仅支持 queue 或 steer")
        }

        var blockInput = input
        if !includeSkillsAndAgent {
            blockInput.skills = []
        }
        let content = try contentBlocks(input: blockInput)

        var body: [String: Any] = ["content": content]
        if let delivery {
            body["delivery"] = delivery
        }

        if includeSkillsAndAgent {
            if !input.skills.isEmpty {
                body["skills"] = input.skills.map { ref -> [String: Any] in
                    var item: [String: Any] = ["name": ref.name]
                    if let path = ref.path { item["path"] = path }
                    if let args = ref.args { item["args"] = args }
                    return item
                }
            }
            if let rawAgent = nonBlank(input.agentID) {
                let pureAgentID: String
                if rawAgent.contains("::") {
                    pureAgentID = KimiSubagentKey.resolveScope(rawAgent).agentID
                } else {
                    pureAgentID = rawAgent
                }
                if !pureAgentID.isEmpty {
                    body["agent_id"] = pureAgentID
                }
            }
        }

        if legacyIncludePromptID {
            body["prompt_id"] = promptID
        }
        return body
    }

    public static func isValidPromptID(_ promptID: String) -> Bool {
        guard !promptID.isEmpty, promptID.utf8.count <= 128 else { return false }
        return promptID.unicodeScalars.allSatisfy { scalar in
            (scalar >= "a" && scalar <= "z")
                || (scalar >= "A" && scalar <= "Z")
                || (scalar >= "0" && scalar <= "9")
                || scalar == "_"
                || scalar == "-"
        }
    }

    private static func putName(_ name: String?, into block: inout [String: Any]) {
        if let value = nonBlank(name) {
            block["name"] = value
        }
    }

    private static func nonBlank(_ value: String?) -> String? {
        guard let value else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : value
    }

    private static func basename(of path: String?) -> String? {
        guard let path, !path.isEmpty else { return nil }
        let parts = path.split(separator: "/", omittingEmptySubsequences: true)
        guard let last = parts.last, !last.isEmpty else { return nil }
        return String(last)
    }
}

/// Prompt 提交回执（2.11 `PUT /prompts/{id}` `promptSubmitResultSchema` 与 legacy `PromptItem` 兼容）。
///
/// Outbox 清除语义（供 K8/K9 使用，切勿重发服务端已受理的回执）：
/// - `isQueued == true`（`acceptedAs == "queue"` / `status == "queued"` / `held == true`）：服务端**已受理并排队/暂存**，
///   Outbox **必须清除且绝不重发**，UI 气泡保持排队态直到对应 turn 出现。
/// - `isBlockedOrFailed == true`（`status == "blocked"` 或 `"failed"`）：服务端已受理但执行受阻/失败，
///   Outbox **同样清除不重发**，UI 展示受阻/失败原因（如 hook 拦截文案）。
/// - `wasAborted == true`（`submitted == false` 或 `aborted == true`）：服务端已收到但本次提交被中止（未入轮执行）。
public struct KimiPromptReceipt: Codable, Equatable, Sendable {
    public var promptID: String
    public var userMessageId: String?
    public var status: String?
    public var acceptedAs: String?
    public var turnID: String?
    public var submitted: Bool?
    public var aborted: Bool?
    public var held: Bool?

    public init(
        promptID: String = "",
        userMessageId: String? = nil,
        status: String? = nil,
        acceptedAs: String? = nil,
        turnID: String? = nil,
        submitted: Bool? = nil,
        aborted: Bool? = nil,
        held: Bool? = nil
    ) {
        self.promptID = promptID
        self.userMessageId = userMessageId
        self.status = status
        self.acceptedAs = acceptedAs
        self.turnID = turnID
        self.submitted = submitted
        self.aborted = aborted
        self.held = held
    }

    public var wasAborted: Bool {
        submitted == false || aborted == true
    }

    public var isQueued: Bool {
        acceptedAs == "queue" || status == "queued" || held == true
    }

    public var isBlockedOrFailed: Bool {
        status == "blocked" || status == "failed"
    }

    private enum CodingKeys: String, CodingKey {
        case promptID = "prompt_id"
        case userMessageId = "user_message_id"
        case status
        case acceptedAs = "accepted_as"
        case turnID = "turn_id"
        case submitted, aborted, held
        case data
    }

    private enum CamelKeys: String, CodingKey {
        case promptId, userMessageId, acceptedAs, turnId
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let camel = try? decoder.container(keyedBy: CamelKeys.self)

        let directPromptID = (try? c.decode(String.self, forKey: .promptID))
            ?? (try? camel?.decode(String.self, forKey: .promptId))

        if directPromptID == nil, let nested = try? c.decode(KimiPromptReceipt.self, forKey: .data) {
            self = nested
            return
        }

        self.init(
            promptID: directPromptID ?? "",
            userMessageId: (try? c.decode(String.self, forKey: .userMessageId))
                ?? (try? camel?.decode(String.self, forKey: .userMessageId)),
            status: try? c.decode(String.self, forKey: .status),
            acceptedAs: (try? c.decode(String.self, forKey: .acceptedAs))
                ?? (try? camel?.decode(String.self, forKey: .acceptedAs)),
            turnID: (try? c.decode(String.self, forKey: .turnID))
                ?? (try? camel?.decode(String.self, forKey: .turnId)),
            submitted: try? c.decode(Bool.self, forKey: .submitted),
            aborted: try? c.decode(Bool.self, forKey: .aborted),
            held: try? c.decode(Bool.self, forKey: .held)
        )
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(promptID, forKey: .promptID)
        try c.encodeIfPresent(userMessageId, forKey: .userMessageId)
        try c.encodeIfPresent(status, forKey: .status)
        try c.encodeIfPresent(acceptedAs, forKey: .acceptedAs)
        try c.encodeIfPresent(turnID, forKey: .turnID)
        try c.encodeIfPresent(submitted, forKey: .submitted)
        try c.encodeIfPresent(aborted, forKey: .aborted)
        try c.encodeIfPresent(held, forKey: .held)
    }

    public init(jsonData: Data) throws {
        self = try JSONDecoder().decode(Self.self, from: jsonData)
    }
}
