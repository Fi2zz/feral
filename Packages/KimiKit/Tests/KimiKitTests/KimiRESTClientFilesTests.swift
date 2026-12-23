import CryptoKit
import Foundation
import Testing
@testable import KimiKit

final class UploadTempDirLock: @unchecked Sendable {
    static let shared = UploadTempDirLock()
    private let lock = NSLock()
    func acquire() { lock.lock() }
    func release() { lock.unlock() }
}

private final class ProgressRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var _entries: [(Int64, Int64)] = []
    var entries: [(Int64, Int64)] {
        lock.lock()
        defer { lock.unlock() }
        return _entries
    }
    func record(_ sent: Int64, _ total: Int64) {
        lock.lock()
        _entries.append((sent, total))
        lock.unlock()
    }
}

@Suite("K4 REST Files / Git / Transfer / AGENTS.md")
struct KimiRESTClientFilesTests {
    private func makeClient(
        version: String? = "2.11.0",
        capabilities: KimiCapabilities? = nil,
        homeDir: String? = "/Users/dev",
        transport: FakeKimiHTTPTransport
    ) -> KimiRESTClient {
        let http = KimiHTTPClient(endpoint: FakeKimiHTTP.directEndpoint, transport: transport)
        return KimiRESTClient(
            http: http,
            initialMeta: FakeKimiHTTP.meta(version: version, capabilities: capabilities, homeDir: homeDir)
        )
    }

    @Test("listFiles 单冒号 /fs:list、默认 body 与真实 wire basePath 锚点（会话 cwd）")
    func listFilesRules() async throws {
        let transport = FakeKimiHTTPTransport()
        await transport.setHandler { req in
            if req.method == "GET", req.url.path == "/api/v1/sessions/s1" {
                return FakeKimiHTTP.ok(FakeKimiHTTP.sessionJSON(id: "s1", cwd: "/abs"))
            }
            #expect(req.method == "POST")
            #expect(req.url.path == "/api/v1/sessions/s1/fs:list")
            let body = try #require(req.bodyDict)
            #expect(body["follow_gitignore"] as? Bool == true)
            #expect(body["include_git_status"] as? Bool == true)
            let target = body["path"] as? String
            if target == "." {
                return FakeKimiHTTP.ok([
                    "items": [
                        ["path": "a.swift", "name": "a.swift", "kind": "file", "size": 120],
                    ],
                    "truncated": false,
                ])
            }
            #expect(target == "/abs/dir")
            // 真实 KAP wire：item.path 相对会话 cwd（/abs），含子目录前缀 dir/
            return FakeKimiHTTP.ok([
                "items": [
                    ["path": "dir/src/a.swift", "name": "a.swift", "kind": "file", "size": 120],
                    ["path": "dir/sub", "name": "sub", "kind": "directory", "is_directory": true],
                ],
                "truncated": true,
            ])
        }
        let client = makeClient(transport: transport)
        let page = try await client.listFiles(sessionID: "s1", path: "/abs/dir")
        #expect(page.truncated)
        #expect(page.items.count == 2)
        #expect(page.items.last?.isDir == true)
        #expect(page.basePath == "/abs")
        var lastBody = try #require(await transport.lastRequest()?.bodyDict)
        #expect(lastBody["path"] as? String == "/abs/dir")
        #expect(page.absolutePath(for: "dir/src/a.swift") == "/abs/dir/src/a.swift")

        let defaultPage = try await client.listFiles(sessionID: "s1")
        lastBody = try #require(await transport.lastRequest()?.bodyDict)
        #expect(lastBody["path"] as? String == ".")
        #expect(defaultPage.basePath == "/abs")
        #expect(defaultPage.absolutePath(for: defaultPage.items[0].path) == "/abs/a.swift")
    }

    @Test("readFile 会话 fs:read 优先（length 上限 10MiB）")
    func readFilePrimary() async throws {
        let transport = FakeKimiHTTPTransport()
        await transport.setHandler { req in
            #expect(req.url.path == "/api/v1/sessions/s1/fs:read")
            let body = try #require(req.bodyDict)
            #expect(body["length"] as? Int == 10_485_760)
            #expect(body["offset"] as? Int == 4)
            return FakeKimiHTTP.ok([
                "path": "/abs/a.swift", "content": "let a = 1", "encoding": "utf-8",
                "size": 20, "truncated": false, "etag": "e1", "mime": "text/x-swift", "is_binary": false,
            ])
        }
        let client = makeClient(transport: transport)
        let r = try await client.readFile(sessionID: "s1", path: "/abs/a.swift", offset: 4, length: 100 * 1024 * 1024)
        #expect(r.content == "let a = 1")
        #expect(r.encoding == "utf-8")
    }

