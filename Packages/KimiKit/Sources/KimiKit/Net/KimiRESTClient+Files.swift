import CryptoKit
import Foundation

extension KimiRESTClient {
    // MARK: - 会话文件系统

    public func listFiles(
        sessionID: String,
        directory: String? = nil,
        path: String? = nil,
        depth: Int = 1,
        limit: Int = 200,
        includeGitStatus: Bool = true,
        showHidden: Bool = false,
        sort: String = "type_first"
    ) async throws -> KimiFileListPage {
        let scope = Self.splitSessionScope(sessionID)
        let targetPath = path ?? directory ?? "."
        let body: [String: Any] = [
            "path": targetPath,
            "depth": min(10, max(1, depth)),
            "limit": min(1000, max(1, limit)),
            "show_hidden": showHidden,
            "follow_gitignore": true,
            "sort": sort,
            "include_git_status": includeGitStatus,
        ]
        let cwd = await sessionCWD(for: scope.sessionID)
        var page: KimiFileListPage = try await httpClient.envelope(
            KimiFileListPage.self,
            "/api/v1/sessions/\(Self.encodePathSegment(scope.sessionID))/fs:list",
            method: "POST",
            body: Self.jsonData(body)
        )
        page.basePath = await listAnchorBasePath(
            cwd: cwd,
            targetPath: targetPath,
            directoryFallback: directory
        )
        return page
    }

    /// 计算服务端 `item.path` 的真正锚点根：
    /// - 目标为相对路径或位于会话 cwd 内：锚点根为会话 cwd（`item.path` 相对 cwd 且含子目录前缀）；
    /// - 目标绝对路径在会话 cwd 外：锚点根为包含它的 workspace root / additionalDir（最深匹配根）；
    /// - 拿不到会话 cwd 等兜底场景：退回目标绝对路径或原始目标串。
    private func listAnchorBasePath(
        cwd: String?,
        targetPath: String,
        directoryFallback: String?
    ) async -> String? {
        if !targetPath.hasPrefix("/") {
            if let cwd { return cwd }
            if let dir = Self.nonBlank(directoryFallback), dir.hasPrefix("/") {
                return Self.normalizedDirectoryPath(dir)
            }
            return targetPath
        }

        let target = Self.normalizedDirectoryPath(targetPath)
        if let cwd, (target == cwd || target.hasPrefix(cwd == "/" ? "/" : cwd + "/")) {
            return cwd
        }

        if let workspaces = try? await workspaces() {
            var roots: [String] = []
            for ws in workspaces {
                let candidates = [ws.root] + (ws.additionalDirs ?? [])
                for candidate in candidates where candidate.hasPrefix("/") {
                    let normalized = Self.normalizedDirectoryPath(candidate)
                    if !normalized.isEmpty, !roots.contains(normalized) {
                        roots.append(normalized)
                    }
                }
            }
            let containing = roots.filter { root in
                (target == root) || target.hasPrefix(root == "/" ? "/" : root + "/")
            }
            if let deepest = containing.max(by: { $0.count < $1.count }) {
                return deepest
            }
        }
        return target
    }

    public func readFile(
        sessionID: String,
        path: String,
        offset: Int = 0,
        length: Int = 2 * 1024 * 1024
    ) async throws -> KimiFileReadResult {
        let scope = Self.splitSessionScope(sessionID)
        let effectiveOffset = max(0, offset)
        let effectiveLength = min(10_485_760, max(1, length))

        do {
            let body: [String: Any] = [
                "path": path,
                "offset": effectiveOffset,
                "length": effectiveLength,
                "encoding": "auto",
            ]
            return try await httpClient.envelope(
                KimiFileReadResult.self,
                "/api/v1/sessions/\(Self.encodePathSegment(scope.sessionID))/fs:read",
                method: "POST",
                body: Self.jsonData(body)
            )
        } catch let error as KimiError where Self.shouldFallbackGlobalFSRead(error) {
            let fallbackPath: String
            if path.hasPrefix("/") {
                fallbackPath = path
            } else if let cwd = await sessionCWD(for: scope.sessionID), cwd.hasPrefix("/") {
                fallbackPath = Self.joinPath(cwd, relative: path)
            } else {
                // 拼不出绝对路径时抛原始 error，不拿相对 path 撞 /fs:content 的 40001 覆盖原错误
                throw error
            }
            let rangeEnd = effectiveOffset + effectiveLength - 1
            let response = try await httpClient.raw(
                "/api/v1/fs:content",
                query: [URLQueryItem(name: "path", value: fallbackPath)],
                headers: ["Range": "bytes=\(effectiveOffset)-\(rangeEnd)"],
                allowedStatuses: [200, 206]
            )
            return Self.makeFileReadResult(
                path: fallbackPath,
                response: response,
                offset: effectiveOffset,
                maxLength: effectiveLength
            )
        }
    }

