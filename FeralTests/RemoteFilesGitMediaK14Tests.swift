import Foundation
import KimiKit
import MarkdownUI
import Testing
import UIKit

@testable import Feral

// MARK: - 纯逻辑：文件、导出、Git、Viewer

@Suite("K14 文件导出与 Git 纯逻辑")
struct RemoteFilesGitMediaK14PureTests {
    @Test("RemoteFileEntry 解码兼容可选 gitStatus 与默认构造")
    func fileEntryGitStatusCompat() throws {
        let old = try JSONDecoder().decode(
            RemoteFileEntry.self,
            from: Data(#"{"path":"a.swift","type":"file"}"#.utf8)
        )
        #expect(old.gitStatus == nil)
        let new = try JSONDecoder().decode(
            RemoteFileEntry.self,
            from: Data(#"{"path":"a.swift","type":"file","git_status":"modified"}"#.utf8)
        )
        #expect(new.gitStatus == "modified")
        let manual = RemoteFileEntry(path: "b", type: "directory", gitStatus: "untracked")
        #expect(manual.gitStatus == "untracked")
        #expect(manual.isDirectory)
    }

    @Test("外部临时路径策略：/tmp 放行，/etc 拒绝；相对路径补会话目录")
    func externalPathPolicy() {
        #expect(RemoteFileTree.isTemporaryExternalPath("/tmp/x.png"))
        #expect(RemoteFileTree.isTemporaryExternalPath("/private/tmp/x.png"))
        #expect(RemoteFileTree.isTemporaryExternalPath("/var/folders/aa/T/x.png"))
        #expect(RemoteFileTree.isTemporaryExternalPath("/private/var/folders/aa/T/x.png"))
        #expect(!RemoteFileTree.isTemporaryExternalPath("/etc/hosts"))
        #expect(!RemoteFileTree.isTemporaryExternalPath("/repo/a.swift"))

        #expect(RemoteFileTree.isWithinRoot("/repo/a.swift", root: "/repo"))
        #expect(RemoteFileTree.isWithinRoot("/repo", root: "/repo"))
        #expect(!RemoteFileTree.isWithinRoot("/repository/a.swift", root: "/repo"))
        #expect(!RemoteFileTree.isWithinRoot("/repo/../etc/hosts", root: "/repo"))

        #expect(
            RemoteSessionView.resolvedReadPath(
                "docs/a.md", directory: "/repo", provider: .kimiCode
            ) == "/repo/docs/a.md"
        )
        #expect(
            RemoteSessionView.resolvedReadPath(
                "/tmp/x.png", directory: "/repo", provider: .kimiCode
            ) == "/tmp/x.png"
        )
        #expect(
            RemoteSessionView.resolvedReadPath(
                "docs/a.md", directory: "/repo", provider: .opencode
            ) == "docs/a.md"
        )
    }

    @Test("文件名清洗防路径穿越并保留扩展名；导出文件名带标题与后缀")
    func filenameSanitization() {
        #expect(RemoteKimiExport.safeAttachmentFilename("../../etc/passwd") == "passwd")
        #expect(RemoteKimiExport.safeAttachmentFilename("../a/b/report.pdf") == "report.pdf")
        #expect(RemoteKimiExport.safeAttachmentFilename("dir\\evil.txt") == "evil.txt")
        #expect(RemoteKimiExport.safeAttachmentFilename("") == "附件")
        #expect(RemoteKimiExport.safeAttachmentFilename("..") == "附件")
        #expect(RemoteKimiExport.safeAttachmentFilename("/") == "附件")

        let title = RemoteKimiExport.sanitizedFilename("  A/B:C*?  ")
        #expect(!title.contains("/"))
        #expect(!title.contains(":"))
        #expect(!title.isEmpty)
        #expect(RemoteKimiExport.sanitizedFilename("../../") == "会话")
        #expect(RemoteKimiExport.sanitizedFilename("   ") == "会话")

        let md = RemoteKimiExport.markdownFileName(
            title: "发布 1.0/预览", sessionID: "session-abcdef123",
            date: Date(timeIntervalSince1970: 0)
        )
        #expect(md.hasSuffix(".md"))
        #expect(md.contains("发布 1.0_预览"))
        #expect(!md.contains("/"))

        let zip = RemoteKimiExport.diagnosticZipFileName(
            title: "发布 1.0/预览", sessionID: "session-abcdef123"
        )
        #expect(zip.hasSuffix(".zip"))
        #expect(zip.contains("发布 1.0_预览"))
        #expect(!zip.contains("/"))
    }

    @Test("诊断包响应校验：ZIP 通过、JSON 错误信封与非 ZIP 抛错；过期错误映射")
    func diagnosticZipValidation() throws {
        let zip = Data([0x50, 0x4B, 0x03, 0x04, 1, 2, 3])
        #expect(RemoteKimiExport.isZip(zip))
        #expect(!RemoteKimiExport.isZip(Data([0x50, 0x4B, 0x03])))
        #expect(try RemoteKimiExport.validateDiagnosticResponse(
            status: 200, contentType: "application/zip", body: zip
        ) == zip)

        do {
            _ = try RemoteKimiExport.validateDiagnosticResponse(
                status: 200, contentType: "application/json",
                body: Data(#"{"code":40901,"msg":"忙"}"#.utf8)
            )
            Issue.record("JSON 错误信封应抛错")
        } catch let error as KimiError {
            #expect(error.code == 40901)
            #expect(error.message.contains("忙"))
        }

        do {
            _ = try RemoteKimiExport.validateDiagnosticResponse(
                status: 200, contentType: "application/json",
                body: Data(#"{"code":0,"data":{}}"#.utf8)
            )
            Issue.record("非 ZIP 应抛错")
        } catch let error as KimiError {
            #expect(error.message.contains("导出失败"))
            #expect(error.message.contains("压缩包"))
        }

        do {
            _ = try RemoteKimiExport.validateDiagnosticResponse(
                status: 200, contentType: "text/html",
                body: Data("<html>not zip</html>".utf8)
            )
            Issue.record("非 ZIP 应抛错")
        } catch let error as KimiError {
            #expect(error.message.contains("压缩包"))
        }

        #expect(
            RemoteKimiExport.attachmentErrorMessage(
                KimiError(code: 41003, message: "gone")
            ) == "文件已过期或已被清理"
        )
        #expect(
            RemoteKimiExport.attachmentErrorMessage(
                RemoteError("x", code: 40407)
            ) == "文件已过期或已被清理"
        )
        #expect(RemoteKimiExport.isExpiredAttachmentError(
            KimiError(code: 41003, message: "gone")
        ))
        #expect(RemoteKimiExport.isExpiredAttachmentError(
            RemoteError("x", code: 40407)
        ))
        #expect(!RemoteKimiExport.isExpiredAttachmentError(
            KimiError(code: 500, message: "x")
        ))
    }

    @Test("Markdown 导出写 .md 临时文件含标题与正文；诊断包写 .zip")
    func exportTempFiles() throws {
        let md = try RemoteKimiExport.writeMarkdownExport(
            "# 标题\n\n## 你\n\n你好", title: "测试/会话", sessionID: "s-abcd1234",
            date: Date(timeIntervalSince1970: 0)
        )
        defer { try? FileManager.default.removeItem(at: md.deletingLastPathComponent()) }
        #expect(md.pathExtension == "md")
        #expect(md.lastPathComponent.contains("测试_会话"))
        let text = try String(contentsOf: md, encoding: .utf8)
        #expect(text.contains("# 标题"))
        #expect(text.contains("你好"))
        #expect(!RemoteKimiExport.isZip(try Data(contentsOf: md)))

        let zipData = Data([0x50, 0x4B, 0x03, 0x04, 9])
        let zip = try RemoteKimiExport.writeDiagnosticZip(
            zipData, title: "测试/会话", sessionID: "s-abcd1234"
        )
        defer { try? FileManager.default.removeItem(at: zip.deletingLastPathComponent()) }
        #expect(zip.pathExtension == "zip")
        #expect(zip.lastPathComponent.contains("测试_会话"))
        #expect(try Data(contentsOf: zip) == zipData)
    }

    @Test("Git 状态排序、徽章、PR 中文状态与错误识别")
    func gitPresentation() {
        let sorted = RemoteGitPresentation.sortEntries([
            "z.swift": "modified",
            "a.swift": "added",
            "conflict.swift": "conflicted",
            "u.txt": "untracked",
            "d.txt": "deleted",
            "old.swift": "renamed",
        ])
        #expect(sorted.first?.path == "conflict.swift")
        #expect(sorted.first?.status == "conflicted")
        #expect(sorted.dropFirst().map(\.path) == ["a.swift", "d.txt", "old.swift", "u.txt", "z.swift"])
        #expect(RemoteGitPresentation.badgeText("modified") == "M")
        #expect(RemoteGitPresentation.badgeKind("modified") == .modified)
        #expect(RemoteGitPresentation.badgeText("added") == "A")
        #expect(RemoteGitPresentation.badgeKind("added") == .added)
        #expect(RemoteGitPresentation.badgeText("deleted") == "D")
        #expect(RemoteGitPresentation.badgeKind("deleted") == .deleted)
        #expect(RemoteGitPresentation.badgeText("renamed") == "R")
        #expect(RemoteGitPresentation.badgeKind("renamed") == .renamed)
        #expect(RemoteGitPresentation.badgeText("untracked") == "??")
        #expect(RemoteGitPresentation.badgeKind("untracked") == .untracked)
        #expect(RemoteGitPresentation.badgeText("conflicted") == "!")
        #expect(RemoteGitPresentation.badgeKind("conflicted") == .conflicted)
        #expect(RemoteGitPresentation.isConflicted(status: "!"))
        #expect(RemoteGitPresentation.pullRequestStateLabel("open") == "开放")
        #expect(RemoteGitPresentation.pullRequestStateLabel("draft") == "草稿")
        #expect(RemoteGitPresentation.pullRequestStateLabel("merged") == "已合并")
        #expect(RemoteGitPresentation.pullRequestStateLabel("closed") == "已关闭")
        #expect(RemoteGitPresentation.isNotGitRepo(KimiError(code: 40908, message: "not git")))
        #expect(RemoteGitPresentation.isNotGitRepo(RemoteError("not git", code: 40908)))
        #expect(!RemoteGitPresentation.isNotGitRepo(KimiError(code: 40901, message: "busy")))
        #expect(
            RemoteGitPresentation.grepErrorMessage(KimiError(message: "FS_GREP_TIMEOUT"))
                == "搜索超时，请尝试缩小目录或加 glob 过滤"
        )
        #expect(RemoteGitPresentation.grepErrorMessage(KimiError(message: "other")) == nil)
    }

    @Test("fs:diff unified 文本用 KimiDiff.parseUnified 解析")
    func unifiedDiffParse() {
        let diff = """
        --- a/a.swift
        +++ b/a.swift
        @@ -1,2 +1,2 @@
         let a = 1
        -let b = 2
        +let b = 3
        """
        let lines = KimiDiff.parseUnified(diff)
        #expect(lines.contains { $0.kind == .add && $0.text == "let b = 3" })
        #expect(lines.contains { $0.kind == .delete && $0.text == "let b = 2" })
        #expect(lines.contains { $0.kind == .context && $0.text == "let a = 1" })
        #expect(RemoteDiffFolding.parse(text: diff).count == lines.count)
    }

    @Test("ViewerImage 由 RemoteImage 转换并保留远端引用")
    func viewerImageConversion() {
        let remote = RemoteImage(
            id: "img-1",
            remote: RemoteImageRef(
                sessionID: "s1", fileID: "f1", mime: "image/png", name: "a.png"
            )
        )
        let viewer = ViewerImage(remoteImage: remote, fallbackSessionID: "root")
        #expect(viewer.id == "img-1")
        #expect(viewer.localData == nil)
        #expect(viewer.remoteFileID == "f1")
        #expect(viewer.sessionID == "s1")
        #expect(viewer.filename == "a.png")

        let inline = RemoteImage(id: "img-2", data: Data([1, 2]), mime: "image/png", name: "b.png")
        let converted = ViewerImage(remoteImage: inline, fallbackSessionID: "root")
        #expect(converted.localData == Data([1, 2]))
        #expect(converted.sessionID == "root")
        #expect(converted.remoteFileID == nil)
        #expect(converted.filename == "b.png")
    }
}