    @Test("readFile 超出会话 root（41304）回退 /fs:content 带 Range 与 Content-Range 截断")
    func readFileFallback() async throws {
        let transport = FakeKimiHTTPTransport()
        await transport.setHandler { req in
            if req.url.path == "/api/v1/sessions/s1/fs:read" {
                return FakeKimiHTTP.errEnvelope(41304, "path escapes session")
            }
            #expect(req.method == "GET")
            #expect(req.url.path == "/api/v1/fs:content")
            #expect(req.queryValue("path") == "/outside/big.txt")
            #expect(req.headerValue("Range") == "bytes=10-13")
            return KimiHTTPResponse(
                statusCode: 206,
                headers: [
                    "Content-Type": "text/plain; charset=utf-8",
                    "Content-Range": "bytes 10-13/100",
                    "ETag": "\"etag-9\"",
                ],
                body: Data("abcd".utf8)
            )
        }
        let client = makeClient(transport: transport)
        let r = try await client.readFile(sessionID: "s1", path: "/outside/big.txt", offset: 10, length: 4)
        #expect(r.content == "abcd")
        #expect(r.encoding == "utf-8")
        #expect(r.isBinary == false)
        #expect(r.size == 100)
        #expect(r.truncated == true)
    }

    @Test("searchFiles fsQuery 门、session/workspace 路由与 follow_gitignore=true")
    func searchFilesRules() async throws {
        let tNoFlag = FakeKimiHTTPTransport()
        let cNoFlag = makeClient(capabilities: KimiCapabilities(fsQuery: false), transport: tNoFlag)
        let gateErr = await captureK4Error {
            try await cNoFlag.searchFiles(sessionID: "s1", workspace: nil, query: "foo")
        }
        #expect((gateErr as? KimiError)?.kind == .unsupportedCapability)
        #expect(await tNoFlag.requests().isEmpty)

        let transport = FakeKimiHTTPTransport()
        await transport.setHandler { req in
            #expect(req.method == "POST")
            let body = try #require(req.bodyDict)
            #expect(body["follow_gitignore"] as? Bool == true)
            #expect(body["stream"] == nil) // fs:search 没有 stream 参数
            #expect(body["show_hidden"] == nil) // fs:search 没有 show_hidden
            if req.url.path == "/api/v1/sessions/s1/fs:search" {
                #expect(body["workspace"] == nil)
            } else {
                #expect(req.url.path == "/api/v1/workspace/fs:search")
                #expect(body["workspace"] as? String == "/proj")
            }
            return FakeKimiHTTP.ok([
                "items": [[
                    "path": "/proj/a.swift", "name": "a.swift", "kind": "file",
                    "score": 0.9, "match_positions": [0, 2],
                ]],
                "truncated": false,
            ])
        }
        let caps = KimiCapabilities(fsQuery: true)
        let client = makeClient(capabilities: caps, transport: transport)
        let sHits = try await client.searchFiles(sessionID: "s1", workspace: nil, query: "foo")
        #expect(sHits.first?.path == "/proj/a.swift")
        #expect(sHits.first?.matchPositions == [0, 2])
        let wHits = try await client.searchFiles(sessionID: nil, workspace: "/proj", query: "bar")
        #expect(wHits.count == 1)
    }