    private nonisolated static func shouldFallbackGlobalFSRead(_ error: KimiError) -> Bool {
        if error.kind == .endpointUnavailable { return true }
        if let code = error.code, [41304, 40409, 40401, 40420, 40422].contains(code) { return true }
        return false
    }

    private nonisolated static func makeFileReadResult(
        path: String,
        response: KimiHTTPResponse,
        offset: Int,
        maxLength: Int
    ) -> KimiFileReadResult {
        let slice: Data
        let serverReturnedMore: Bool
        let totalSize: Int64
        let endOffsetExclusive: Int64

        if response.statusCode == 200 {
            // HTTP 200（非 206）说明服务端没按 Range 返回、给的是全量字节：客户端先 dropFirst(offset) 再 prefix(maxLength)
            let bodyCount = response.body.count
            let startIndex = min(max(0, offset), bodyCount)
            let remaining = response.body.dropFirst(startIndex)
            serverReturnedMore = remaining.count > maxLength
            slice = Data(remaining.prefix(maxLength))
            totalSize = Int64(bodyCount)
            endOffsetExclusive = Int64(startIndex + slice.count)
        } else {
            serverReturnedMore = response.body.count > maxLength
            slice = serverReturnedMore ? Data(response.body.prefix(maxLength)) : response.body
            endOffsetExclusive = Int64(max(0, offset)) + Int64(slice.count)
            totalSize = {
                if let contentRange = response.value(forHeader: "content-range") {
                    // 形如 "bytes 10-13/100"
                    if let slash = contentRange.lastIndex(of: "/") {
                        let tail = String(contentRange[contentRange.index(after: slash)...])
                            .trimmingCharacters(in: .whitespacesAndNewlines)
                        if let total = Int64(tail) { return total }
                    }
                }
                return Int64(response.body.count)
            }()
        }
        let truncated = serverReturnedMore || totalSize > endOffsetExclusive
        let mimeHeader = response.value(forHeader: "content-type") ?? ""
        let mime = mimeHeader.split(separator: ";", maxSplits: 1).first.map {
            String($0).trimmingCharacters(in: .whitespacesAndNewlines)
        } ?? ""

        if let text = String(data: slice, encoding: .utf8) {
            return KimiFileReadResult(
                path: path,
                content: text,
                encoding: "utf-8",
                size: totalSize,
                truncated: truncated,
                etag: response.value(forHeader: "etag") ?? "",
                mime: mime.isEmpty ? "text/plain" : mime,
                isBinary: false
            )
        }
        return KimiFileReadResult(
            path: path,
            content: slice.base64EncodedString(),
            encoding: "base64",
            size: totalSize,
            truncated: truncated,
            etag: response.value(forHeader: "etag") ?? "",
            mime: mime.isEmpty ? "application/octet-stream" : mime,
            isBinary: true
        )
    }

