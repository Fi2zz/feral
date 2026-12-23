import Foundation

public struct KimiBrowseEntry: Codable, Equatable, Sendable {
    public var path: String
    public var isDir: Bool
    public var name: String?

    public init(path: String, isDir: Bool, name: String? = nil) {
        self.path = path
        self.isDir = isDir
        self.name = name
    }

    private enum CodingKeys: String, CodingKey {
        case path, name
        case isDir = "is_dir"
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            path: c.decodeStrictString(forKey: .path) ?? "",
            isDir: c.decodeLenientBool(forKey: .isDir) ?? true,
            name: c.decodeStrictString(forKey: .name)
        )
    }
}

public struct KimiUploadedFile: Codable, Equatable, Sendable {
    public var id: String
    public var name: String
    public var mediaType: String
    public var size: Int64
    public var createdAt: Date?
    public var expiresAt: Date?

    public init(
        id: String = "",
        name: String = "",
        mediaType: String = "",
        size: Int64 = 0,
        createdAt: Date? = nil,
        expiresAt: Date? = nil
    ) {
        self.id = id
        self.name = name
        self.mediaType = mediaType
        self.size = size
        self.createdAt = createdAt
        self.expiresAt = expiresAt
    }

    public var fileID: String {
        get { id }
        set { id = newValue }
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, size
        case mediaType = "media_type"
        case createdAt = "created_at"
        case expiresAt = "expires_at"
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            id: c.decodeStrictString(forKey: .id) ?? "",
            name: c.decodeStrictString(forKey: .name) ?? "",
            mediaType: c.decodeStrictString(forKey: .mediaType) ?? "",
            size: c.decodeLenientInt64(forKey: .size) ?? 0,
            createdAt: c.decodeLenientDate(forKey: .createdAt),
            expiresAt: c.decodeLenientDate(forKey: .expiresAt)
        )
    }
}