    @Test("suggestFiles stream=false、follow_gitignore=true、workspace 解析与回退 fs:search")
    func suggestFilesRules() async throws {
        let transport = FakeKimiHTTPTransport()
        await transport.setHandler { req in
            if req.url.path == "/api/v1/sessions/s1" {
                return FakeKimiHTTP.ok(FakeKimiHTTP.sessionJSON(id: "s1", workspaceId: "wd_9", cwd: "/proj"))
            }
            if req.url.path == "/api/v1/workspaces" {
                return FakeKimiHTTP.ok([
                    "items": [
                        ["id": "wd_9", "root": "/proj", "kind": "managed"],
                        ["id": "wd_fail", "root": "/fail-root", "kind": "managed"],
                    ],
                ])
            }
            if req.url.path == "/api/v1/workspace/fs:suggest" {
                let body = try #require(req.bodyDict)
                #expect(body["stream"] as? Bool == false)
                #expect(body["follow_gitignore"] as? Bool == true)
                #expect(body["show_hidden"] as? Bool == false)
                if body["workspace"] as? String == "wd_fail" {
                    return FakeKimiHTTP.routeNotFound(method: "POST", route: req.url.path)
                }
                return FakeKimiHTTP.ok([
                    "items": [["path": "a.swift", "name": "a.swift", "kind": "file", "score": 1.0, "match_positions": []]],
                    "truncated": false,
                ])
            }
            if req.url.path == "/api/v1/workspace/fs:search" {
                return FakeKimiHTTP.ok([
                    "items": [["path": "fallback.swift", "name": "fallback.swift", "kind": "file", "score": 1.0, "match_positions": []]],
                    "truncated": false,
                ])
            }
            return FakeKimiHTTP.routeNotFound(route: req.url.path)
        }
        let caps = KimiCapabilities(fsQuery: true)
        let client = makeClient(capabilities: caps, transport: transport)
        _ = try await client.suggestFiles(workspace: "/proj", query: "a")
        // sessionID -> 解析 workspace_id 走 /workspace/fs:suggest
        let sidHits = try await client.suggestFiles(sessionID: "s1", workspace: nil, query: "a")
        #expect(sidHits.first?.name == "a.swift")
        #expect(sidHits.first?.path == "/proj/a.swift")

        // suggest endpointUnavailable -> 回退 fs:search（workspace_id 解析 root 后拼成绝对路径）
        let fallbackHits = try await client.suggestFiles(workspace: "wd_fail", query: "a")
        #expect(fallbackHits.first?.path == "/fail-root/fallback.swift")
    }

    @Test("grepFiles / gitStatus / fileDiff / fileStat / fileSize 单冒号与错误码")
    func grepGitDiffStat() async throws {
        let transport = FakeKimiHTTPTransport()
        await transport.setHandler { req in
            let body = req.bodyDict ?? [:]
            switch req.url.path {
            case "/api/v1/sessions/s1/fs:grep":
                #expect(body["max_files"] as? Int == 200)
                #expect(body["max_matches_per_file"] as? Int == 50)
                #expect(body["follow_gitignore"] as? Bool == true)
                #expect(body["max_total_matches"] as? Int == 800)
                return FakeKimiHTTP.ok([
                    "files": [["path": "a.swift", "matches": [["line": 3, "col": 1, "text": "foo", "before": [], "after": []]]]],
                    "files_scanned": 12, "truncated": false, "elapsed_ms": 34,
                ])
            case "/api/v1/sessions/s1/fs:git_status":
                #expect(body["include_pull_request"] as? Bool == true)
                #expect(body["include_untracked"] as? Bool == true)
                #expect(body["root"] as? String == "/repo/sub" || body["root"] as? String == "/nongit")
                if body["root"] as? String == "/nongit" {
                    return FakeKimiHTTP.errEnvelope(40908, "not a git repo")
                }
                return FakeKimiHTTP.ok([
                    "branch": "main", "ahead": 1, "behind": 0, "entries": ["a.swift": "modified"],
                    "additions": 3, "deletions": 1, "pullRequest": ["number": 7, "state": "open", "url": "https://pr"],
                ])
            case "/api/v1/sessions/s1/fs:diff":
                #expect(body["path"] as? String == "a.swift")
                return FakeKimiHTTP.ok(["path": "a.swift", "diff": "--- a/a.swift\n", "truncated": false])
            case "/api/v1/sessions/s1/fs:stat":
                if body["path"] as? String == "missing.swift" {
                    return FakeKimiHTTP.errEnvelope(40409, "path not found")
                }
                return FakeKimiHTTP.ok([
                    "path": body["path"] as? String ?? "", "name": "a.swift", "kind": "file", "size": 4096,
                ])
            default:
                return FakeKimiHTTP.routeNotFound(route: req.url.path)
            }
        }
        let client = makeClient(transport: transport)
        let grep = try await client.grepFiles(
            sessionID: "s1", pattern: "foo", maxTotalMatches: 800
        )
        #expect(grep.filesScanned == 12)
        #expect(grep.files.first?.matches.first?.text == "foo")

        let git = try await client.gitStatus(sessionID: "s1", root: "/repo/sub")
        #expect(git.branch == "main")
        #expect(git.pullRequest?.number == 7)
        let ngErr = await captureK4Error { try await client.gitStatus(sessionID: "s1", root: "/nongit") }
        #expect((ngErr as? KimiError)?.code == 40908)

        let diff = try await client.fileDiff(sessionID: "s1", path: "a.swift")
        #expect(diff.diff.contains("---"))

        let stat = try await client.fileStat(sessionID: "s1", path: "a.swift")
        #expect(stat?.size == 4096)
        #expect(try await client.fileStat(sessionID: "s1", path: "missing.swift") == nil)
        #expect(try await client.fileSize(sessionID: "s1", path: "missing.swift") == nil)
        #expect(try await client.fileSize(sessionID: "s1", path: "a.swift") == 4096)
    }