    public func searchFiles(
        sessionID: String? = nil,
        workspace: String? = nil,
        query: String,
        limit: Int = 50
    ) async throws -> [KimiFileSearchHit] {
        try requireGate(gates.canUseFSQuery, minVersion: "2.7.0", feature: "文件搜索（需服务端开启 fs_query）")
        let limitClamped = min(200, max(1, limit))
        let path: String
        var body: [String: Any] = [
            "query": query,
            "limit": limitClamped,
            "follow_gitignore": true,
        ]
        if let sid = sessionID.flatMap({ Self.nonBlank($0) }) {
            let rootID = Self.splitSessionScope(sid).sessionID
            path = "/api/v1/sessions/\(Self.encodePathSegment(rootID))/fs:search"
        } else {
            guard let ws = Self.nonBlank(workspace) else {
                throw KimiError(code: nil, message: "文件搜索需要 sessionID 或 workspace。", kind: .other)
            }
            path = "/api/v1/workspace/fs:search"
            body["workspace"] = ws
        }
        let payload: SearchItemsPayload = try await httpClient.envelope(
            SearchItemsPayload.self,
            path,
            method: "POST",
            body: Self.jsonData(body)
        )
        let root: String?
        let hasRelativePath = payload.items.contains { !$0.path.hasPrefix("/") }
        if !hasRelativePath {
            root = nil
        } else if let sid = sessionID.flatMap({ Self.nonBlank($0) }) {
            root = await sessionCWD(for: sid)
        } else if let ws = Self.nonBlank(workspace) {
            root = await workspaceSearchRoot(ws)
        } else {
            root = nil
        }
        return Self.resolveSearchHitPaths(payload.items, root: root)
    }

    public func suggestFiles(
        sessionID: String? = nil,
        workspace: String? = nil,
        query: String,
        limit: Int = 20,
        showHidden: Bool = false
    ) async throws -> [KimiFileSearchHit] {
        let sid = sessionID.flatMap { Self.nonBlank($0) }.map { Self.splitSessionScope($0).sessionID }
        var resolvedWorkspace = Self.nonBlank(workspace)
        if resolvedWorkspace == nil, let sid {
            if let s = try? await session(id: sid) {
                resolvedWorkspace = Self.nonBlank(s.workspaceId) ?? Self.nonBlank(s.directory)
            }
        }

        if let ws = resolvedWorkspace {
            let body: [String: Any] = [
                "workspace": ws,
                "query": query,
                "limit": min(200, max(1, limit)),
                "follow_gitignore": true,
                "show_hidden": showHidden,
                "stream": false,
            ]
            do {
                let payload: SearchItemsPayload = try await httpClient.envelope(
                    SearchItemsPayload.self,
                    "/api/v1/workspace/fs:suggest",
                    method: "POST",
                    body: Self.jsonData(body)
                )
                let root: String?
                let hasRelativePath = payload.items.contains { !$0.path.hasPrefix("/") }
                if !hasRelativePath {
                    root = nil
                } else if ws.hasPrefix("/") {
                    root = Self.normalizedDirectoryPath(ws)
                } else if let wsRoot = await workspaceSearchRoot(ws) {
                    root = wsRoot
                } else if let sid {
                    root = await sessionCWD(for: sid)
                } else {
                    root = nil
                }
                return Self.resolveSearchHitPaths(payload.items, root: root)
            } catch let error as KimiError where error.kind == .endpointUnavailable {
                // Spec §9.2：suggest 路由 404 不存在时回退 fs:search
                return try await searchFiles(
                    sessionID: sid,
                    workspace: ws,
                    query: query,
                    limit: limit
                )
            }
        }

        if let sid {
            return try await searchFiles(sessionID: sid, workspace: nil, query: query, limit: limit)
        }
        throw KimiError(code: nil, message: "文件补全需要 sessionID 或 workspace。", kind: .other)
    }

    /// 解析 `workspace` 参数（绝对目录路径直接规范化；workspace_id 查 `workspaces()` 拿其 root）作为搜索根。
    private func workspaceSearchRoot(_ workspace: String) async -> String? {
        if workspace.hasPrefix("/") {
            return Self.normalizedDirectoryPath(workspace)
        }
        guard let list = try? await workspaces(),
              let ws = list.first(where: { $0.id == workspace }),
              let root = Self.nonBlank(ws.root), root.hasPrefix("/")
        else { return nil }
        return Self.normalizedDirectoryPath(root)
    }

