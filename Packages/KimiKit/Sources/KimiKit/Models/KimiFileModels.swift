import Foundation

public struct KimiFileEntry: Codable, Equatable, Sendable {
    public var path: String
    public var name: String
    public var kind: String
    public var isDirectoryRaw: Bool?
    public var size: Int64?
    public var mime: String?
    public var languageId: String?
    public var isBinary: Bool?
    public var gitStatus: String?
    public var childCount: Int?
    public var modifiedAt: Date?

    public init(
        path: String = "",
        name: String = "",
        kind: String = "",
        isDirectoryRaw: Bool? = nil,
        size: Int64? = nil,
        mime: String? = nil,
        languageId: String? = nil,
        isBinary: Bool? = nil,
        gitStatus: String? = nil,
        childCount: Int? = nil,
        modifiedAt: Date? = nil
    ) {
        self.path = path
        self.name = name
        self.kind = kind
        self.isDirectoryRaw = isDirectoryRaw
        self.size = size
        self.mime = mime
        self.languageId = languageId
        self.isBinary = isBinary
        self.gitStatus = gitStatus
        self.childCount = childCount
        self.modifiedAt = modifiedAt
    }

    public var isDir: Bool {
        kind == "directory" || isDirectoryRaw == true
    }

    private enum CodingKeys: String, CodingKey {
        case path, name, kind
        case isDirectoryRaw = "is_directory"
        case size, mime
        case languageId = "language_id"
        case isBinary = "is_binary"
        case gitStatus = "git_status"
        case childCount = "child_count"
        case modifiedAt = "modified_at"
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            path: c.decodeStrictString(forKey: .path) ?? "",
            name: c.decodeStrictString(forKey: .name) ?? "",
            kind: c.decodeStrictString(forKey: .kind) ?? "",
            isDirectoryRaw: c.decodeLenientBool(forKey: .isDirectoryRaw),
            size: c.decodeLenientInt64(forKey: .size),
            mime: c.decodeStrictString(forKey: .mime),
            languageId: c.decodeStrictString(forKey: .languageId),
            isBinary: c.decodeLenientBool(forKey: .isBinary),
            gitStatus: c.decodeStrictString(forKey: .gitStatus),
            childCount: c.decodeLenientInt(forKey: .childCount),
            modifiedAt: c.decodeLenientDate(forKey: .modifiedAt)
        )
    }
}

public struct KimiFileListPage: Codable, Equatable, Sendable {
    public var items: [KimiFileEntry]
    public var truncated: Bool
    public var childrenByPath: [String: [KimiFileEntry]]?
    /// 客户端补充的服务端 `item.path` 锚点根绝对路径（非 wire 字段）：会话 cwd 内的目标锚定会话 cwd，外部目标锚定其所属 root。
    public var basePath: String?

    public init(
        items: [KimiFileEntry] = [],
        truncated: Bool = false,
        childrenByPath: [String: [KimiFileEntry]]? = nil,
        basePath: String? = nil
    ) {
        self.items = items
        self.truncated = truncated
        self.childrenByPath = childrenByPath
        self.basePath = basePath
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            items: c.decodeLossyArray(KimiFileEntry.self, forKey: .items),
            truncated: c.decodeLenientBool(forKey: .truncated) ?? false,
            childrenByPath: try? c.decode([String: [KimiFileEntry]].self, forKey: .childrenByPath),
            basePath: nil
        )
    }

    /// `entry.path` 相对 `basePath`（锚点根），若为 `/` 开头则原样返回；相对路径去掉 `./` 前缀、合并 `//` 后拼到 `basePath`。
    public func absolutePath(for entryPath: String) -> String {
        if entryPath.hasPrefix("/") { return entryPath }
        var rel = entryPath
        while rel.hasPrefix("./") { rel.removeFirst(2) }
        guard let basePath, !basePath.isEmpty else { return rel }
        var cleanBase = basePath
        while cleanBase.contains("//") {
            cleanBase = cleanBase.replacingOccurrences(of: "//", with: "/")
        }
        while cleanBase.count > 1 && cleanBase.hasSuffix("/") {
            cleanBase.removeLast()
        }
        if rel.isEmpty || rel == "." {
            return cleanBase.isEmpty ? "/" : cleanBase
        }
        let prefix = cleanBase == "/" ? "" : cleanBase
        var joined = prefix + "/" + rel
        while joined.contains("//") {
            joined = joined.replacingOccurrences(of: "//", with: "/")
        }
        while joined.hasPrefix("./") {
            joined.removeFirst(2)
        }
        return joined
    }

    private enum CodingKeys: String, CodingKey {
        case items, truncated
        case childrenByPath = "children_by_path"
    }
}

public struct KimiFileReadResult: Codable, Equatable, Sendable {
    public var path: String
    public var content: String
    public var encoding: String
    public var size: Int64
    public var truncated: Bool
    public var etag: String
    public var mime: String
    public var languageId: String?
    public var lineCount: Int?
    public var isBinary: Bool