    @Test("browseDirectories GET /fs:browse、createDirectory POST /fs:mkdir、mkdirInSession 全单冒号")
    func browseAndMkdirSingleColon() async throws {
        let transport = FakeKimiHTTPTransport()
        await transport.setHandler { req in
            #expect(req.percentEncodedPathOnly.contains("%3A") == false)
            #expect(req.percentEncodedPathOnly.contains("::") == false)
            switch req.url.path {
            case "/api/v1/fs:browse":
                #expect(req.method == "GET")
                #expect(req.queryValue("path") == "/Users")
                return FakeKimiHTTP.ok([
                    "path": "/Users",
                    "parent": "/Users",
                    "entries": [["name": "dev", "path": "/Users/dev", "is_dir": true]],
                ])
            case "/api/v1/fs:mkdir":
                #expect(req.method == "POST")
                if req.bodyDict?["path"] as? String == "/no-parent/child" {
                    return FakeKimiHTTP.errEnvelope(40409, "parent missing")
                }
                #expect(req.bodyDict?["path"] as? String == "/Users/newdir")
                return FakeKimiHTTP.ok(["path": "/Users/newdir"])
            case "/api/v1/sessions/s1/fs:mkdir":
                #expect(req.bodyDict?["recursive"] as? Bool == true)
                #expect(req.bodyDict?["path"] as? String == "a/b")
                return FakeKimiHTTP.ok(["path": "a/b", "name": "b", "kind": "directory"])
            default:
                return FakeKimiHTTP.routeNotFound(route: req.url.path)
            }
        }
        let client = makeClient(transport: transport)
        let browse = try await client.browseDirectories(path: "/Users")
        #expect(browse.path == "/Users")
        #expect(browse.parent == nil) // parent == path 时归一为 nil
        #expect(browse.entries.first?.path == "/Users/dev")
        #expect(browse.entries.first?.isDir == true)

        let created = try await client.createDirectory(path: "/Users/newdir")
        #expect(created == "/Users/newdir")
        let mkdirErr = await captureK4Error { try await client.createDirectory(path: "/no-parent/child") }
        #expect((mkdirErr as? KimiError)?.code == 40409)

        let inSession = try await client.mkdirInSession(sessionID: "s1", path: "a/b", recursive: true)
        #expect(inSession.isDir)
    }

    @Test("downloadMedia 404 回退 /files、maxBytes 截断与 Range 头")
    func downloadMediaRules() async throws {
        let transport = FakeKimiHTTPTransport()
        await transport.setHandler { req in
            if req.url.path == "/api/v1/sessions/s1/media/staged-f" {
                return FakeKimiHTTP.errEnvelope(40407, "not in session media")
            }
            if req.url.path == "/api/v1/files/staged-f" {
                return KimiHTTPResponse(
                    statusCode: 200,
                    headers: ["Content-Type": "application/octet-stream"],
                    body: Data((0..<5000).map { UInt8($0 % 251) })
                )
            }
            #expect(req.url.path == "/api/v1/sessions/s1/media/m1")
            #expect(req.headerValue("Range") == "bytes=0-99")
            // 服务端忽略 Range 返回 200 全量（这里 300 字节）-> 客户端仍截断到 100
            return KimiHTTPResponse(
                statusCode: 200,
                headers: ["Content-Type": "image/png"],
                body: Data((0..<300).map { _ in UInt8(7) })
            )
        }
        let client = makeClient(transport: transport)
        let d1 = try await client.downloadMedia(sessionID: "s1", fileID: "m1", maxBytes: 100)
        #expect(d1.count == 100)
        let fallback = try await client.downloadMedia(sessionID: "s1", fileID: "staged-f", maxBytes: 1000)
        #expect(fallback.count == 1000)
        let paths = await transport.requests().map(\.url.path)
        #expect(paths.contains("/api/v1/files/staged-f"))
    }