    /// 把相对（或带 `./` 前缀）的 `path` 拼上搜索根绝对路径；`path` 已是 `/` 开头则保持原样。同步填充非 Codable `absolutePath`。
    private nonisolated static func resolveSearchHitPaths(
        _ items: [KimiFileSearchHit],
        root: String?
    ) -> [KimiFileSearchHit] {
        items.map { item in
            var hit = item
            if item.path.hasPrefix("/") {
                hit.absolutePath = item.path
            } else if let root = Self.nonBlank(root) {
                let resolved = Self.joinPath(root, relative: item.path)
                hit.path = resolved
                hit.absolutePath = resolved
            } else {
                hit.absolutePath = nil
            }
            return hit
        }
    }

    public func grepFiles(
        sessionID: String,
        pattern: String,
        regex: Bool = false,
        caseSensitive: Bool = false,
        maxTotalMatches: Int = 1000,
        contextLines: Int = 1
    ) async throws -> KimiGrepResult {
        let scope = Self.splitSessionScope(sessionID)
        let body: [String: Any] = [
            "pattern": pattern,
            "regex": regex,
            "case_sensitive": caseSensitive,
            "follow_gitignore": true,
            "max_files": 200,
            "max_matches_per_file": 50,
            "max_total_matches": min(100_000, max(1, maxTotalMatches)),
            "context_lines": min(10, max(0, contextLines)),
        ]
        return try await httpClient.envelope(
            KimiGrepResult.self,
            "/api/v1/sessions/\(Self.encodePathSegment(scope.sessionID))/fs:grep",
            method: "POST",
            body: Self.jsonData(body)
        )
    }

    public func gitStatus(
        sessionID: String,
        root: String? = nil,
        includePullRequest: Bool = true
    ) async throws -> KimiGitStatus {
        let scope = Self.splitSessionScope(sessionID)
        var body: [String: Any] = [
            "include_pull_request": includePullRequest,
            "include_untracked": true,
        ]
        if let root = Self.nonBlank(root) { body["root"] = root }
        return try await httpClient.envelope(
            KimiGitStatus.self,
            "/api/v1/sessions/\(Self.encodePathSegment(scope.sessionID))/fs:git_status",
            method: "POST",
            body: Self.jsonData(body)
        )
    }

    public func fileDiff(
        sessionID: String,
        path: String,
        root: String? = nil
    ) async throws -> KimiFileDiff {
        let scope = Self.splitSessionScope(sessionID)
        var body: [String: Any] = ["path": path]
        if let root = Self.nonBlank(root) { body["root"] = root }
        return try await httpClient.envelope(
            KimiFileDiff.self,
            "/api/v1/sessions/\(Self.encodePathSegment(scope.sessionID))/fs:diff",
            method: "POST",
            body: Self.jsonData(body)
        )
    }

    /// `fs:stat`：服务端返回的 `entry.path` 为相对会话 cwd 的 `toRel`；此处尽量归一成以 `/` 开头的绝对路径
    /// （仅当会话 cwd 获取失败时才保留原始相对 path）。
    public func fileStat(sessionID: String, path: String) async throws -> KimiFileEntry? {
        let scope = Self.splitSessionScope(sessionID)
        do {
            var entry: KimiFileEntry = try await httpClient.envelope(
                KimiFileEntry.self,
                "/api/v1/sessions/\(Self.encodePathSegment(scope.sessionID))/fs:stat",
                method: "POST",
                body: Self.jsonData(["path": path])
            )
            if !entry.path.hasPrefix("/"), let cwd = await sessionCWD(for: scope.sessionID) {
                entry.path = Self.joinPath(cwd, relative: entry.path)
            }
            return entry
        } catch let error as KimiError where error.code == 40409 {
            return nil
        }
    }

    public func fileSize(sessionID: String, path: String) async throws -> Int64? {
        try await fileStat(sessionID: sessionID, path: path)?.size
    }

    // MARK: - 全局目录浏览与 mkdir

    public func browseDirectories(
        path: String? = nil
    ) async throws -> (path: String, parent: String?, entries: [KimiBrowseEntry]) {
        var queryItems: [URLQueryItem] = []
        if let path = Self.nonBlank(path) {
            queryItems.append(URLQueryItem(name: "path", value: path))
        }
        let page: BrowsePagePayload = try await httpClient.envelope(
            BrowsePagePayload.self,
            "/api/v1/fs:browse",
            query: queryItems
        )
        let parent = (page.parent == page.path) ? nil : page.parent
        return (page.path, parent, page.entries)
    }

