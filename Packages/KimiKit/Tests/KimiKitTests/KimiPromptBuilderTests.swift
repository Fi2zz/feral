import Foundation
import Testing
@testable import KimiKit

@Suite("KimiPromptBuilder 内容块、请求体与回执")
struct KimiPromptBuilderTests {
    private func source(of block: [String: Any]) -> [String: Any]? {
        block["source"] as? [String: Any]
    }

    @Test("图片 base64 与 file_id 编码，缺数据抛 KimiError 绝不静默丢图")
    func imageBlocksAndMissingData() throws {
        let raw = Data([0x01, 0x02, 0x03])
        let input = KimiPromptInput(
            text: "看图",
            images: [
                KimiPromptImage(data: raw, mime: "image/png"),
                KimiPromptImage(fileID: "file-img-1"),
                KimiPromptImage(data: Data(), fileID: "file-img-2"),
            ]
        )
        let blocks = try KimiPromptBuilder.contentBlocks(input: input)
        #expect(blocks.count == 4)
        #expect(blocks[0]["type"] as? String == "text")
        #expect(blocks[0]["text"] as? String == "看图")

        #expect(blocks[1]["type"] as? String == "image")
        let s1 = try #require(source(of: blocks[1]))
        #expect(s1["kind"] as? String == "base64")
        #expect(s1["media_type"] as? String == "image/png")
        #expect(s1["data"] as? String == raw.base64EncodedString())

        let s2 = try #require(source(of: blocks[2]))
        #expect(s2["kind"] as? String == "file")
        #expect(s2["file_id"] as? String == "file-img-1")

        // data 为空 Data 时回退 fileID
        let s3 = try #require(source(of: blocks[3]))
        #expect(s3["kind"] as? String == "file")
        #expect(s3["file_id"] as? String == "file-img-2")

        let missing = KimiPromptInput(text: "有图但无数据", images: [KimiPromptImage(data: nil, fileID: nil)])
        let err = try #require(throws: KimiError.self) {
            _ = try KimiPromptBuilder.contentBlocks(input: missing)
        }
        #expect(err.message == "有图片缺少可读取的数据，请重新选择后再发送")
    }

    @Test("files 中 image/* 编成 image 而非 file，video/* 编成 video")
    func mediaTypedFiles() throws {
        let input = KimiPromptInput(files: [
            KimiPromptFile(fileID: "f-img", name: "p.png", mime: "image/png", byteCount: 120),
            KimiPromptFile(path: "/tmp/local.jpg", name: "local.jpg", mime: "image/jpeg"),
            KimiPromptFile(fileID: "f-vid", name: "v.mp4", mime: "video/mp4", byteCount: 999),
            KimiPromptFile(path: "/tmp/clip.mov", mime: "video/quicktime"),
        ])
        let blocks = try KimiPromptBuilder.contentBlocks(input: input)
        #expect(blocks.count == 4)

        #expect(blocks[0]["type"] as? String == "image")
        #expect(source(of: blocks[0])?["kind"] as? String == "file")
        #expect(source(of: blocks[0])?["file_id"] as? String == "f-img")
        #expect(blocks[0]["name"] as? String == "p.png")

        #expect(blocks[1]["type"] as? String == "image")
        #expect(source(of: blocks[1])?["kind"] as? String == "path")
        #expect(source(of: blocks[1])?["path"] as? String == "/tmp/local.jpg")

        #expect(blocks[2]["type"] as? String == "video")
        #expect(source(of: blocks[2])?["file_id"] as? String == "f-vid")

        #expect(blocks[3]["type"] as? String == "video")
        #expect(source(of: blocks[3])?["path"] as? String == "/tmp/clip.mov")
    }

    @Test("普通 file：file_id 分支 name/media_type/size 必填，path 分支不带 file_id")
    func regularFileBlocks() throws {
        let full = KimiPromptFile(fileID: "fid-1", path: nil, name: "报告.pdf", mime: "application/pdf", byteCount: 2048)
        let defaulted = KimiPromptFile(fileID: "fid-2", path: "/home/u/docs/notes.txt", name: nil, mime: nil, byteCount: 0)
        let pathOnly = KimiPromptFile(path: "/home/u/a.zip", name: "a.zip", mime: "application/zip", byteCount: 99)
        let pathNoName = KimiPromptFile(path: "/home/u/b.log")

        let blocks = try KimiPromptBuilder.contentBlocks(input: KimiPromptInput(files: [full, defaulted, pathOnly, pathNoName]))
        #expect(blocks.count == 4)

        #expect(NSDictionary(dictionary: blocks[0]).isEqual(NSDictionary(dictionary: [
            "type": "file", "file_id": "fid-1", "name": "报告.pdf",
            "media_type": "application/pdf", "size": 2048,
        ])))
        #expect(NSDictionary(dictionary: blocks[1]).isEqual(NSDictionary(dictionary: [
            "type": "file", "file_id": "fid-2", "name": "notes.txt",
            "media_type": "application/octet-stream", "size": 0,
        ])))
        #expect(NSDictionary(dictionary: blocks[2]).isEqual(NSDictionary(dictionary: [
            "type": "file", "path": "/home/u/a.zip", "name": "a.zip",
        ])))
        #expect(NSDictionary(dictionary: blocks[3]).isEqual(NSDictionary(dictionary: [
            "type": "file", "path": "/home/u/b.log",
        ])))
        for block in blocks {
            #expect(!(block["file_id"] != nil && block["path"] != nil), "file_id 与 path 绝不同时出现")
            #expect(JSONSerialization.isValidJSONObject(block))
        }

        // 缺 size（或有 fileID 但 size 为 nil）必须抛指定中文错误，绝不瞎传 0
        let missingSize = KimiPromptInput(files: [KimiPromptFile(fileID: "fid-3", name: "x.bin", mime: "application/octet-stream", byteCount: nil)])
        let err = try #require(throws: KimiError.self) {
            _ = try KimiPromptBuilder.contentBlocks(input: missingSize)
        }
        #expect(err.message == "附件缺少文件大小信息，请重新选择")
    }

    @Test("空消息抛「消息内容不能为空」，skills 非空时 content 必含非空 text 块")
    func emptyAndSkillsFallback() throws {
        let emptyErr = try #require(throws: KimiError.self) {
            _ = try KimiPromptBuilder.contentBlocks(input: KimiPromptInput())
        }
        #expect(emptyErr.message == "消息内容不能为空")

        // 只有 skill 没有文字 → 自动补 text 块满足 promptWithSkills content 非空约束
        let onlySkill = KimiPromptInput(skills: [KimiSkillRef(name: "commit", path: nil, args: nil)])
        let blocks = try KimiPromptBuilder.contentBlocks(input: onlySkill)
        let hasNonEmptyText = blocks.contains { block in
            block["type"] as? String == "text" && !((block["text"] as? String) ?? "").isEmpty
        }
        #expect(hasNonEmptyText)

        // skill + 图片（无文字）也必须有非空 text 块
        let skillAndImage = KimiPromptInput(
            images: [KimiPromptImage(fileID: "img-1")],
            skills: [KimiSkillRef(name: "ui-review")]
        )
        let blocks2 = try KimiPromptBuilder.contentBlocks(input: skillAndImage)
        let texts = blocks2.compactMap { $0["type"] as? String == "text" ? ($0["text"] as? String) : nil }
        #expect(texts.contains { !$0.isEmpty })
        #expect(blocks2.contains { $0["type"] as? String == "image" })

        // skill + 普通文字不重复补 text 块
        let withText = try KimiPromptBuilder.contentBlocks(input: KimiPromptInput(
            text: "帮我改", skills: [KimiSkillRef(name: "commit")]
        ))
        #expect(withText.filter { $0["type"] as? String == "text" }.count == 1)
    }

    @Test("promptBody：PUT 不含 prompt_id，legacy 才含，delivery/skills/agent_id 精确")
    func promptBodies() throws {
        let input = KimiPromptInput(
            text: "运行测试",
            skills: [KimiSkillRef(name: "verify", path: "skills/verify.md", args: "--fast")],
            agentID: "sess-1::agent-7"
        )
        let putBody = try KimiPromptBuilder.promptBody(
            promptID: "p-123_AB", input: input, delivery: "steer"
        )
        #expect(putBody["prompt_id"] == nil)
        #expect(putBody["delivery"] as? String == "steer")
        #expect(putBody["agent_id"] as? String == "agent-7", "不能把 sess::a1 发给服务器")
        #expect(putBody["content"] != nil)

        let skills = try #require(putBody["skills"] as? [[String: Any]])
        #expect(skills.count == 1)
        #expect(NSDictionary(dictionary: skills[0]).isEqual(NSDictionary(dictionary: [
            "name": "verify", "path": "skills/verify.md", "args": "--fast",
        ])))

        let legacy = try KimiPromptBuilder.promptBody(
            promptID: "p-123_AB", input: input, delivery: nil, legacyIncludePromptID: true
        )
        #expect(legacy["prompt_id"] as? String == "p-123_AB")
        #expect(legacy["delivery"] == nil)

        let plainAgent = try KimiPromptBuilder.promptBody(
            promptID: "abc", input: KimiPromptInput(text: "hi", agentID: "a1")
        )
        #expect(plainAgent["agent_id"] as? String == "a1")
        #expect(plainAgent["skills"] == nil)

        // agentID 含 :: 但结尾是 main 也不把 :: 发出
        let mainScoped = try KimiPromptBuilder.promptBody(
            promptID: "abc", input: KimiPromptInput(text: "hi", agentID: "sess-1::main")
        )
        #expect(!(mainScoped["agent_id"] as? String ?? "").contains("::"))

        // includeSkillsAndAgent == false 时不带 skills 和 agent_id
        let excluded = try KimiPromptBuilder.promptBody(
            promptID: "abc", input: input, includeSkillsAndAgent: false
        )
        #expect(excluded["skills"] == nil)
        #expect(excluded["agent_id"] == nil)
    }

    @Test("prompt_id 与 delivery 本地校验")
    func promptIDValidation() throws {
        for bad in ["", "has space", "a/b", "中文id", "x".appending(String(repeating: "a", count: 128)), "abc\n"] {
            let badID = bad == "abc\n" ? "abc\n" : bad
            let err = try? KimiPromptBuilder.promptBody(
                promptID: badID, input: KimiPromptInput(text: "hi")
            )
            #expect(err == nil, "非法 prompt_id 不应通过: \(bad.debugDescription)")
        }
        // 128 位合法、下划线/短横线合法
        let maxID = String(repeating: "a", count: 128)
        let maxBody = try KimiPromptBuilder.promptBody(promptID: maxID, input: KimiPromptInput(text: "hi"))
        #expect(maxBody["prompt_id"] == nil)
        let okBody = try KimiPromptBuilder.promptBody(promptID: "A_b-1", input: KimiPromptInput(text: "hi"))
        #expect(!okBody.isEmpty)

        let invalidDelivery = try? KimiPromptBuilder.promptBody(promptID: "ok", input: KimiPromptInput(text: "hi"), delivery: "invalid")
        #expect(invalidDelivery == nil)
    }

    @Test("KimiPromptReceipt 解码 submit 回执、legacy PromptItem 及计算属性语义")
    func receiptDecoding() throws {
        let submitJSON = """
        {"prompt_id":"p1","user_message_id":"u1","content":[],"created_at":"2026-12-24T00:00:00Z",
         "status":"queued","accepted_as":"queue","submitted":true}
        """.data(using: .utf8)!
        let r1 = try KimiPromptReceipt(jsonData: submitJSON)
        #expect(r1.promptID == "p1" && r1.userMessageId == "u1")
        #expect(r1.acceptedAs == "queue" && r1.status == "queued" && r1.submitted == true)
        #expect(r1.isQueued)
        #expect(!r1.wasAborted)
        #expect(!r1.isBlockedOrFailed)

        // legacy PromptItem（GET /prompts）：无 accepted_as/submitted，submitted 保持 nil，wasAborted == false
        let legacyJSON = """
        {"prompt_id":"p2","user_message_id":"u2","status":"running","content":[],"created_at":"2026-12-24T00:00:00Z"}
        """.data(using: .utf8)!
        let r2 = try KimiPromptReceipt(jsonData: legacyJSON)
        #expect(r2.promptID == "p2" && r2.submitted == nil && r2.acceptedAs == nil)
        #expect(!r2.wasAborted)
        #expect(!r2.isQueued)

        // legacy queued status
        let legacyQueued = try KimiPromptReceipt(jsonData: Data(#"{"prompt_id":"p3","status":"queued"}"#.utf8))
        #expect(legacyQueued.isQueued)

        // aborted 回执
        let aborted = try KimiPromptReceipt(jsonData: Data(#"{"prompt_id":"p4","submitted":false,"aborted":true}"#.utf8))
        #expect(aborted.wasAborted)

        // held worktree 暂存
        let held = try KimiPromptReceipt(jsonData: Data(#"{"prompt_id":"p5","submitted":true,"held":true,"status":"queued"}"#.utf8))
        #expect(held.isQueued)
        #expect(held.held == true)

        // blocked / failed
        let blocked = try KimiPromptReceipt(jsonData: Data(#"{"prompt_id":"p6","status":"blocked","submitted":true}"#.utf8))
        #expect(blocked.isBlockedOrFailed && !blocked.wasAborted)
        let failed = try KimiPromptReceipt(jsonData: Data(#"{"prompt_id":"p7","status":"failed"}"#.utf8))
        #expect(failed.isBlockedOrFailed)

        // turn_id 与 Decodable、Codable 往返、非 JSON 抛错
        let withTurn = try JSONDecoder().decode(
            KimiPromptReceipt.self,
            from: Data(#"{"prompt_id":"p8","turn_id":"turn-8","accepted_as":"turn"}"#.utf8)
        )
        #expect(withTurn.turnID == "turn-8")
        let encoded = try JSONEncoder().encode(withTurn)
        let roundTripped = try JSONDecoder().decode(KimiPromptReceipt.self, from: encoded)
        #expect(roundTripped == withTurn)
        let badDecode = try? KimiPromptReceipt(jsonData: Data("not json".utf8))
        #expect(badDecode == nil)

        // 直接传 HTTP 原始响应信封（带 code/msg/data 包装）也能取出内层回执
        let envelope = try KimiPromptReceipt(jsonData: Data(
            #"{"code":0,"msg":"success","data":{"prompt_id":"p-env","accepted_as":"queue","submitted":true}}"#.utf8
        ))
        #expect(envelope.promptID == "p-env" && envelope.isQueued)

        // mime 为空串时默认 image/jpeg
        let defaultMime = try KimiPromptBuilder.contentBlocks(input: KimiPromptInput(
            images: [KimiPromptImage(data: Data([1]), mime: "")]
        ))
        #expect(source(of: defaultMime[0])?["media_type"] as? String == "image/jpeg")
    }
}