    @Test("downloadFile / downloadWorkspaceFile 支持 206/304/Range，.json 含 code 不误判错误信封")
    func downloadFileAndWorkspace() async throws {
        let transport = FakeKimiHTTPTransport()
        await transport.setHandler { req in
            #expect(req.percentEncodedPathOnly.contains("::") == false)
            #expect(req.percentEncodedPathOnly.contains("%3A") == false)
            if req.headerValue("If-None-Match") == "\"etag-1\"" {
                return KimiHTTPResponse(statusCode: 304, headers: ["ETag": "\"etag-1\""], body: Data())
            }
            if req.url.path == "/api/v1/files/json-f" {
                return KimiHTTPResponse(
                    statusCode: 200,
                    headers: ["Content-Type": "application/json"],
                    body: Data("{\"code\":50001,\"msg\":\"business value\",\"data\":{}}".utf8)
                )
            }
            return KimiHTTPResponse(
                statusCode: 206,
                headers: [
                    "Content-Type": "text/plain",
                    "Content-Disposition": "attachment; filename=\"a.txt\"",
                    "ETag": "\"etag-2\"",
                ],
                body: Data("partial".utf8)
            )
        }
        let client = makeClient(transport: transport)
        let r = try await client.downloadFile(fileID: "f1", range: "bytes=0-6")
        #expect(r.statusCode == 206)
        #expect(r.value(forHeader: "content-type") == "text/plain")
        #expect(r.body == Data("partial".utf8))

        let notModified = try await client.downloadFile(fileID: "f1", ifNoneMatch: "\"etag-1\"")
        #expect(notModified.statusCode == 304)

        let jsonResp = try await client.downloadFile(fileID: "json-f")
        #expect(jsonResp.statusCode == 200)
        #expect(String(data: jsonResp.body, encoding: .utf8)?.contains("business value") == true)

        let ws = try await client.downloadWorkspaceFile(
            sessionID: "s1", relPath: "docs/设计 稿.txt", range: "bytes=0-6"
        )
        #expect(ws.statusCode == 206)
        #expect(await transport.lastRequest()?.headerValue("Range") == "bytes=0-6")
        #expect(await transport.lastRequest()?.url.path == "/api/v1/sessions/s1/fs/docs/设计 稿.txt:download")
        #expect(await transport.lastRequest()?.percentEncodedPathOnly.hasSuffix(":download") == true)
        #expect(await transport.lastRequest()?.percentEncodedPathOnly.contains("docs/") == true)
        #expect(await transport.lastRequest()?.percentEncodedPathOnly.contains("%20") == true)
    }