    @discardableResult
    public func createDirectory(path: String) async throws -> String {
        let payload: PathOnlyPayload = try await httpClient.envelope(
            PathOnlyPayload.self,
            "/api/v1/fs:mkdir",
            method: "POST",
            body: Self.jsonData(["path": path])
        )
        return payload.path
    }

    @discardableResult
    public func mkdirInSession(
        sessionID: String,
        path: String,
        recursive: Bool = false
    ) async throws -> KimiFileEntry {
        let scope = Self.splitSessionScope(sessionID)
        return try await httpClient.envelope(
            KimiFileEntry.self,
            "/api/v1/sessions/\(Self.encodePathSegment(scope.sessionID))/fs:mkdir",
            method: "POST",
            body: Self.jsonData(["path": path, "recursive": recursive])
        )
    }

    // MARK: - 下载与上传

    public func downloadMedia(
        sessionID: String,
        fileID: String,
        maxBytes: Int64? = nil
    ) async throws -> Data {
        let scope = Self.splitSessionScope(sessionID)
        let mediaPath = "/api/v1/sessions/\(Self.encodePathSegment(scope.sessionID))/media/\(Self.encodePathSegment(fileID))"
        let filesPath = "/api/v1/files/\(Self.encodePathSegment(fileID))"
        var headers: [String: String] = [:]
        if let maxBytes, maxBytes > 0 {
            headers["Range"] = "bytes=0-\(maxBytes - 1)"
        }

        let response: KimiHTTPResponse
        do {
            response = try await httpClient.raw(mediaPath, headers: headers, allowedStatuses: [200, 206])
        } catch let error as KimiError where error.httpStatus == 404 && error.kind != .relayOffline {
            // 会话媒体库找不到（staged 附件或会话媒体未入库）回退全局 /files/{id}
            response = try await httpClient.raw(filesPath, headers: headers, allowedStatuses: [200, 206])
        }

        if let maxBytes, maxBytes > 0 {
            return Data(response.body.prefix(Int(clamping: maxBytes)))
        }
        return response.body
    }

    public func downloadFile(
        fileID: String,
        range: String? = nil,
        ifNoneMatch: String? = nil
    ) async throws -> KimiHTTPResponse {
        var headers: [String: String] = [:]
        if let range = Self.nonBlank(range) { headers["Range"] = range }
        if let ifNoneMatch = Self.nonBlank(ifNoneMatch) { headers["If-None-Match"] = ifNoneMatch }
        return try await httpClient.raw(
            "/api/v1/files/\(Self.encodePathSegment(fileID))",
            headers: headers,
            allowedStatuses: [200, 206, 304]
        )
    }

    public func downloadWorkspaceFile(
        sessionID: String,
        relPath: String,
        range: String? = nil,
        ifNoneMatch: String? = nil
    ) async throws -> KimiHTTPResponse {
        let scope = Self.splitSessionScope(sessionID)
        let trimmed = relPath.drop(while: { $0 == "/" })
        let encodedRelPath = trimmed
            .split(separator: "/", omittingEmptySubsequences: false)
            .map { Self.encodePathSegment(String($0)) }
            .joined(separator: "/")
        let path = "/api/v1/sessions/\(Self.encodePathSegment(scope.sessionID))/fs/\(encodedRelPath):download"
        var headers: [String: String] = [:]
        if let range = Self.nonBlank(range) { headers["Range"] = range }
        if let ifNoneMatch = Self.nonBlank(ifNoneMatch) { headers["If-None-Match"] = ifNoneMatch }
        return try await httpClient.raw(path, headers: headers, allowedStatuses: [200, 206, 304])
    }