// MARK: - Markdown 缓存与表格复制

@Suite("K14 Markdown 解析缓存与表格复制")
@MainActor
struct RemoteMarkdownCacheK14Tests {
    @Test("同一 key/source 只解析一次；source 变化重新解析；LRU 淘汰")
    func cacheBehavior() {
        var calls = 0
        let cache = RemoteMarkdownContentCache(maxEntries: 2) { source in
            calls += 1
            return MarkdownContent(source)
        }
        _ = cache.content(id: "t1", source: "a")
        _ = cache.content(id: "t1", source: "a")
        #expect(calls == 1)

        _ = cache.content(id: "t1", source: "b")
        #expect(calls == 2)

        _ = cache.content(id: "t2", source: "c")
        _ = cache.content(id: "t3", source: "d")
        #expect(cache.count == 2)
        _ = cache.content(id: "t1", source: "b")
        #expect(calls == 5)
    }

    @Test("Markdown 表格复制 payload 同时提供 markdown/html/纯文本")
    func tableCopyPayload() {
        let content = MarkdownContent("| A | B |\n| --- | --- |\n| 1 | 2 |")
        let payload = MarkdownTableCopy.payload(for: content)
        #expect(!payload.markdown.isEmpty)
        #expect(payload.markdown.contains("A"))
        #expect(payload.markdown.contains("B"))
        #expect(payload.markdown.contains("|"))
        #expect(payload.html.lowercased().contains("<table"))
        #expect(payload.html.contains("A"))
        #expect(payload.plainText.contains("A"))
        #expect(payload.plainText.contains("2"))
        #expect(payload.markdown == content.renderMarkdown())
        #expect(payload.html == content.renderHTML())
        #expect(payload.plainText == content.renderPlainText())
    }
}

