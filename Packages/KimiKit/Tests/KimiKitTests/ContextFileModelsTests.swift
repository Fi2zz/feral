import Foundation
import Testing
@testable import KimiKit

@Suite("KimiKit Context 与文件/Git/历史改动模型")
struct ContextFileModelsTests {
    @Test("KimiContextSummary 兼容嵌套 tokens 与扁平字段")
    func contextSummaryDecoding() throws {
        let wire = #"""
        {
          "session_id": "s", "agent_id": "main", "captured_at": 1780000000000,
          "model": "kimi-code/k3",
          "tokens": {"used": 123456, "max": 262144},
          "groups": [{"role": "user", "count": 4, "tokens": 1200}, {"role": "assistant", "count": 8, "tokens": 3400}]
        }
        """#
        let summary = try JSONDecoder().decode(KimiContextSummary.self, from: Data(wire.utf8))
        #expect(summary.tokensUsed == 123456)
        #expect(summary.tokensMax == 262144)
        #expect(summary.model == "kimi-code/k3")
        #expect(summary.groups.count == 2)
        #expect(summary.groups[0].role == "user")
        #expect(summary.groups[0].count == 4)
        #expect(summary.groups[1].tokens == 3400)

        let flat = try JSONDecoder().decode(
            KimiContextSummary.self,
            from: Data(#"{"tokens_used":500,"tokens_max":1000,"groups":[]}"#.utf8)
        )
        #expect(flat.tokensUsed == 500)
        #expect(flat.tokensMax == 1000)

        let noMax = try JSONDecoder().decode(
            KimiContextSummary.self,
            from: Data(#"{"tokens":{"used":77}}"#.utf8)
        )
        #expect(noMax.tokensUsed == 77)
        #expect(noMax.tokensMax == nil)
    }

    @Test("KimiContextItemSummary / Detail / Part 字段与蛇形映射")
    func contextItemsAndDetail() throws {
        let summary = try JSONDecoder().decode(
            KimiContextItemSummary.self,
            from: Data(#"{"id":"m1","role":"assistant","segment":"tool_call","name":"Bash","sequence":2,"preview":"ls","tokens":42,"has_media":true}"#.utf8)
        )
        #expect(summary.id == "m1")
        #expect(summary.role == "assistant")
        #expect(summary.segment == "tool_call")
        #expect(summary.name == "Bash")
        #expect(summary.preview == "ls")
        #expect(summary.tokens == 42)
        #expect(summary.hasMedia == true)

        let detailJSON = #"""
        {
          "id": "m1", "role": "assistant", "tokens": 42, "has_media": false,
          "parts": [
            {"kind": "text", "text": "运行命令", "tokens": 4},
            {"kind": "function", "name": "Bash", "tokens": 10, "data": {"cmd": "ls"}}
          ]
        }
        """#
        let detail = try JSONDecoder().decode(KimiContextItemDetail.self, from: Data(detailJSON.utf8))
        #expect(detail.parts.count == 2)
        #expect(detail.parts[0].kind == "text")
        #expect(detail.parts[0].text == "运行命令")
        #expect(detail.parts[0].tokens == 4)
        #expect(detail.parts[1].name == "Bash")
        #expect(detail.parts[1].data?["cmd"]?.stringValue == "ls")
        #expect(detail.id == "m1")
        #expect(detail.hasMedia == false)
    }

    @Test("KimiFileEntry isDir、Int64 size、modifiedAt 与 KimiFileListPage childrenByPath")
    func fileListModels() throws {
        let json = #"""
        {
          "items": [
            {"path":"src","name":"src","kind":"directory","size":64,"modified_at":"2026-12-23T10:00:00Z","child_count":5,"git_status":"clean"},
            {"path":"link","name":"link","kind":"symlink","is_directory":true,"modified_at":"2026-12-23T10:00:00Z"},
            {"path":"a.bin","name":"a.bin","kind":"file","is_directory":false,"size":5000000000,"mime":"application/octet-stream","language_id":"swift","is_binary":true,"git_status":"modified","modified_at":"2026-12-23T10:01:00.500Z"}
          ],
          "truncated": true,
          "children_by_path": {"src": [{"path":"src/a.swift","name":"a.swift","kind":"file","modified_at":"2026-12-23T10:00:00Z"}]}
        }
        """#
        let page = try JSONDecoder().decode(KimiFileListPage.self, from: Data(json.utf8))
        #expect(page.truncated == true)
        #expect(page.items.count == 3)
        #expect(page.items[0].isDir)
        #expect(page.items[1].isDir)
        #expect(!page.items[2].isDir)
        #expect(page.items[2].size == 5_000_000_000)
        #expect(page.items[2].isBinary == true)
        #expect(page.items[2].gitStatus == "modified")
        #expect(page.items[2].languageId == "swift")
        #expect(page.items[0].childCount == 5)
        #expect(page.items[2].modifiedAt == KimiDate.parse("2026-12-23T10:01:00.500Z"))
        #expect(page.childrenByPath?["src"]?.first?.name == "a.swift")

        #expect(KimiFileEntry(path: "d", name: "d", kind: "file", isDirectoryRaw: true).isDir)
        #expect(!KimiFileEntry(path: "f", name: "f", kind: "file", isDirectoryRaw: nil).isDir)
    }

    @Test("KimiFileReadResult / SearchHit / GrepResult 解码")
    func fileReadSearchGrep() throws {
        let read = try JSONDecoder().decode(
            KimiFileReadResult.self,
            from: Data(#"{"path":"src/a.swift","content":"let a = 1\n","encoding":"utf-8","size":11,"truncated":false,"etag":"abc","mime":"text/x-swift","language_id":"swift","line_count":1,"is_binary":false}"#.utf8)
        )
        #expect(read.path == "src/a.swift")
        #expect(read.content == "let a = 1\n")
        #expect(read.encoding == "utf-8")
        #expect(read.size == 11)
        #expect(read.truncated == false)
        #expect(read.etag == "abc")
        #expect(read.mime == "text/x-swift")
        #expect(read.languageId == "swift")
        #expect(read.lineCount == 1)
        #expect(read.isBinary == false)

        let hit = try JSONDecoder().decode(
            KimiFileSearchHit.self,
            from: Data(#"{"path":"src/foo.swift","name":"foo.swift","kind":"file","score":0.85,"match_positions":[0,1,2]}"#.utf8)
        )
        #expect(hit.path == "src/foo.swift")
        #expect(hit.name == "foo.swift")
        #expect(hit.kind == "file")
        #expect(hit.score == 0.85)
        #expect(hit.matchPositions == [0, 1, 2])

        let grepJSON = #"""
        {
          "files": [{"path": "src/a.swift", "matches": [{"line": 10, "col": 3, "text": "func f() {}", "before": ["// comment"], "after": ["", "}"]}]}],
          "files_scanned": 120, "truncated": false, "elapsed_ms": 34
        }
        """#
        let grep = try JSONDecoder().decode(KimiGrepResult.self, from: Data(grepJSON.utf8))
        #expect(grep.files.count == 1)
        #expect(grep.files[0].path == "src/a.swift")
        let m = try #require(grep.files.first?.matches.first)
        #expect(m.line == 10)
        #expect(m.col == 3)
        #expect(m.text == "func f() {}")
        #expect(m.before == ["// comment"])
        #expect(m.after == ["", "}"])
        #expect(grep.filesScanned == 120)
        #expect(grep.truncated == false)
        #expect(grep.elapsedMs == 34)
    }

    @Test("KimiGitStatus pullRequest 兼容 camelCase/pull_request 与 KimiFileDiff")
    func gitStatusAndDiff() throws {
        let json = #"""
        {
          "branch": "main", "ahead": 2, "behind": 1,
          "entries": {"src/a.swift": "modified", "src/b.swift": "untracked"},
          "additions": 15, "deletions": 4,
          "pullRequest": {"number": 99, "state": "open", "url": "https://example.com/pr/99"},
          "upstream": "origin/main", "head": "abc123", "detached": false,
          "pull_request_status": "found", "pull_request_error": null
        }
        """#
        let git = try JSONDecoder().decode(KimiGitStatus.self, from: Data(json.utf8))
        #expect(git.branch == "main")
        #expect(git.ahead == 2)
        #expect(git.behind == 1)
        #expect(git.entries == ["src/a.swift": "modified", "src/b.swift": "untracked"])
        #expect(git.additions == 15)
        #expect(git.deletions == 4)
        #expect(git.pullRequest?.number == 99)
        #expect(git.pullRequest?.state == "open")
        #expect(git.pullRequest?.url == "https://example.com/pr/99")
        #expect(git.upstream == "origin/main")
        #expect(git.head == "abc123")
        #expect(git.detached == false)
        #expect(git.pullRequestStatus == "found")
        #expect(git.pullRequestError == nil)

        let snakePR = try JSONDecoder().decode(
            KimiGitStatus.self,
            from: Data(#"{"branch":"","ahead":0,"behind":0,"entries":{},"additions":0,"deletions":0,"pull_request":{"number":1,"state":"closed","url":"u"}}"#.utf8)
        )
        #expect(snakePR.pullRequest?.number == 1)

        let diff = try JSONDecoder().decode(
            KimiFileDiff.self,
            from: Data(#"{"path":"a.swift","diff":"--- a/a.swift\n+++ b/a.swift\n","truncated":true}"#.utf8)
        )
        #expect(diff.path == "a.swift")
        #expect(diff.diff.hasPrefix("--- a/a.swift"))
        #expect(diff.truncated == true)
    }

    @Test("KimiFileHistoryChanges 字段与 recorded 标志")
    func fileHistoryChanges() throws {
        let json = #"""
        {
          "changes": [
            {"path":"a.swift","status":"modified","additions":10,"deletions":2},
            {"path":"b.png","status":"added","additions":0,"deletions":0,"binary":true,"oversize":true}
          ],
          "recorded": true
        }
        """#
        let result = try JSONDecoder().decode(KimiFileHistoryChanges.self, from: Data(json.utf8))
        #expect(result.recorded == true)
        #expect(result.changes.count == 2)
        #expect(result.changes[0].path == "a.swift")
        #expect(result.changes[0].status == "modified")
        #expect(result.changes[0].additions == 10)
        #expect(result.changes[0].deletions == 2)
        #expect(result.changes[0].binary == nil)
        #expect(result.changes[1].binary == true)
        #expect(result.changes[1].oversize == true)
        #expect(result.changes[1].status == "added")

        let old = try JSONDecoder().decode(
            KimiFileHistoryChanges.self,
            from: Data(#"{"changes":[],"recorded":false}"#.utf8)
        )
        #expect(!old.recorded)
        #expect(old.changes.isEmpty)
    }

    @Test("KimiFileHistoryContent §9.5 三种形态与空文件/二进制精确区分")
    func fileHistoryContentThreeShapes() throws {
        func decodeData(_ dataJSON: String) throws -> KimiFileHistoryContent {
            let envelope = #"{"code":0,"msg":"success","data":\#(dataJSON)}"#
            struct Box: Decodable { let data: KimiFileHistoryContent }
            return try JSONDecoder().decode(Box.self, from: Data(envelope.utf8)).data
        }

        // Case 1: data.content == null → 快照不可用
        let unavailable = try decodeData(#"{"content":null}"#)
        #expect(unavailable.exists == false)
        #expect(unavailable.content == nil)
        #expect(unavailable.isUnavailable == true)
        #expect(unavailable.text == nil)

        // Case 2: entry 对象缺 content（或 content 为 null）且非 binary → 该阶段文件不存在，当 "" 参与 diff
        let missingInPhase = try decodeData(#"{"content":{"version":7}}"#)
        #expect(missingInPhase.version == 7)
        #expect(missingInPhase.exists == false)
        #expect(missingInPhase.content == "")
        #expect(missingInPhase.text == "")
        #expect(missingInPhase.isUnavailable == false)

        let missingNullInner = try decodeData(#"{"content":{"version":7,"content":null,"binary":false}}"#)
        #expect(missingNullInner.exists == false)
        #expect(missingNullInner.content == "")
        #expect(missingNullInner.isUnavailable == false)

        // Case 3: 有 content 字符串 → exists = true
        let present = try decodeData(#"{"content":{"version":7,"content":"hello"}}"#)
        #expect(present.version == 7)
        #expect(present.exists == true)
        #expect(present.content == "hello")
        #expect(present.text == "hello")
        #expect(present.isUnavailable == false)

        // 边界：空文件 content == "" 必须 exists == true，不能与 Case 2 混淆
        let emptyFile = try decodeData(#"{"content":{"version":7,"content":""}}"#)
        #expect(emptyFile.exists == true)
        #expect(emptyFile.content == "")
        #expect(emptyFile.isUnavailable == false)

        // 边界：二进制文件
        let binary = try decodeData(#"{"content":{"version":7,"binary":true}}"#)
        #expect(binary.isBinary == true)
        #expect(binary.isUnavailable == false)

        // 全部支持 Codable 往返相等
        for item in [unavailable, missingInPhase, missingNullInner, present, emptyFile, binary] {
            let roundTrip = try JSONDecoder().decode(KimiFileHistoryContent.self, from: JSONEncoder().encode(item))
            #expect(roundTrip == item)
        }

        // 也兼容直接解码 entry 内层对象（非外层包装）
        let innerOnly = try JSONDecoder().decode(
            KimiFileHistoryContent.self,
            from: Data(#"{"version":2,"content":"direct"}"#.utf8)
        )
        #expect(innerOnly.version == 2)
        #expect(innerOnly.content == "direct")
        #expect(innerOnly.exists == true)
    }
}