    @Test("uploadPromptAttachment 临时 multipart 文件流上传、progress、完成与失败均删临时文件")
    func uploadAttachmentStreaming() async throws {
        UploadTempDirLock.shared.acquire()
        defer { UploadTempDirLock.shared.release() }
        let fileBytes = Data((0..<(128 * 1024)).map { UInt8($0 % 256) })
        let sourceURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("k4-upload-src-\(UUID().uuidString).txt")
        try fileBytes.write(to: sourceURL)
        defer { try? FileManager.default.removeItem(at: sourceURL) }

        let recorder = ProgressRecorder()
        let failUploadBox = FailFlagBox(false)

        let transport = FakeKimiHTTPTransport()
        await transport.setHandler { req in
            #expect(req.url.path == "/api/v1/files")
            #expect(req.method == "POST")
            let multipartURL = try #require(req.fileURL)
            #expect(req.headerValue("Content-Type")?.hasPrefix("multipart/form-data; boundary=") == true)
            let multipartData = try Data(contentsOf: multipartURL)
            let headerText = String(decoding: multipartData.prefix(400), as: UTF8.self)
            #expect(headerText.contains("name=\"file\"; filename=\"report.txt\""))
            #expect(headerText.contains("Content-Type: text/plain"))
            #expect(multipartData.count > fileBytes.count)

            req.uploadProgress?(Int64(fileBytes.count), Int64(fileBytes.count))

            if await failUploadBox.value {
                return FakeKimiHTTP.errEnvelope(41301, "file too large")
            }
            return FakeKimiHTTP.ok([
                "id": "up-1",
                "name": "report.txt",
                "media_type": "text/plain",
                "size": fileBytes.count,
                "created_at": "2026-12-24T00:00:00Z",
                "expires_at": "2026-12-25T00:00:00Z",
            ])
        }

        let client = makeClient(transport: transport)
        let uploaded = try await client.uploadPromptAttachment(
            fileURL: sourceURL, name: "report.txt", mime: "text/plain",
            progress: { sent, total in recorder.record(sent, total) }
        )
        #expect(uploaded.id == "up-1")
        #expect(uploaded.fileID == "up-1")
        #expect(uploaded.mediaType == "text/plain")
        #expect(uploaded.size == Int64(fileBytes.count))
        #expect(uploaded.expiresAt != nil)
        #expect(recorder.entries.contains { $0.0 == Int64(fileBytes.count) && $0.1 == Int64(fileBytes.count) })

        let firstMultipartURL = try #require(await transport.lastRequest()?.fileURL)
        #expect(FileManager.default.fileExists(atPath: firstMultipartURL.path) == false)

        // 失败（41301）同样删除临时 multipart 文件
        await failUploadBox.set(true)
        let err = await captureK4Error {
            try await client.uploadPromptAttachment(fileURL: sourceURL, name: "report.txt", mime: "text/plain")
        }
        #expect((err as? KimiError)?.kind == .uploadTooLarge)
        let secondMultipartURL = try #require(await transport.lastRequest()?.fileURL)
        #expect(FileManager.default.fileExists(atPath: secondMultipartURL.path) == false)

        // deleteUploadedFile best-effort 不抛
        await transport.setHandler { req in
            #expect(req.method == "DELETE")
            #expect(req.url.path == "/api/v1/files/up-1")
            throw URLError(.notConnectedToInternet)
        }
        await client.deleteUploadedFile(fileID: "up-1")
    }

    @Test("agentsMDFile 读字节 SHA-256 revision；meta.homeDir 缺失抛 unsupportedCapability 不回退 /fs:home")
    func agentsMDRead() async throws {
        let text = "全局规则：使用中文回复\n"
        let bytes = Data(text.utf8)
        let expectedHash = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()

        let transport = FakeKimiHTTPTransport()
        await transport.setHandler { req in
            #expect(req.url.path != "/api/v1/fs:home")
            #expect(req.url.path == "/api/v1/fs:content")
            #expect(req.queryValue("path") == "/Users/dev/AGENTS.md")
            return KimiHTTPResponse(statusCode: 200, headers: ["Content-Type": "text/plain"], body: bytes)
        }
        let client = makeClient(homeDir: "/Users/dev", transport: transport)
        let r = try await client.agentsMDFile()
        #expect(r.path == "/Users/dev/AGENTS.md")
        #expect(r.content == text)
        #expect(r.revision == expectedHash)
        #expect(r.revision.count == 64)
        #expect(r.revision == r.revision.lowercased())

        // homeDir 缺失直接抛 unsupportedCapability，不请求 /fs:home（OS $HOME 会触发 40302）
        let noHomeTransport = FakeKimiHTTPTransport()
        let noHomeClient = makeClient(homeDir: nil, transport: noHomeTransport)
        let err = await captureK4Error { try await noHomeClient.agentsMDFile() }
        #expect((err as? KimiError)?.kind == .unsupportedCapability)
        #expect((err as? KimiError)?.message == "无法获取服务端 Kimi home 目录，请重连或升级 Kimi Code")
        #expect(await noHomeTransport.requests().isEmpty)

        // 404 返回 missing revision 分支
        let missingTransport = FakeKimiHTTPTransport()
        await missingTransport.setHandler { _ in
            KimiHTTPResponse(statusCode: 404, headers: [:], body: Data())
        }
        let missingClient = makeClient(homeDir: "/Users/dev", transport: missingTransport)
        let missing = try await missingClient.agentsMDFile()
        #expect(missing.path == "/Users/dev/AGENTS.md")
        #expect(missing.content == "")
        #expect(missing.revision == "missing")
    }

