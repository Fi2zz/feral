import Foundation

extension KimiClient {
    func listDirectory(
        server: RemoteServer, directory: String, path: String?
    ) async throws -> RemoteFileListing {
        let root = URL(fileURLWithPath: directory).standardizedFileURL.path
        let target = URL(fileURLWithPath: path ?? directory).standardizedFileURL.path

        if let listing = try? await list(workspace: root, target: target) {
            return listing
        }

        let page: KimiWorkspacePage = try await envelope("/api/v1/workspaces")
        let owning = page.items.map(\.root)
            .filter { root == $0 || root.hasPrefix($0 + "/") }
            .max { $0.count < $1.count }
        guard let owning else {
            throw RemoteError("这个目录不在任何 Kimi workspace 内。")
        }
        return try await list(workspace: owning, target: target)
    }

    func readFile(server: RemoteServer, directory: String, path: String) async throws -> String {
        let data = try await readFileData(
            server: server, directory: directory, path: path
        )
        guard let text = String(data: data, encoding: .utf8) else {
            throw RemoteError("这个文件不是文本。")
        }
        return text
    }

    func readFileData(
        server: RemoteServer, directory: String, path: String
    ) async throws -> Data {
        let root = URL(fileURLWithPath: directory).standardizedFileURL.path
        let file = URL(fileURLWithPath: path).standardizedFileURL.path
        guard file == root || file.hasPrefix(root + "/") else {
            throw RemoteError("这个文件超出项目目录。")
        }
        return try await raw(
            "/api/v1/fs:content",
            query: [URLQueryItem(name: "path", value: file)]
        )
    }

    func runningShells(server: RemoteServer, directory: String) async throws -> [RemoteShell] {
        await live.shells()
    }

    func shellOutput(server: RemoteServer, directory: String, shellID: String) async throws -> String {
        await live.output(taskID: shellID)
    }

    func stopShell(server: RemoteServer, directory: String, shellID: String) async throws {
        try await live.stopTask(shellID)
    }

    func runningJobs(server: RemoteServer, sessionID: String) async throws -> [RemoteJob] {
        await live.jobs()
    }

    func cancelJob(server: RemoteServer, jobID: String) async throws {
        try await live.stopTask(jobID)
    }

    private func list(workspace: String, target: String) async throws -> RemoteFileListing {
        let relative: String
        if target == workspace {
            relative = "."
        } else if target.hasPrefix(workspace + "/") {
            relative = String(target.dropFirst(workspace.count + 1))
        } else {
            relative = "."
        }
        let body = try JSONSerialization.data(withJSONObject: [
            "workspace": workspace,
            "path": relative,
            "depth": 1,
        ])
        let page: KimiFSListDTO = try await envelope(
            "/api/v1/workspace/fs:list", method: "POST", body: body
        )
        let entries = page.items.map { item in
            let path = Self.normalizedEntryPath(
                item.path, target: target, relative: relative, workspace: workspace
            )
            return RemoteFileEntry(
                path: path,
                type: item.kind == "directory" ? "directory" : "file"
            )
        }
        return RemoteFileListing(directory: workspace, entries: entries)
    }

    private static func normalizedEntryPath(
        _ path: String, target: String, relative: String, workspace: String
    ) -> String {
        if path.hasPrefix("/") { return path }
        if relative != ".", path == relative || path.hasPrefix(relative + "/") {
            return (workspace as NSString).appendingPathComponent(path)
        }
        return (target as NSString).appendingPathComponent(path)
    }
}

private nonisolated struct KimiFSListDTO: Decodable {
    var items: [KimiFSItemDTO]
}

private nonisolated struct KimiFSItemDTO: Decodable {
    var path: String
    var name: String?
    var kind: String?
}