    public func uploadPromptAttachment(
        fileURL: URL,
        name: String,
        mime: String,
        progress: (@Sendable (Int64, Int64) -> Void)? = nil
    ) async throws -> KimiUploadedFile {
        let boundary = "Feral-\(UUID().uuidString)"
        let safeName = (Self.nonBlank(name) ?? "file")
            .replacingOccurrences(of: "\"", with: "_")
            .replacingOccurrences(of: "\r", with: "_")
            .replacingOccurrences(of: "\n", with: "_")
        let mediaType = Self.nonBlank(mime) ?? "application/octet-stream"
        let contentType = "multipart/form-data; boundary=\(boundary)"
        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("kimi-upload-\(UUID().uuidString).multipart")

        guard FileManager.default.createFile(atPath: tempURL.path, contents: nil) else {
            throw KimiError(code: nil, message: "无法创建上传临时文件。", kind: .other)
        }
        // 无论如何都清理临时 multipart 文件（成功/失败/取消）
        defer { try? FileManager.default.removeItem(at: tempURL) }

        do {
            let output = try FileHandle(forWritingTo: tempURL)
            defer { try? output.close() }
            let header = "--\(boundary)\r\n"
                + "Content-Disposition: form-data; name=\"file\"; filename=\"\(safeName)\"\r\n"
                + "Content-Type: \(mediaType)\r\n\r\n"
            try output.write(contentsOf: Data(header.utf8))

            let input = try FileHandle(forReadingFrom: fileURL)
            defer { try? input.close() }
            while let chunk = try input.read(upToCount: 256 * 1024), !chunk.isEmpty {
                try autoreleasepool {
                    try output.write(contentsOf: chunk)
                }
            }
            try output.write(contentsOf: Data("\r\n--\(boundary)--\r\n".utf8))
        } catch {
            throw KimiError(code: nil, message: "读取待上传文件失败：\(error.localizedDescription)", kind: .other)
        }

        return try await httpClient.envelope(
            KimiUploadedFile.self,
            "/api/v1/files",
            method: "POST",
            headers: ["Content-Type": contentType],
            fileURL: tempURL,
            uploadProgress: progress
        )
    }

    public func deleteUploadedFile(fileID: String) async {
        try? await httpClient.send(
            "/api/v1/files/\(Self.encodePathSegment(fileID))",
            method: "DELETE"
        )
    }

    // MARK: - 全局 AGENTS.md

    public func agentsMDFile() async throws -> (path: String, content: String, revision: String) {
        // 不用 /fs:home 回退：那是 OS $HOME 而非 Kimi home，写 AGENTS.md 会触发 40302。
        guard let homeDir = Self.nonBlank(meta?.homeDir) else {
            throw KimiError(
                code: nil,
                message: "无法获取服务端 Kimi home 目录，请重连或升级 Kimi Code",
                httpStatus: 0,
                kind: .unsupportedCapability
            )
        }
        let filePath = homeDir.hasSuffix("/") ? homeDir + "AGENTS.md" : homeDir + "/AGENTS.md"
        let response = try await httpClient.raw(
            "/api/v1/fs:content",
            query: [URLQueryItem(name: "path", value: filePath)],
            allowedStatuses: [200, 206, 404]
        )
        if response.statusCode == 404 {
            return (filePath, "", "missing")
        }
        guard let text = String(data: response.body, encoding: .utf8) else {
            throw KimiError(
                code: nil,
                message: "AGENTS.md 不是有效的 UTF-8 文本，无法在线编辑。",
                httpStatus: response.statusCode,
                kind: .invalidResponse
            )
        }
        return (filePath, text, Self.sha256Hex(response.body))
    }

    public func saveAgentsMD(
        path: String,
        content: String,
        expectedRevision: String
    ) async throws -> String {
        let queryItems = [
            URLQueryItem(name: "path", value: path),
            URLQueryItem(name: "revision", value: expectedRevision),
        ]
        do {
            let response = try await httpClient.raw(
                "/api/v1/fs:content",
                method: "PUT",
                query: queryItems,
                body: Data(content.utf8),
                contentType: "text/plain",
                allowedStatuses: [200, 412]
            )
            if response.statusCode == 412 {
                throw Self.fsContentChangedError(response.body)
            }
            if let obj = (try? JSONSerialization.jsonObject(with: response.body)) as? [String: Any],
               let code = obj["code"] as? Int, code != 0 {
                throw KimiError.fromHTTP(httpStatus: response.statusCode, body: response.body, endpoint: path)
            }
            if let obj = (try? JSONSerialization.jsonObject(with: response.body)) as? [String: Any],
               let dataObj = obj["data"] as? [String: Any],
               let revision = dataObj["revision"] as? String, !revision.isEmpty {
                return revision
            }
            return Self.sha256Hex(Data(content.utf8))
        } catch let error as KimiError where error.httpStatus == 412 || error.code == 41201 {
            if error.message == Self.fsContentChangedMessage { throw error }
            throw Self.fsContentChangedError(nil)
        }
    }

