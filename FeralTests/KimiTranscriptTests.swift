import Foundation
import KimiKit
import Testing

@testable import Feral

@Suite("Kimi 轮次桥接映射", .serialized)
struct KimiTranscriptTests {
    private func client() -> KimiClient {
        let auth = KimiAuthStore(
            http: TestKimiAuthHTTP(),
            credentials: TestKimiCredentialStore(testKimiCredential()),
            deviceID: "test-device"
        )
        return KimiClient(
            server: testKimiServer(),
            auth: auth,
            session: MockRemoteServer.session(),
            transport: FakeKimiTransport()
        )
    }

    private var turnJSON: String {
        #"""
        {"turn_id":"t1","ordinal":3,"kind":"agent","status":"ended","outcome":"completed",
         "started_at":"2026-12-09T01:00:00.000Z","ended_at":"2026-12-09T01:00:01.200Z","duration_ms":1200,
         "items":[
          {"type":"user_message","item_id":"u1","step_index":0,"text":"看一下",
           "prompt_ids":["p1"],"placement":"opener","origin":{"kind":"user"},
           "attachments":[],"skills":[],"status":"ended","created_at":"2026-12-09T01:00:00.000Z"},
          {"type":"reasoning","item_id":"r1","step_index":0,"text":"先跑命令",
           "status":"ended","created_at":"2026-12-09T01:00:00.100Z"},
          {"type":"tool_call","item_id":"tool1","step_index":0,"name":"Bash",
           "status":"ended","outcome":"completed","display":{"kind":"command","command":"git status"},
           "input":{"command":"git status"},"output":"clean",
           "started_at":"2026-12-09T01:00:00.200Z","ended_at":"2026-12-09T01:00:00.300Z"},
          {"type":"assistant_message","item_id":"a1","step_index":0,"text":"干净",
           "status":"ended","created_at":"2026-12-09T01:00:00.900Z"}
         ]}
        """#
    }

    @Test("一个 step 合成一条 assistant 消息且 id/sourceTurnID/completed 与 reducer 一致")
    func mapsTurn() throws {
        let turn = try JSONDecoder().decode(KimiTurn.self, from: Data(turnJSON.utf8))
        let messages = KimiBridgeMapper.messages(from: [turn], rootSessionID: "s1")

        #expect(messages.map(\.role) == [.user, .assistant])
        #expect(messages[0].text == "看一下")
        #expect(messages[0].canUndo)
        #expect(messages[1].id == "t1:step:0")
        #expect(messages[1].sourceTurnID == "t1")
        #expect(messages[1].text == "干净")
        #expect(messages[1].reasoning == "先跑命令")
        #expect(messages[1].tools.first?.name == "Bash")
        #expect(messages[1].tools.first?.input?.contains("git status") == true)
        #expect(messages[1].tools.first?.output == "clean")

        // completedMilliseconds 非 nil → RemoteTurn.isFinished 成立
        #expect(messages[1].completedMilliseconds != nil)
        let entries = RemoteTranscriptEntry.rows(from: messages)
        guard case let .turn(remoteTurn)? = entries.last else {
            Issue.record("应聚合成 RemoteTurn"); return
        }
        #expect(remoteTurn.isFinished)
        #expect(remoteTurn.durationMilliseconds == 1_200)
    }

    @Test("历史图片是 data URL 时直接解码")
    func mapsInlineImage() throws {
        let json = #"""
        {"turn_id":"t3","ordinal":5,"kind":"agent","status":"ended","outcome":"completed",
         "items":[
          {"type":"user_message","item_id":"u2","step_index":0,"text":"看图",
           "attachments":[{"kind":"image","file_id":null,
                           "url":"data:image/png;base64,AQID",
                           "name":"a.png","media_type":"image/png"}],
           "prompt_ids":["p2"],"origin":{"kind":"user"},"status":"ended",
           "created_at":"2026-12-09T01:00:00.000Z"}
         ]}
        """#
        let turn = try JSONDecoder().decode(KimiTurn.self, from: Data(json.utf8))
        let image = try #require(KimiBridgeMapper.messages(from: [turn], rootSessionID: "s1").first?.images.first)
        #expect(image.data == Data([1, 2, 3]))
        #expect(image.mime == "image/png")
    }

    @Test("编辑工具生成真 LCS diff 与文件，Write 填 writeContent")
    func mapsDiff() throws {
        let json = #"""
        {"turn_id":"t2","ordinal":4,"kind":"agent","status":"ended","outcome":"completed",
         "items":[
          {"type":"tool_call","item_id":"tool2","step_index":0,"name":"Edit",
           "status":"ended","outcome":"completed",
           "display":{"kind":"file_io","operation":"edit","path":"src/A.swift",
                      "before":"keep\nold\nend","after":"keep\nnew\nend"},
           "input":{"path":"src/A.swift"},"output":"ok",
           "started_at":"2026-12-09T01:00:00.000Z","ended_at":"2026-12-09T01:00:00.100Z"},
          {"type":"tool_call","item_id":"tool3","step_index":1,"name":"Write",
           "status":"ended","outcome":"completed",
           "display":{"kind":"file_io","operation":"write","path":"src/B.swift","content":"abc"},
           "input":{"path":"src/B.swift","content":"abc"},"output":"ok"}
         ]}
        """#
        let turn = try JSONDecoder().decode(KimiTurn.self, from: Data(json.utf8))
        let messages = KimiBridgeMapper.messages(from: [turn], rootSessionID: "s1")
        let tool = try #require(messages.first { $0.tools.contains { $0.name == "Edit" } }?.tools.first)
        #expect(tool.files == ["src/A.swift"])
        #expect(tool.changedFiles == ["src/A.swift"])
        #expect(tool.diff?.contains("-old") == true)
        #expect(tool.diff?.contains("+new") == true)
        #expect(tool.diff?.contains(" keep") == true, "LCS 应保留公共行为上下文而非全删全增伪 diff")

        let writeTool = try #require(messages.flatMap(\.tools).first { $0.name == "Write" })
        #expect(writeTool.writeContent == "abc")
    }

    @Test("只读文件保留展示路径，但不算本轮产出")
    func mapsReadOnlyFile() throws {
        let json = #"""
        {"turn_id":"t5","ordinal":7,"kind":"agent","status":"ended","outcome":"completed",
         "items":[
          {"type":"tool_call","item_id":"tool5","step_index":0,"name":"Read",
           "status":"ended","outcome":"completed",
           "display":{"kind":"file_io","operation":"read","path":"docs/a.md"},
           "input":{"path":"docs/a.md"},"output":"# A",
           "started_at":"2026-12-09T01:00:00.000Z","ended_at":"2026-12-09T01:00:00.100Z"}
         ]}
        """#
        let turn = try JSONDecoder().decode(KimiTurn.self, from: Data(json.utf8))
        let tool = try #require(KimiBridgeMapper.messages(from: [turn], rootSessionID: "s1").first?.tools.first)
        #expect(tool.files == ["docs/a.md"])
        #expect(tool.changedFiles.isEmpty)
    }

    @Test("工具输出为字符串时不丢时间戳，工具 output/error 独立分离")
    func structuredOutputAndMissingDates() throws {
        let json = #"""
        {"turn_id":"t4","ordinal":6,"kind":"agent","status":"ended","outcome":"completed",
         "items":[
          {"type":"tool_call","item_id":"tool4","step_index":0,"name":"TodoList",
           "status":"ended","outcome":"completed","display":{"kind":"todo_list"},
           "input":{},"output":"{\"todos\":[{\"title\":\"A\",\"status\":\"pending\"}]}",
           "ended_at":"2026-12-09T01:00:00.100Z"},
          {"type":"tool_call","item_id":"tool5","step_index":1,"name":"Bash",
           "status":"failed","outcome":"failed","error":"boom stderr",
           "output":"partial stdout","display":{"kind":"command","command":"false"}}
         ]}
        """#
        let turn = try JSONDecoder().decode(KimiTurn.self, from: Data(json.utf8))
        let messages = KimiBridgeMapper.messages(from: [turn], rootSessionID: "s1")
        let todoMsg = try #require(messages.first { $0.tools.contains { $0.name == "TodoList" } })
        #expect(todoMsg.tools.first?.output?.contains("todos") == true)
        #expect(todoMsg.createdMilliseconds == nil)

        let failedTool = try #require(messages.flatMap(\.tools).first { $0.name == "Bash" })
        #expect(failedTool.status == .failed)
        #expect(failedTool.errorText == "boom stderr")
        #expect(failedTool.output == nil)
    }

    @Test("NotifyUser 进展卡映射为 .system 保留 kindHint 与标题，不混进 assistant 正文")
    func notifyUserMapsToSystem() throws {
        let json = #"""
        {"turn_id":"tn","ordinal":2,"kind":"agent","status":"ended","outcome":"completed",
         "items":[
          {"type":"assistant_message","item_id":"a-main","step_index":0,"text":"正式回答","status":"ended"},
          {"type":"tool_call","item_id":"nu1","step_index":1,"name":"NotifyUser","status":"ended","outcome":"completed",
           "input":{"title":"进展","message":"已跑完一半测试"},"output":"Update shown to the user."}
         ]}
        """#
        let turn = try JSONDecoder().decode(KimiTurn.self, from: Data(json.utf8))
        let mapped = KimiBridgeMapper.messages(from: [turn], rootSessionID: "s1")
        let notify = try #require(mapped.first { $0.kindHint == "notify_user" })
        #expect(notify.role == .system)
        #expect(notify.progressTitle == "进展")
        #expect(notify.text == "已跑完一半测试")
        let rows = RemoteTranscriptEntry.rows(from: mapped)
        let turnTexts = rows.compactMap { entry -> String? in
            if case let .turn(t) = entry { return t.text }
            return nil
        }
        #expect(turnTexts.allSatisfy { !$0.contains("已跑完一半测试") })
        #expect(turnTexts.contains("正式回答"))
    }

    @Test("stepMessageID 与 KimiTranscriptMapper 的实际 message id 一致")
    func stepMessageIDMatchesMapper() throws {
        let json = #"""
        {"turn_id":"tm","ordinal":2,"kind":"agent","status":"running",
         "items":[
          {"type":"user_message","item_id":"u1","step_index":0,"text":"go","origin":{"kind":"user"}},
          {"type":"reasoning","item_id":"r1","step_index":1,"text":"想"},
          {"type":"assistant_message","item_id":"a1","step_index":1,"text":"答"},
          {"type":"tool_call","item_id":"tc1","step_index":2,"name":"Bash","input":{"command":"ls"}},
          {"type":"user_message","item_id":"u2","text":"插话","placement":"steer","origin":{"kind":"user"}},
          {"type":"assistant_message","item_id":"a2","step_index":1,"text":"无序号相同 stepIndex 分段"}
         ]}
        """#
        let turn = try JSONDecoder().decode(KimiTurn.self, from: Data(json.utf8))
        let mapperIDs = Set(KimiTranscriptMapper.messages(from: [turn]).map(\.id))
        for itemID in ["r1", "a1", "tc1", "a2"] {
            let resolved = KimiBridgeMapper.stepMessageID(turn: turn, itemID: itemID)
            #expect(resolved != nil, "\(itemID) 应解析出 id")
            #expect(mapperIDs.contains(resolved ?? ""), "\(itemID) 的 id \(resolved ?? "nil") 必须在 mapper ids \(mapperIDs) 内")
        }
        #expect(KimiBridgeMapper.stepMessageID(turn: turn, itemID: "u1") == nil)
    }

    @Test("历史分页用 before_ordinal，结束清空游标")
    func paginatesTurns() async throws {
        let turn = turnJSON
        MockRemoteServer.respond { request in
            #expect(request.url?.path.contains("::") == false)
            let ordinal = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?
                .queryItems?.first(where: { $0.name == "before_ordinal" })?.value
            if ordinal == nil {
                return (200, Data((#"{"code":0,"msg":"success","data":{"turns":["# + turn + #"],"has_more":true}}"#).utf8))
            }
            return (200, Data(#"{"code":0,"msg":"success","data":{"turns":[],"has_more":false}}"#.utf8))
        }

        let client = client()
        let page = try await client.messagesPage(
            server: testKimiServer(), sessionID: "s1", cursor: nil
        )
        #expect(page.messages.map(\.id) == ["u1", "t1:step:0"])
        #expect(page.nextCursor == "3")

        _ = try await client.messagesPage(
            server: testKimiServer(), sessionID: "s1", cursor: page.nextCursor
        )
        let query = URLComponents(url: try #require(MockRemoteServer.lastRequest?.url), resolvingAgainstBaseURL: false)?
            .queryItems?.first(where: { $0.name == "before_ordinal" })?.value
        #expect(query == "3")
    }

    @Test("scoped 子代理分页 URL 用纯根与 agentID 绝不带 ::")
    func scopedTurnsPaginationCleanURL() async throws {
        MockRemoteServer.respond { request in
            #expect(request.url?.path == "/devices/dev-1/api/v1/sessions/s1/agents/child-9/turns")
            let ordinal = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?
                .queryItems?.first(where: { $0.name == "before_ordinal" })?.value
            #expect(ordinal == "8")
            return (200, Data(#"{"code":0,"data":{"has_more":true,"turns":[{"turn_id":"ct","ordinal":4,"items":[{"type":"assistant_message","item_id":"a","step_index":0,"text":"子回答"}]}]}}"#.utf8))
        }
        let client = client()
        let page = try await client.messagesPage(
            server: testKimiServer(), sessionID: "s1::child-9", cursor: "8"
        )
        #expect(page.nextCursor == "4")
        #expect(page.messages.first?.text == "子回答")
        #expect(page.messages.first?.sourceTurnID == "ct")
    }

    @Test("图片走 media 路径")
    func fetchesMedia() async throws {
        MockRemoteServer.respond { _ in (200, Data([9, 8, 7])) }
        let data = try await client().media(
            server: testKimiServer(), sessionID: "s1", fileID: "f1"
        )
        #expect(data == Data([9, 8, 7]))
        #expect(MockRemoteServer.lastRequest?.url?.path == "/devices/dev-1/api/v1/sessions/s1/media/f1")
    }
}
