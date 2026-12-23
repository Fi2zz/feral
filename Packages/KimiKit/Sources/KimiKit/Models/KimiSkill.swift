import Foundation

public struct KimiSkill: Codable, Equatable, Sendable {
    public var name: String
    public var description: String
    public var path: String
    public var source: String
    public var workspaceDir: String?
    public var type: String?
    public var disableModelInvocation: Bool?
    public var scopes: [String]?

    public init(
        name: String = "",
        description: String = "",
        path: String = "",
        source: String = "",
        workspaceDir: String? = nil,
        type: String? = nil,
        disableModelInvocation: Bool? = nil,
        scopes: [String]? = nil
    ) {
        self.name = name
        self.description = description
        self.path = path
        self.source = source
        self.workspaceDir = workspaceDir
        self.type = type
        self.disableModelInvocation = disableModelInvocation
        self.scopes = scopes
    }

    /// §9.2 列表过滤：`scopes` 为 nil 或含 `"web"`，且 `type` 为 nil 或属于 `prompt/inline/flow`。
    public var isUserActivatableForWeb: Bool {
        let scopeOK = scopes?.contains("web") ?? true
        let typeOK = type.map { ["prompt", "inline", "flow"].contains($0) } ?? true
        return scopeOK && typeOK
    }

    private enum CodingKeys: String, CodingKey {
        case name, description, path, source
        case workspaceDir = "workspace_dir"
        case type
        case disableModelInvocation = "disable_model_invocation"
        case scopes
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            name: c.decodeStrictString(forKey: .name) ?? "",
            description: c.decodeStrictString(forKey: .description) ?? "",
            path: c.decodeStrictString(forKey: .path) ?? "",
            source: c.decodeStrictString(forKey: .source) ?? "",
            workspaceDir: c.decodeStrictString(forKey: .workspaceDir),
            type: c.decodeStrictString(forKey: .type),
            disableModelInvocation: c.decodeLenientBool(forKey: .disableModelInvocation),
            scopes: try? c.decode([String].self, forKey: .scopes)
        )
    }
}
