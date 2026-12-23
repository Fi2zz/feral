import Foundation

extension KimiClient {
    /// KAP 官方文件夹选择器后端：不受已注册 workspace 限制，返回绝对路径。
    func browseDirectories(server: RemoteServer, path: String?) async throws -> RemoteDirectoryPage {
        var query: [URLQueryItem] = []
        if let path, !path.isEmpty {
            query.append(URLQueryItem(name: "path", value: path))
        }
        let page: KimiBrowsePage = try await envelope("/api/v1/fs::browse", query: query)
        let entries = page.entries.map { RemoteFileEntry(path: $0.path, type: "directory") }
        let parent = page.parent == page.path ? nil : page.parent
        return RemoteDirectoryPage(path: page.path, parentPath: parent, entries: entries)
    }

    func createDirectory(server: RemoteServer, path: String) async throws -> String {
        let body = try JSONSerialization.data(withJSONObject: ["path": path])
        let result: KimiPathResult = try await envelope(
            "/api/v1/fs::mkdir", method: "POST", body: body
        )
        return result.path
    }

    func registerProject(
        server: RemoteServer, root: String, name: String?
    ) async throws -> RemoteProject {
        var payload: [String: Any] = [
            "root": root,
            "idempotency_key": UUID().uuidString,
        ]
        if let trimmed = name?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty {
            payload["name"] = trimmed
        }
        let body = try JSONSerialization.data(withJSONObject: payload)
        let dto: KimiWorkspaceDTO = try await envelope(
            "/api/v1/workspaces", method: "POST", body: body
        )
        return KimiMapping.project(dto)
    }
}

private nonisolated struct KimiBrowsePage: Decodable {
    var path: String
    var parent: String?
    var entries: [KimiBrowseEntry]
}

private nonisolated struct KimiBrowseEntry: Decodable {
    var name: String
    var path: String
}

private nonisolated struct KimiPathResult: Decodable {
    var path: String
}