// MARK: - 桥接：会话级 FS、Git/Grep、附件 fallback、导出、URL 元数据

private func k14Client() -> KimiClient {
    let auth = KimiAuthStore(
        http: TestKimiAuthHTTP(),
        credentials: TestKimiCredentialStore(testKimiCredential()),
        deviceID: "test-device"
    )
    return KimiClient(
        server: testKimiServer(),
        auth: auth,
        session: MockRemoteServer.session(),
        transport: FakeKimiTransport(),
        liveConfiguration: KimiLiveConfiguration(
            responseTimeout: 0.5, reconnectBaseDelay: 0.05, reconnectJitterMax: 0
        )
    )
}

private func k14JSONBody(_ request: URLRequest?) -> [String: Any]? {
    guard let data = MockRemoteServer.body(of: request) else { return nil }
    return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
}

private func k14TempCache(_ name: String) -> RemoteCache {
    RemoteCache(root: FileManager.default.temporaryDirectory
        .appendingPathComponent("feral-k14-\(name)-\(UUID().uuidString)"))
}

private func k14Defaults() -> UserDefaults {
    UserDefaults(suiteName: "feral.k14.\(UUID().uuidString)") ?? .standard
}

@Suite("K14 Kimi 会话文件 Git 与导出桥接", .serialized)
struct RemoteFilesGitMediaK14BridgeTests {
    @Test("listDirectory 走会话级 fs:list 映射 gitStatus 与 symlink 目录；fileSize 走 fs:stat")
    func listDirectoryAndFileSize() async throws {
        MockRemoteServer.respond { request in
            let path = request.url?.path ?? ""
            if path.hasSuffix("/sessions/s1") {
                return (200, Data(#"{"code":0,"data":{"id":"s1","cwd":"/repo","title":"A"}}"#.utf8))
            }
            if path.hasSuffix("/sessions/s1/fs:list") {
                return (200, Data(#"""
                {"code":0,"data":{"items":[
                  {"path":"src/a.swift","name":"a.swift","kind":"file","git_status":"modified"},
                  {"path":"src/sub","name":"sub","kind":"directory"},
                  {"path":"src/link","name":"link","kind":"symlink","is_directory":true}
                ],"truncated":false}}
                """#.utf8))
            }
            if path.hasSuffix("/sessions/s1/fs:stat") {
                return (200, Data(#"""
                {"code":0,"data":{"path":"src/a.swift","name":"a.swift","kind":"file","size":12345}}
                """#.utf8))
            }
            return (404, Data())
        }
        let client = k14Client()
        await client.focusSession("s1")
        defer { _Concurrency.Task { await client.stopLive() } }

        let listing = try await client.listDirectory(
            server: testKimiServer(), directory: "/repo", path: "/repo/src"
        )
        #expect(listing.entries.map(\.path) == [
            "/repo/src/a.swift", "/repo/src/sub", "/repo/src/link",
        ])
        #expect(listing.entries[0].gitStatus == "modified")
        #expect(listing.entries[1].isDirectory)
        #expect(listing.entries[2].isDirectory)

        let listReq = try #require(MockRemoteServer.requests.first {
            $0.url?.path.hasSuffix("/fs:list") == true
        })
        #expect(listReq.url?.path.hasSuffix("/api/v1/sessions/s1/fs:list") == true)
        #expect(listReq.url?.path.contains("::") == false)
        let listBody = try #require(k14JSONBody(listReq))
        #expect(listBody["include_git_status"] as? Bool == true)
        #expect(listBody["path"] as? String == "/repo/src")

        let size = try await client.fileSize(
            server: testKimiServer(), directory: "/repo", path: "/repo/src/a.swift"
        )
        #expect(size == 12345)
        let statReq = try #require(MockRemoteServer.requests.first {
            $0.url?.path.hasSuffix("/fs:stat") == true
        })
        #expect(statReq.url?.path.hasSuffix("/api/v1/sessions/s1/fs:stat") == true)
        #expect(k14JSONBody(statReq)?["path"] as? String == "/repo/src/a.swift")

        // 相对路径也补成会话目录绝对路径再查大小
        let relativeSize = try await client.fileSize(
            server: testKimiServer(), directory: "/repo", path: "src/a.swift"
        )
        #expect(relativeSize == 12345)
        let relativeReq = try #require(MockRemoteServer.requests.last {
            $0.url?.path.hasSuffix("/fs:stat") == true
        })
        #expect(k14JSONBody(relativeReq)?["path"] as? String == "/repo/src/a.swift")
    }

    @Test("gitStatus/fileGitDiff/grepFiles 单冒号、参数与 40908 透传")
    func gitDiffAndGrep() async throws {
        var gitStatusBody: [String: Any] = [:]
        var diffBody: [String: Any] = [:]
        var grepBody: [String: Any] = [:]
        MockRemoteServer.respond { request in
            let path = request.url?.path ?? ""
            #expect(!path.contains("::"))
            let body = k14JSONBody(request) ?? [:]
            if path.hasSuffix("/fs:git_status") {
                gitStatusBody = body
                if body["root"] as? String == "/nongit" {
                    return (200, Data(#"{"code":40908,"msg":"not a git repo","data":{}}"#.utf8))
                }
                return (200, Data(#"""
                {"code":0,"data":{"branch":"main","ahead":2,"behind":0,
                  "entries":{"a.swift":"modified"},"additions":3,"deletions":1,
                  "detached":true,"pullRequest":{"number":7,"state":"open","url":"https://github.com/o/r/pull/7"}}}
                """#.utf8))
            }
            if path.hasSuffix("/fs:diff") {
                diffBody = body
                return (200, Data(#"""
                {"code":0,"data":{"path":"a.swift","diff":"--- a/a.swift\n+++ b/a.swift\n@@ -1 +1 @@\n-a\n+b","truncated":false}}
                """#.utf8))
            }
            if path.hasSuffix("/fs:grep") {
                grepBody = body
                return (200, Data(#"""
                {"code":0,"data":{"files":[{"path":"/repo/a.swift","matches":[
                  {"line":3,"col":1,"text":"foo","before":["let x = 1"],"after":["let y = 2"]}
                ]}],"files_scanned":12,"truncated":false,"elapsed_ms":34}}
                """#.utf8))
            }
            return (404, Data())
        }
        let client = k14Client()
        defer { _Concurrency.Task { await client.stopLive() } }

        let status = try await client.gitStatus(
            server: testKimiServer(), sessionID: "s1", root: "/repo"
        )
        #expect(status.branch == "main")
        #expect(status.ahead == 2 && status.detached == true)
        #expect(status.pullRequest?.number == 7)
        #expect(gitStatusBody["include_pull_request"] as? Bool == true)
        #expect(gitStatusBody["include_untracked"] as? Bool == true)
        #expect(gitStatusBody["root"] as? String == "/repo")
        #expect(MockRemoteServer.requests.first {
            $0.url?.path.hasSuffix("/fs:git_status") == true
        }?.url?.path.hasSuffix("/api/v1/sessions/s1/fs:git_status") == true)

        let diff = try await client.fileGitDiff(
            server: testKimiServer(), sessionID: "s1", path: "a.swift", root: "/repo"
        )
        #expect(diff.path == "a.swift")
        #expect(diffBody["path"] as? String == "a.swift")
        #expect(diffBody["root"] as? String == "/repo")
        #expect(MockRemoteServer.requests.first {
            $0.url?.path.hasSuffix("/fs:diff") == true
        }?.url?.path.hasSuffix("/api/v1/sessions/s1/fs:diff") == true)
        #expect(KimiDiff.parseUnified(diff.diff).contains { $0.kind == .add && $0.text == "b" })

        do {
            _ = try await client.gitStatus(
                server: testKimiServer(), sessionID: "s1", root: "/nongit"
            )
            Issue.record("40908 应抛错")
        } catch let error as KimiError {
            #expect(error.code == 40908)
        }
        #expect(RemoteGitPresentation.isNotGitRepo(KimiError(code: 40908, message: "x")))

        let grep = try await client.grepFiles(
            server: testKimiServer(), sessionID: "s1",
            pattern: "foo", regex: false, caseSensitive: true
        )
        #expect(grep.filesScanned == 12)
        #expect(grep.elapsedMs == 34)
        #expect(grep.files.first?.matches.first?.line == 3)
        #expect(grep.files.first?.matches.first?.before == ["let x = 1"])
        #expect(grepBody["pattern"] as? String == "foo")
        #expect(grepBody["regex"] as? Bool == false)
        #expect(grepBody["case_sensitive"] as? Bool == true)
        #expect(grepBody["follow_gitignore"] as? Bool == true)
        #expect(grepBody["max_files"] as? Int == 200)
        #expect(grepBody["max_matches_per_file"] as? Int == 50)
        let maxTotal = try #require(grepBody["max_total_matches"] as? Int)
        #expect(maxTotal > 0 && maxTotal <= 5_000)
        #expect(MockRemoteServer.requests.first {
            $0.url?.path.hasSuffix("/fs:grep") == true
        }?.url?.path.hasSuffix("/api/v1/sessions/s1/fs:grep") == true)
    }

    @Test("外部 /tmp 文件读取回退 fs:content 带鉴权；文本预览 fs:read 2MB 截断标记")
    func externalReadAndTruncatedPreview() async throws {
        let tmpData = Data([0x89, 0x50, 0x4E, 0x47])
        MockRemoteServer.respond { request in
            let path = request.url?.path ?? ""
            if path.hasSuffix("/api/v1/sessions/s1/fs:read") {
                return (200, Data(#"""
                {"code":0,"data":{"path":"/repo/big.md","content":"# 大文件","encoding":"utf-8","size":3000000,
                  "truncated":true,"etag":"e","mime":"text/markdown","is_binary":false}}
                """#.utf8))
            }
            if path.hasSuffix("/api/v1/fs:content") {
                return (200, tmpData)
            }
            if path.hasSuffix("/sessions/s1") {
                return (200, Data(#"{"code":0,"data":{"id":"s1","cwd":"/repo","title":"A"}}"#.utf8))
            }
            return (404, Data())
        }
        let client = k14Client()
        await client.focusSession("s1")
        defer { _Concurrency.Task { await client.stopLive() } }

        let data = try await client.readFileData(
            server: testKimiServer(), directory: "/repo", path: "/tmp/x.png"
        )
        #expect(data == tmpData)
        let rawReq = try #require(MockRemoteServer.requests.last {
            $0.url?.path.hasSuffix("/api/v1/fs:content") == true
        })
        #expect(rawReq.url?.path.hasSuffix("/api/v1/fs:content") == true)
        let query = URLComponents(url: try #require(rawReq.url), resolvingAgainstBaseURL: false)?
            .queryItems?.first(where: { $0.name == "path" })?.value
        #expect(query == "/tmp/x.png")
        #expect(rawReq.value(forHTTPHeaderField: "Authorization")?.hasPrefix("Bearer ") == true)

        let preview = try await client.readTextFile(
            server: testKimiServer(), sessionID: "s1", directory: "/repo",
            path: "/repo/big.md", maxBytes: 2 * 1024 * 1024
        )
        #expect(preview.text == "# 大文件")
        #expect(preview.truncated)
        #expect(preview.size == 3_000_000)
        let readReq = try #require(MockRemoteServer.requests.last {
            $0.url?.path.hasSuffix("/fs:read") == true
        })
        #expect(readReq.url?.path.hasSuffix("/api/v1/sessions/s1/fs:read") == true)
        let body = try #require(k14JSONBody(readReq))
        #expect(body["length"] as? Int == 2 * 1024 * 1024)
        #expect(body["path"] as? String == "/repo/big.md")
    }

    @Test("附件下载 /media 404 自动 fallback /files 返回字节")
    func mediaFallback() async throws {
        let bytes = Data([1, 2, 3, 4, 5])
        MockRemoteServer.respond { request in
            let path = request.url?.path ?? ""
            if path.hasSuffix("/sessions/s1/media/f1") {
                return (404, Data(#"{"code":40407,"msg":"not in session media"}"#.utf8))
            }
            if path.hasSuffix("/api/v1/files/f1") {
                return (200, bytes)
            }
            return (404, Data())
        }
        let client = k14Client()
        defer { _Concurrency.Task { await client.stopLive() } }
        let data = try await client.media(server: testKimiServer(), sessionID: "s1", fileID: "f1")
        #expect(data == bytes)
        let paths = MockRemoteServer.requests.map { $0.url?.path ?? "" }
        #expect(paths.contains { $0.hasSuffix("/api/v1/sessions/s1/media/f1") })
        #expect(paths.contains { $0.hasSuffix("/api/v1/files/f1") })
    }

    @Test("exportDiagnosticZip POST /export 校验 ZIP；200 JSON 错误信封抛错")
    func diagnosticExportValidation() async throws {
        let zip = Data([0x50, 0x4B, 0x03, 0x04, 0xAA, 0xBB])
        var exportBody: [String: Any] = [:]
        var mode = "zip"
        MockRemoteServer.respond(headers: ["Content-Type": "application/zip"]) { request in
            #expect(request.url?.path.hasSuffix("/api/v1/sessions/s1/export") == true)
            #expect(request.httpMethod == "POST")
            exportBody = k14JSONBody(request) ?? [:]
            switch mode {
            case "jsonError":
                return (200, Data(#"{"code":40901,"msg":"忙"}"#.utf8))
            case "notzip":
                return (200, Data(#"{"code":0,"data":{}}"#.utf8))
            default:
                return (200, zip)
            }
        }
        let client = k14Client()
        defer { _Concurrency.Task { await client.stopLive() } }

        let data = try await client.exportDiagnosticZip(
            server: testKimiServer(), sessionID: "s1"
        )
        #expect(data == zip)
        #expect(exportBody["web_log"] as? String == "")
        #expect(exportBody["desktop"] as? Bool == false)

        mode = "jsonError"
        do {
            _ = try await client.exportDiagnosticZip(
                server: testKimiServer(), sessionID: "s1"
            )
            Issue.record("JSON 错误信封应抛错")
        } catch let error as KimiError {
            #expect(error.code == 40901)
            #expect(error.message.contains("忙"))
        }

        mode = "notzip"
        do {
            _ = try await client.exportDiagnosticZip(
                server: testKimiServer(), sessionID: "s1"
            )
            Issue.record("非 ZIP 应抛错")
        } catch let error as KimiError {
            #expect(error.message.contains("导出失败"))
            #expect(error.message.contains("压缩包"))
        }
    }

    @Test("downloadFileData 透传 Range 并允许 206 响应")
    func rangeDownload() async throws {
        var rangeHeader: String?
        MockRemoteServer.respond { request in
            #expect(request.url?.path.hasSuffix("/api/v1/files/f-range") == true)
            rangeHeader = request.value(forHTTPHeaderField: "Range")
            return (206, Data([1, 2]))
        }
        let client = k14Client()
        defer { _Concurrency.Task { await client.stopLive() } }
        let result = try await client.downloadFileData(
            server: testKimiServer(), fileID: "f-range", range: "bytes=0-1"
        )
        #expect(result.data == Data([1, 2]))
        #expect(rangeHeader == "bytes=0-1")
    }

    @Test("urlMetadata 2.10.2 版本门不发请求；2.11 发请求并解析 title/site_name")
    func urlMetadataVersionGate() async throws {
        MockRemoteServer.reset()
        let client = k14Client()
        defer { _Concurrency.Task { await client.stopLive() } }
        await client.setMeta(testKimiMeta(version: "2.10.2"))
        do {
            _ = try await client.urlMetadata(
                server: testKimiServer(), url: "https://example.com/a"
            )
            Issue.record("2.10.2 应被版本门拦截")
        } catch let error as KimiError {
            #expect(error.isUnsupportedCapability)
        }
        #expect(MockRemoteServer.requests.isEmpty)
        #expect(KimiGates(capabilities: nil, serverVersion: "2.10.2").canUseURLMetadata == false)
        #expect(
            RemoteServerInfo(version: "2.10.2", pid: nil, urls: nil)
                .kimiGates.canUseURLMetadata == false
        )

        await client.setMeta(testKimiMeta(version: "2.11.0"))
        #expect(
            RemoteServerInfo(version: "2.11.0", pid: nil, urls: nil)
                .kimiGates.canUseURLMetadata == true
        )
        MockRemoteServer.respond { request in
            #expect(request.url?.path.hasSuffix("/api/v1/url-metadata") == true)
            let components = URLComponents(
                url: try #require(request.url), resolvingAgainstBaseURL: false
            )
            #expect(components?.queryItems?.first(where: { $0.name == "url" })?.value
                == "https://example.com/a")
            return (200, Data(#"""
            {"code":0,"data":{"url":"https://example.com/a","title":"示例标题","site_name":"Example"}}
            """#.utf8))
        }
        let meta = try await client.urlMetadata(
            server: testKimiServer(), url: "https://example.com/a"
        )
        #expect(meta.title == "示例标题")
        #expect(meta.siteName == "Example")
        #expect(MockRemoteServer.requests.count == 1)
    }
}

// MARK: - UrlTitleCache

private final class K14Clock: @unchecked Sendable {
    private let lock = NSLock()
    private var current: Date
    init(_ date: Date = Date(timeIntervalSince1970: 1_000)) { current = date }
    var now: Date {
        lock.lock()
        defer { lock.unlock() }
        return current
    }
    func advance(_ seconds: TimeInterval) {
        lock.lock()
        current = current.addingTimeInterval(seconds)
        lock.unlock()
    }
}

private final class K14Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var storage = 0
    func increment() {
        lock.lock()
        storage += 1
        lock.unlock()
    }
    var value: Int {
        lock.lock()
        defer { lock.unlock() }
        return storage
    }
}

private final class K14ActiveTracker: @unchecked Sendable {
    private let lock = NSLock()
    private var active = 0
    private var maxSeen = 0
    func enter() {
        lock.lock()
        active += 1
        maxSeen = max(maxSeen, active)
        lock.unlock()
    }
    func leave() {
        lock.lock()
        active -= 1
        lock.unlock()
    }
    var maxActive: Int {
        lock.lock()
        defer { lock.unlock() }
        return maxSeen
    }
}

private actor K14Gate {
    private var startedCount = 0
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private var opened = false
    var started: Int { startedCount }
    func wait() async {
        startedCount += 1
        if opened { return }
        await withCheckedContinuation { waiters.append($0) }
    }
    func openGate() {
        opened = true
        for waiter in waiters { waiter.resume() }
        waiters = []
    }
}

@Suite("K14 UrlTitleCache 缓存与负缓存", .serialized)
struct UrlTitleCacheK14Tests {
    @Test("缓存命中、TTL 过期重拉、空 title 不缓存")
    func cachingTTLAndEmptyTitle() async {
        let clock = K14Clock()
        let cache = UrlTitleCache(
            maxEntries: 200, ttl: 600, maxConcurrent: 2, now: { clock.now }
        )
        let counter = K14Counter()
        let first = await cache.resolve(serverID: "srv", url: "https://a.com") { _ in
            counter.increment()
            return (title: "标题", siteName: "站点")
        }
        #expect(first?.title == "标题")
        #expect(first?.siteName == "站点")
        let second = await cache.resolve(serverID: "srv", url: "https://a.com") { _ in
            counter.increment()
            return (title: "标题2", siteName: nil)
        }
        #expect(second?.title == "标题")
        #expect(counter.value == 1)

        clock.advance(601)
        let third = await cache.resolve(serverID: "srv", url: "https://a.com") { _ in
            counter.increment()
            return (title: "标题3", siteName: nil)
        }
        #expect(third?.title == "标题3")
        #expect(counter.value == 2)
        #expect(await cache.cachedTitle(for: "https://a.com", serverID: "srv")?.title == "标题3")

        let emptyCount = K14Counter()
        let emptyFirst = await cache.resolve(serverID: "srv", url: "https://empty.com") { _ in
            emptyCount.increment()
            return (title: nil, siteName: "Site")
        }
        #expect(emptyFirst?.title == nil)
        let emptySecond = await cache.resolve(serverID: "srv", url: "https://empty.com") { _ in
            emptyCount.increment()
            return (title: "后来有标题", siteName: nil)
        }
        #expect(emptySecond?.title == "后来有标题")
        #expect(emptyCount.value == 2)
    }

    @Test("200 条 FIFO 上限淘汰最早条目")
    func fifoLimit() async {
        let cache = UrlTitleCache(maxEntries: 200)
        for index in 0..<201 {
            _ = await cache.resolve(
                serverID: "s", url: "https://u\(index).com"
            ) { _ in
                (title: "T\(index)", siteName: nil)
            }
        }
        #expect(await cache.count == 200)
        #expect(await cache.cachedTitle(for: "https://u0.com", serverID: "s") == nil)
        #expect(await cache.cachedTitle(for: "https://u200.com", serverID: "s")?.title == "T200")
    }

    @Test("in-flight 同 URL 并发只发一次底层请求")
    func inFlightDedupe() async {
        let cache = UrlTitleCache()
        let gate = K14Gate()
        let counter = K14Counter()
        let fetch: @Sendable (String) async throws -> (title: String?, siteName: String?) = { _ in
            counter.increment()
            await gate.wait()
            return (title: "并发标题", siteName: "S")
        }
        async let first = cache.resolve(serverID: "srv", url: "https://same.com", fetch: fetch)
        for _ in 0..<200 {
            if await gate.started >= 1 { break }
            await Task.yield()
        }
        async let second = cache.resolve(serverID: "srv", url: "https://same.com", fetch: fetch)
        async let third = cache.resolve(serverID: "srv", url: "https://same.com", fetch: fetch)
        try? await Task.sleep(for: .milliseconds(30))
        await gate.openGate()
        let r1 = await first
        let r2 = await second
        let r3 = await third
        #expect(r1?.title == "并发标题")
        #expect(r2?.title == "并发标题")
        #expect(r3?.title == "并发标题")
        #expect(counter.value == 1)
    }

    @Test("并发抓取上限不超过 2")
    func concurrencyLimit() async {
        let cache = UrlTitleCache(maxConcurrent: 2)
        let gate = K14Gate()
        let tracker = K14ActiveTracker()
        let fetch: @Sendable (String) async throws -> (title: String?, siteName: String?) = { url in
            tracker.enter()
            await gate.wait()
            tracker.leave()
            return (title: url, siteName: nil)
        }
        async let first = cache.resolve(serverID: "s", url: "https://1.com", fetch: fetch)
        async let second = cache.resolve(serverID: "s", url: "https://2.com", fetch: fetch)
        async let third = cache.resolve(serverID: "s", url: "https://3.com", fetch: fetch)
        async let fourth = cache.resolve(serverID: "s", url: "https://4.com", fetch: fetch)
        for _ in 0..<200 {
            if await gate.started >= 2 { break }
            await Task.yield()
        }
        try? await Task.sleep(for: .milliseconds(30))
        #expect(await gate.started == 2)
        #expect(tracker.maxActive <= 2)
        await gate.openGate()
        let r1 = await first
        let r2 = await second
        let r3 = await third
        let r4 = await fourth
        #expect(r1?.title == "https://1.com")
        #expect(r2?.title == "https://2.com")
        #expect(r3?.title == "https://3.com")
        #expect(r4?.title == "https://4.com")
        #expect(tracker.maxActive <= 2)
        #expect(await gate.started == 4)
    }

    @Test("endpointUnavailable 负缓存不再请求；版本门关闭不请求")
    func negativeCacheAndGate() async {
        let cache = UrlTitleCache()
        let counter = K14Counter()
        let first = await cache.resolve(serverID: "srv", url: "https://x.com") { _ in
            counter.increment()
            throw KimiError(
                code: nil, message: "missing", httpStatus: 404, kind: .endpointUnavailable
            )
        }
        #expect(first == nil)
        #expect(await cache.isUnsupported(serverID: "srv"))
        let second = await cache.resolve(serverID: "srv", url: "https://other.com") { _ in
            counter.increment()
            return (title: "不应到达", siteName: nil)
        }
        #expect(second == nil)
        #expect(counter.value == 1)

        let gated = UrlTitleCache()
        let gateCounter = K14Counter()
        let blocked = await gated.resolve(
            serverID: "old", url: "https://x.com", canUseMetadata: false
        ) { _ in
            gateCounter.increment()
            return (title: "x", siteName: nil)
        }
        #expect(blocked == nil)
        #expect(gateCounter.value == 0)
        #expect(await gated.isUnsupported(serverID: "old"))
        _ = await gated.resolve(serverID: "old", url: "https://x.com", canUseMetadata: true) { _ in
            gateCounter.increment()
            return (title: "x", siteName: nil)
        }
        #expect(gateCounter.value == 0)
    }
}

// MARK: - Store：导出与附件 fallback

@Suite("K14 Store 导出与附件", .serialized)
@MainActor
struct RemoteFilesK14StoreTests {
    @Test("Kimi 普通导出为清洗标题的 .md 文件，含标题与消息而非 ZIP")
    func kimiMarkdownExport() async throws {
        let api = FakeRemoteAPI()
        api.messagesHandler = { _, _, _ in
            RemoteMessagesPage(messages: [
                RemoteMessage(id: "m1", role: .user, text: "你好"),
                RemoteMessage(id: "m2", role: .assistant, text: "世界"),
            ])
        }
        let server = RemoteServer(
            id: "kimi-1", name: "Mac", url: "https://relay.example", token: "",
            provider: .kimiCode, deviceID: "dev"
        )
        let store = RemoteMonitorStore(
            server: server, api: api, cache: k14TempCache("export"),
            defaults: k14Defaults(), persistServer: { _ in }, sleep: { _ in }
        )
        let session = RemoteSession(
            id: "s-abcdef1234", projectID: "p", title: "发布/计划:预览",
            directory: "/repo", updatedAt: Date(timeIntervalSince1970: 0),
            idleMilliseconds: nil, viewedMilliseconds: nil, model: nil, parentID: nil
        )
        let markdown = await store.shareMarkdown(for: session)
        let url = try RemoteKimiExport.writeMarkdownExport(
            markdown, title: session.displayTitle, sessionID: session.id,
            date: Date(timeIntervalSince1970: 0)
        )
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        #expect(url.pathExtension == "md")
        #expect(url.lastPathComponent.contains("发布_计划_预览"))
        let text = try String(contentsOf: url, encoding: .utf8)
        #expect(text.contains("发布/计划:预览"))
        #expect(text.contains("你好"))
        #expect(text.contains("世界"))
        #expect(!RemoteKimiExport.isZip(try Data(contentsOf: url)))
    }

    @Test("store.downloadRemoteFile 走 /media→/files fallback；过期附件错误映射")
    func storeDownloadFallbackAndExpiry() async throws {
        let bytes = Data([9, 9, 8])
        MockRemoteServer.respond { request in
            let path = request.url?.path ?? ""
            if path.hasSuffix("/sessions/s1/media/ok") {
                return (404, Data(#"{"code":40407,"msg":"gone"}"#.utf8))
            }
            if path.hasSuffix("/api/v1/files/ok") {
                return (200, bytes)
            }
            if path.hasSuffix("/sessions/s1/media/expired") {
                return (410, Data(#"{"code":41003,"msg":"expired"}"#.utf8))
            }
            return (404, Data())
        }
        let client = k14Client()
        defer { _Concurrency.Task { await client.stopLive() } }
        let store = RemoteMonitorStore(
            server: testKimiServer(), api: client, cache: k14TempCache("download"),
            defaults: k14Defaults(), persistServer: { _ in }, sleep: { _ in }
        )
        let data = try await store.downloadRemoteFile(fileID: "ok", sessionID: "s1")
        #expect(data == bytes)
        let paths = MockRemoteServer.requests.map { $0.url?.path ?? "" }
        #expect(paths.contains { $0.hasSuffix("/api/v1/sessions/s1/media/ok") })
        #expect(paths.contains { $0.hasSuffix("/api/v1/files/ok") })

        do {
            _ = try await store.downloadRemoteFile(fileID: "expired", sessionID: "s1")
            Issue.record("过期附件应抛错")
        } catch {
            #expect(RemoteKimiExport.isExpiredAttachmentError(error))
            #expect(RemoteKimiExport.attachmentErrorMessage(error) == "文件已过期或已被清理")
        }
    }

    @Test("store.exportDiagnosticZip 成功返回 ZIP 数据，JSON 错误信封失败并记录文案")
    func storeDiagnosticZip() async {
        let zip = Data([0x50, 0x4B, 0x03, 0x04, 7])
        var mode = "zip"
        MockRemoteServer.respond { request in
            if request.url?.path.hasSuffix("/api/v1/sessions/s1/export") == true {
                if mode == "error" {
                    return (200, Data(#"{"code":40901,"msg":"忙"}"#.utf8))
                }
                return (200, zip)
            }
            return (404, Data())
        }
        let client = k14Client()
        defer { _Concurrency.Task { await client.stopLive() } }
        let store = RemoteMonitorStore(
            server: testKimiServer(), api: client, cache: k14TempCache("zip"),
            defaults: k14Defaults(), persistServer: { _ in }, sleep: { _ in }
        )
        let session = RemoteSession(
            id: "s1", projectID: "p", title: "导出/诊断", directory: "/repo",
            updatedAt: Date(), idleMilliseconds: nil, viewedMilliseconds: nil,
            model: nil, parentID: nil
        )
        let data = await store.exportDiagnosticZip(session)
        #expect(data == zip)
        #expect(store.sessionActionError == nil)

        mode = "error"
        let failed = await store.exportDiagnosticZip(session)
        #expect(failed == nil)
        #expect(store.sessionActionError?.contains("忙") == true)
    }
}


@Suite("K14 代码块分享文件纯逻辑")
struct RemoteCodeBlockShareK14Tests {
    @Test("代码块分享按语言映射扩展名并写出临时文件")
    func shareFileExtensionAndWrite() throws {
        #expect(CodeBlockCard.shareFileExtension(for: "swift") == "swift")
        #expect(CodeBlockCard.shareFileExtension(for: "Python") == "py")
        #expect(CodeBlockCard.shareFileExtension(for: "js") == "js")
        #expect(CodeBlockCard.shareFileExtension(for: "ts") == "ts")
        #expect(CodeBlockCard.shareFileExtension(for: "json") == "json")
        #expect(CodeBlockCard.shareFileExtension(for: "md") == "md")
        #expect(CodeBlockCard.shareFileExtension(for: nil) == "txt")

        let url = try CodeBlockCard.makeShareFile(code: "let a = 1\n", language: "swift")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        #expect(url.pathExtension == "swift")
        #expect(try String(contentsOf: url, encoding: .utf8) == "let a = 1\n")
    }
}
