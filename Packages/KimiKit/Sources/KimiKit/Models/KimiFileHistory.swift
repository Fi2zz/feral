import Foundation

public struct KimiFileHistoryChange: Codable, Equatable, Sendable {
    public var path: String
    public var status: String
    public var additions: Int
    public var deletions: Int
    public var binary: Bool?
    public var oversize: Bool?

    public init(
        path: String = "",
        status: String = "",
        additions: Int = 0,
        deletions: Int = 0,
        binary: Bool? = nil,
        oversize: Bool? = nil
    ) {
        self.path = path
        self.status = status
        self.additions = additions
        self.deletions = deletions
        self.binary = binary
        self.oversize = oversize
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            path: c.decodeStrictString(forKey: .path) ?? "",
            status: c.decodeStrictString(forKey: .status) ?? "",
            additions: c.decodeLenientInt(forKey: .additions) ?? 0,
            deletions: c.decodeLenientInt(forKey: .deletions) ?? 0,
            binary: c.decodeLenientBool(forKey: .binary),
            oversize: c.decodeLenientBool(forKey: .oversize)
        )
    }

    private enum CodingKeys: String, CodingKey {
        case path, status, additions, deletions, binary, oversize
    }
}

public struct KimiFileHistoryChanges: Codable, Equatable, Sendable {
    public typealias Change = KimiFileHistoryChange

    public var changes: [KimiFileHistoryChange]
    public var recorded: Bool

    public init(changes: [KimiFileHistoryChange] = [], recorded: Bool = false) {
        self.changes = changes
        self.recorded = recorded
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            changes: c.decodeLossyArray(KimiFileHistoryChange.self, forKey: .changes),
            recorded: c.decodeLenientBool(forKey: .recorded) ?? false
        )
    }

    private enum CodingKeys: String, CodingKey {
        case changes, recorded
    }
}

/// `file-history/content` 响应（对应信封 `data`：`{"content": entry | null}`）的语义化模型。
///
/// 三种形态的精确映射（Spec §9.5）：
/// 1. `data.content == null`（快照不可用，不是空文件）：
///    `exists = false, content = nil, isUnavailable = true, text = nil`。
/// 2. `data.content` 对象存在、但内层 `content` 字符串缺失/null 且 `binary != true`（该阶段文件不存在）：
///    `exists = false, content = "", isUnavailable = false, text = ""`（可直接当 `""` 传给 diff）。
/// 3. 内层有 `content` 字符串（含空串 `""`）：
///    `exists = true, content = <字符串>, isUnavailable = false, text = content`。
/// 特例：`binary == true` 的 entry 视为存在（`exists = true, isBinary = true`），UI 应据 `isBinary` 显示二进制改动而不跑 diff。
public struct KimiFileHistoryContent: Codable, Equatable, Sendable {
    public var version: Int?
    public var content: String?
    public var binary: Bool?
    public var exists: Bool

    public init(
        version: Int? = nil,
        content: String? = nil,
        binary: Bool? = nil,
        exists: Bool = false
    ) {
        self.version = version
        self.content = content
        self.binary = binary
        self.exists = exists
    }

    /// `true` 仅表示快照不可用（`data.content == null`），与“该阶段文件不存在（`content == ""`）”区分。
    public var isUnavailable: Bool {
        !exists && content == nil
    }

    public var isBinary: Bool {
        binary == true
    }

    /// 文本内容：文件不存在阶段为 `""`；快照不可用时为 `nil`。
    public var text: String? {
        content
    }

    private enum CodingKeys: String, CodingKey {
        case version, content, binary
    }

    private struct EntryPayload: Codable {
        var version: Int?
        var content: String?
        var binary: Bool?

        init(version: Int?, content: String?, binary: Bool?) {
            self.version = version
            self.content = content
            self.binary = binary
        }

        init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            self.init(
                version: c.decodeLenientInt(forKey: .version),
                content: c.decodeStrictString(forKey: .content),
                binary: c.decodeLenientBool(forKey: .binary)
            )
        }

        private enum CodingKeys: String, CodingKey {
            case version, content, binary
        }
    }

    public init(from decoder: any Decoder) throws {
        if let single = try? decoder.singleValueContainer(), single.decodeNil() {
            self.init()
            return
        }
        let c = try decoder.container(keyedBy: CodingKeys.self)

        // 外层包装形态 {"content": {entry...}}
        if let entry = try? c.decode(EntryPayload.self, forKey: .content) {
            self.init(fromEntry: entry.version, contentString: entry.content, binary: entry.binary)
            return
        }
        // 外层包装 {"content": null}（内层 entry 若自带 version 键则按内层处理）
        if c.contains(.content), (try? c.decodeNil(forKey: .content)) == true, !c.contains(.version) {
            self.init()
            return
        }
        // 直接传入内层 entry 对象（或扁平 {"content": "..."}）
        self.init(
            fromEntry: c.decodeLenientInt(forKey: .version),
            contentString: c.decodeStrictString(forKey: .content),
            binary: c.decodeLenientBool(forKey: .binary)
        )
    }

    private init(fromEntry version: Int?, contentString: String?, binary: Bool?) {
        if let contentString {
            self.init(version: version, content: contentString, binary: binary, exists: true)
        } else if binary == true {
            self.init(version: version, content: "", binary: binary, exists: true)
        } else {
            self.init(version: version, content: "", binary: binary, exists: false)
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        if isUnavailable {
            try c.encodeNil(forKey: .content)
        } else {
            let payload = EntryPayload(
                version: version,
                content: exists ? (content ?? "") : nil,
                binary: binary
            )
            try c.encode(payload, forKey: .content)
        }
    }
}