    public init(
        path: String = "",
        content: String = "",
        encoding: String = "",
        size: Int64 = 0,
        truncated: Bool = false,
        etag: String = "",
        mime: String = "",
        languageId: String? = nil,
        lineCount: Int? = nil,
        isBinary: Bool = false
    ) {
        self.path = path
        self.content = content
        self.encoding = encoding
        self.size = size
        self.truncated = truncated
        self.etag = etag
        self.mime = mime
        self.languageId = languageId
        self.lineCount = lineCount
        self.isBinary = isBinary
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            path: c.decodeStrictString(forKey: .path) ?? "",
            content: c.decodeStrictString(forKey: .content) ?? "",
            encoding: c.decodeStrictString(forKey: .encoding) ?? "",
            size: c.decodeLenientInt64(forKey: .size) ?? 0,
            truncated: c.decodeLenientBool(forKey: .truncated) ?? false,
            etag: c.decodeStrictString(forKey: .etag) ?? "",
            mime: c.decodeStrictString(forKey: .mime) ?? "",
            languageId: c.decodeStrictString(forKey: .languageId),
            lineCount: c.decodeLenientInt(forKey: .lineCount),
            isBinary: c.decodeLenientBool(forKey: .isBinary) ?? false
        )
    }

    private enum CodingKeys: String, CodingKey {
        case path, content, encoding, size, truncated, etag, mime
        case languageId = "language_id"
        case lineCount = "line_count"
        case isBinary = "is_binary"
    }
}

public struct KimiFileSearchHit: Codable, Equatable, Sendable {
    public var path: String
    public var name: String
    public var kind: String
    public var score: Double
    public var matchPositions: [Int]
    /// 客户端补充的绝对路径（非 wire 字段，不进 CodingKeys）：K4 搜索根可确定时与 `path` 同步填为 `/` 开头绝对路径。
    public var absolutePath: String?

    public init(
        path: String = "",
        name: String = "",
        kind: String = "",
        score: Double = 0,
        matchPositions: [Int] = [],
        absolutePath: String? = nil
    ) {
        self.path = path
        self.name = name
        self.kind = kind
        self.score = score
        self.matchPositions = matchPositions
        self.absolutePath = absolutePath
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            path: c.decodeStrictString(forKey: .path) ?? "",
            name: c.decodeStrictString(forKey: .name) ?? "",
            kind: c.decodeStrictString(forKey: .kind) ?? "",
            score: c.decodeLenientDouble(forKey: .score) ?? 0,
            matchPositions: (try? c.decode([Int].self, forKey: .matchPositions)) ?? [],
            absolutePath: nil
        )
    }

    private enum CodingKeys: String, CodingKey {
        case path, name, kind, score
        case matchPositions = "match_positions"
    }
}

public struct KimiGrepMatch: Codable, Equatable, Sendable {
    public var line: Int
    public var col: Int
    public var text: String
    public var before: [String]
    public var after: [String]

    public init(
        line: Int = 0,
        col: Int = 0,
        text: String = "",
        before: [String] = [],
        after: [String] = []
    ) {
        self.line = line
        self.col = col
        self.text = text
        self.before = before
        self.after = after
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            line: c.decodeLenientInt(forKey: .line) ?? 0,
            col: c.decodeLenientInt(forKey: .col) ?? 0,
            text: c.decodeStrictString(forKey: .text) ?? "",
            before: Self.decodeStringList(c, key: .before),
            after: Self.decodeStringList(c, key: .after)
        )
    }

    private static func decodeStringList(_ c: KeyedDecodingContainer<CodingKeys>, key: CodingKeys) -> [String] {
        if let list = try? c.decode([String].self, forKey: key) { return list }
        if let single = try? c.decode(String.self, forKey: key) { return [single] }
        return []
    }

    private enum CodingKeys: String, CodingKey {
        case line, col, text, before, after
    }
}

public struct KimiGrepFile: Codable, Equatable, Sendable {
    public var path: String
    public var matches: [KimiGrepMatch]

    public init(path: String = "", matches: [KimiGrepMatch] = []) {
        self.path = path
        self.matches = matches
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            path: c.decodeStrictString(forKey: .path) ?? "",
            matches: c.decodeLossyArray(KimiGrepMatch.self, forKey: .matches)
        )
    }

    private enum CodingKeys: String, CodingKey {
        case path, matches
    }
}

public typealias KimiGrepFileHit = KimiGrepFile

public struct KimiGrepResult: Codable, Equatable, Sendable {
    public typealias File = KimiGrepFile
    public typealias Match = KimiGrepMatch

    public var files: [KimiGrepFile]
    public var filesScanned: Int
    public var truncated: Bool
    public var elapsedMs: Int

    public init(
        files: [KimiGrepFile] = [],
        filesScanned: Int = 0,
        truncated: Bool = false,
        elapsedMs: Int = 0
    ) {
        self.files = files
        self.filesScanned = filesScanned
        self.truncated = truncated
        self.elapsedMs = elapsedMs
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            files: c.decodeLossyArray(KimiGrepFile.self, forKey: .files),
            filesScanned: c.decodeLenientInt(forKey: .filesScanned) ?? 0,
            truncated: c.decodeLenientBool(forKey: .truncated) ?? false,
            elapsedMs: c.decodeLenientInt(forKey: .elapsedMs) ?? 0
        )
    }

    private enum CodingKeys: String, CodingKey {
        case files
        case filesScanned = "files_scanned"
        case truncated
        case elapsedMs = "elapsed_ms"
    }
}
