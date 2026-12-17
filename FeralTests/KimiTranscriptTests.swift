import Foundation
import Testing

@testable import Feral

@Suite("Kimi 轮次映射", .serialized)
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
            session: MockRemoteServer.session()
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

    @Test("一个 step 合成一条 assistant 消息")
    func mapsTurn() throws {
        let turn = try JSONDecoder().decode(
            KimiTurnDTO.self, from: Data(turnJSON.utf8)
        )
        let messages = KimiMapping.messages(turn: turn, sessionID: "s1")

        #expect(messages.map(\.role) == [.user, .assistant])
        #expect(messages[0].text == "看一下")
        #expect(messages[1].id == "t1:0")
        #expect(messages[1].text == "干净")
        #expect(messages[1].reasoning == "先跑命令")
        #expect(messages[1].tools.first?.name == "Bash")
        #expect(messages[1].tools.first?.input?.contains("git status") == true)
        #expect(messages[1].tools.first?.output == "clean")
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
        let turn = try JSONDecoder().decode(KimiTurnDTO.self, from: Data(json.utf8))
        let image = try #require(KimiMapping.messages(turn: turn, sessionID: "s1").first?.images.first)
        #expect(image.data == Data([1, 2, 3]))
        #expect(image.mime == "image/png")
    }

    @Test("编辑工具生成 diff 与文件")
    func mapsDiff() throws {
        let json = #"""
        {"turn_id":"t2","ordinal":4,"kind":"agent","status":"ended","outcome":"completed",
         "items":[
          {"type":"tool_call","item_id":"tool2","step_index":0,"name":"Edit",
           "status":"ended","outcome":"completed",
           "display":{"kind":"file_io","operation":"edit","path":"src/A.swift",
                      "before":"old","after":"new"},
           "input":{"path":"src/A.swift"},"output":"ok",
           "started_at":"2026-12-09T01:00:00.000Z","ended_at":"2026-12-09T01:00:00.100Z"}
         ]}
        """#
        let turn = try JSONDecoder().decode(KimiTurnDTO.self, from: Data(json.utf8))
        let tool = try #require(KimiMapping.messages(turn: turn, sessionID: "s1").first?.tools.first)
        #expect(tool.files == ["src/A.swift"])
        #expect(tool.changedFiles == ["src/A.swift"])
        #expect(tool.diff?.contains("-old") == true)
        #expect(tool.diff?.contains("+new") == true)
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
        let turn = try JSONDecoder().decode(KimiTurnDTO.self, from: Data(json.utf8))
        let tool = try #require(KimiMapping.messages(turn: turn, sessionID: "s1").first?.tools.first)
        #expect(tool.files == ["docs/a.md"])
        #expect(tool.changedFiles.isEmpty)
    }

    @Test("对象形式的工具输出与缺失时间戳")
    func structuredOutputAndMissingDates() throws {
        let json = #"""
        {"turn_id":"t4","ordinal":6,"kind":"agent","status":"ended","outcome":"completed",
         "items":[
          {"type":"tool_call","item_id":"tool4","step_index":0,"name":"TodoList",
           "status":"ended","outcome":"completed","display":{"kind":"todo_list"},
           "input":{},"output":{"todos":[{"title":"A","status":"pending"}]},
           "started_at":"2026-12-09T01:00:00.000Z","ended_at":"2026-12-09T01:00:00.100Z"}
         ]}
        """#
        let turn = try JSONDecoder().decode(KimiTurnDTO.self, from: Data(json.utf8))
        let message = try #require(KimiMapping.messages(turn: turn, sessionID: "s1").first)
        #expect(message.tools.first?.output?.contains("todos") == true)
        #expect(message.createdMilliseconds == nil)
    }

    @Test("历史分页用 before_ordinal，结束清空游标")
    func paginatesTurns() async throws {
        let turn = turnJSON
        MockRemoteServer.respond { request in
            let ordinal = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?
                .queryItems?.first(where: { $0.name == "before_ordinal" })?.value
            if ordinal == nil {
                return (200, Data((#"{"code":0,"msg":"success","data":{"turns":["# + turn + #"],"has_more":true}}"#).utf8))
            }
            return (200, Data(#"{"code":0,"msg":"success","data":{"turns":[],"has_more":false}}"#.utf8))
        }

        let page = try await client().messagesPage(
            server: testKimiServer(), sessionID: "s1", cursor: nil
        )
        #expect(page.messages.map(\.id) == ["u1", "t1:0"])
        #expect(page.nextCursor == "3")

        _ = try await client().messagesPage(
            server: testKimiServer(), sessionID: "s1", cursor: page.nextCursor
        )
        let query = URLComponents(url: try #require(MockRemoteServer.lastRequest?.url), resolvingAgainstBaseURL: false)?
            .queryItems?.first(where: { $0.name == "before_ordinal" })?.value
        #expect(query == "3")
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