    private static let fsContentChangedMessage = "文件在电脑上已被修改，请重新加载后再保存"

    private nonisolated static func fsContentChangedError(_ body: Data?) -> KimiError {
        var code = 41_201
        if let body,
           let obj = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any],
           let intCode = obj["code"] as? Int {
            code = intCode
        }
        return KimiError(
            code: code,
            message: fsContentChangedMessage,
            httpStatus: 412,
            kind: .other
        )
    }

    private nonisolated static func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    // MARK: - file-history 与导出诊断包

    public func fileHistoryChanges(
        sessionID: String,
        turnNumber: Int
    ) async throws -> KimiFileHistoryChanges {
        let scope = Self.splitSessionScope(sessionID)
        return try await httpClient.envelope(
            KimiFileHistoryChanges.self,
            "/api/v1/sessions/\(Self.encodePathSegment(scope.sessionID))/file-history/changes",
            query: [URLQueryItem(name: "turn_number", value: String(turnNumber))]
        )
    }

    public func fileHistoryContent(
        sessionID: String,
        turnNumber: Int,
        path: String,
        phase: String = "end"
    ) async throws -> KimiFileHistoryContent {
        let scope = Self.splitSessionScope(sessionID)
        var queryItems = [
            URLQueryItem(name: "turn_number", value: String(turnNumber)),
            URLQueryItem(name: "path", value: path),
        ]
        if phase == "start" || phase == "end" {
            queryItems.append(URLQueryItem(name: "phase", value: phase))
        }
        return try await httpClient.envelope(
            KimiFileHistoryContent.self,
            "/api/v1/sessions/\(Self.encodePathSegment(scope.sessionID))/file-history/content",
            query: queryItems
        )
    }

    public func exportSessionArchive(sessionID: String, webLog: String = "") async throws -> Data {
        let scope = Self.splitSessionScope(sessionID)
        let path = "/api/v1/sessions/\(Self.encodePathSegment(scope.sessionID))/export"
        let response = try await httpClient.raw(
            path,
            method: "POST",
            body: Self.jsonData(["web_log": webLog, "desktop": false]),
            contentType: "application/json",
            timeout: 55,
            allowedStatuses: [200],
            expectErrorEnvelopeOn200: true
        )
        let bytes = response.body
        let hasPKMagic = bytes.count >= 4
            && bytes[bytes.startIndex] == 0x50
            && bytes[bytes.startIndex + 1] == 0x4B
            && bytes[bytes.startIndex + 2] == 0x03
            && bytes[bytes.startIndex + 3] == 0x04
        guard hasPKMagic else {
            throw KimiError(
                code: nil,
                message: "导出诊断包失败：服务端未返回有效的 ZIP 文件。",
                httpStatus: response.statusCode,
                kind: .invalidResponse
            )
        }
        return bytes
    }
}

private struct SearchItemsPayload: Decodable {
    var items: [KimiFileSearchHit]
    private enum CodingKeys: String, CodingKey { case items }
    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.items = c.decodeLossyArray(KimiFileSearchHit.self, forKey: .items)
    }
}

private struct BrowsePagePayload: Decodable {
    var path: String
    var parent: String?
    var entries: [KimiBrowseEntry]
    private enum CodingKeys: String, CodingKey {
        case path, parent, entries
    }
    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.path = c.decodeStrictString(forKey: .path) ?? ""
        self.parent = c.decodeStrictString(forKey: .parent)
        self.entries = c.decodeLossyArray(KimiBrowseEntry.self, forKey: .entries)
    }
}

private struct PathOnlyPayload: Decodable {
    var path: String
    private enum CodingKeys: String, CodingKey { case path }
    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.path = c.decodeStrictString(forKey: .path) ?? ""
    }
}