    @Test("saveAgentsMD PUT text/plain + revision query，412 抛明确中文冲突提示")
    func agentsMDSave() async throws {
        let expectedRevision = String(repeating: "a", count: 64)
        let transport = FakeKimiHTTPTransport()
        await transport.setHandler { req in
            #expect(req.method == "PUT")
            #expect(req.url.path == "/api/v1/fs:content")
            #expect(req.headerValue("Content-Type") == "text/plain")
            #expect(req.queryValue("path") == "/Users/dev/AGENTS.md")
            #expect(req.queryValue("revision") == expectedRevision)
            if req.body == Data("冲突".utf8) {
                return FakeKimiHTTP.errEnvelope(41201, "File content changed", httpStatus: 412)
            }
            #expect(req.body == Data("新内容".utf8))
            return FakeKimiHTTP.ok(["revision": String(repeating: "b", count: 64)])
        }
        let client = makeClient(transport: transport)
        let newRev = try await client.saveAgentsMD(
            path: "/Users/dev/AGENTS.md", content: "新内容", expectedRevision: expectedRevision
        )
        #expect(newRev == String(repeating: "b", count: 64))

        let conflict = await captureK4Error {
            try await client.saveAgentsMD(
                path: "/Users/dev/AGENTS.md", content: "冲突", expectedRevision: expectedRevision
            )
        }
        #expect((conflict as? KimiError)?.httpStatus == 412 || (conflict as? KimiError)?.code == 41201)
        #expect(conflict?.localizedDescription.contains("文件在电脑上已被修改，请重新加载后再保存") == true)
    }

    @Test("fileHistoryChanges / fileHistoryContent / exportSessionArchive（PK 魔数与错误信封识别）")
    func fileHistoryAndExport() async throws {
        let transport = FakeKimiHTTPTransport()
        await transport.setHandler { req in
            switch req.url.path {
            case "/api/v1/sessions/s1/file-history/changes":
                #expect(req.queryValue("turn_number") == "3")
                return FakeKimiHTTP.ok([
                    "changes": [["path": "a.swift", "status": "modified", "additions": 2, "deletions": 1]],
                    "recorded": true,
                ])
            case "/api/v1/sessions/s1/file-history/content":
                #expect(req.queryValue("phase") == "start")
                return FakeKimiHTTP.ok([
                    "content": ["version": 1, "content": "let x = 1"],
                ])
            case "/api/v1/sessions/s1/export":
                if req.bodyDict?["web_log"] as? String == "bad" {
                    // 200 严格错误信封
                    return FakeKimiHTTP.json([
                        "code": 50001, "msg": "打包失败", "data": NSNull(), "request_id": "req-z",
                    ], status: 200)
                }
                if req.bodyDict?["web_log"] as? String == "notzip" {
                    return KimiHTTPResponse(
                        statusCode: 200,
                        headers: ["Content-Type": "text/html"],
                        body: Data("<html>not zip</html>".utf8)
                    )
                }
                var zip = Data([0x50, 0x4B, 0x03, 0x04])
                zip.append(Data("zip-payload".utf8))
                return KimiHTTPResponse(
                    statusCode: 200, headers: ["Content-Type": "application/zip"], body: zip
                )
            default:
                return FakeKimiHTTP.routeNotFound(route: req.url.path)
            }
        }
        let client = makeClient(transport: transport)
        let changes = try await client.fileHistoryChanges(sessionID: "s1", turnNumber: 3)
        #expect(changes.recorded && changes.changes.count == 1)
        let content = try await client.fileHistoryContent(
            sessionID: "s1", turnNumber: 3, path: "a.swift", phase: "start"
        )
        #expect(content.exists && content.content == "let x = 1")

        let zip = try await client.exportSessionArchive(sessionID: "s1")
        #expect(zip.prefix(4) == Data([0x50, 0x4B, 0x03, 0x04]))

        let envErr = await captureK4Error {
            try await client.exportSessionArchive(sessionID: "s1", webLog: "bad")
        }
        #expect((envErr as? KimiError)?.code == 50001)

        let notZipErr = await captureK4Error {
            try await client.exportSessionArchive(sessionID: "s1", webLog: "notzip")
        }
        #expect((notZipErr as? KimiError)?.kind == .invalidResponse)
    }
}

private actor FailFlagBox {
    private var flag: Bool
    init(_ initial: Bool) { self.flag = initial }
    var value: Bool { flag }
    func set(_ v: Bool) { flag = v }
}
