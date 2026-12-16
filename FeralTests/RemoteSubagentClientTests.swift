import Foundation
import Testing

@testable import Feral

@Suite("远程子代理 REST 客户端", .serialized)
struct RemoteSubagentClientTests {
    private let server = RemoteServer(name: "Mac", url: "http://192.168.1.2:4096", token: "tok")

    private func client() -> RemoteClient {
        RemoteClient(session: MockRemoteServer.session())
    }

    @Test("childSessions 查询 parentID 并过滤自引用")
    func childSessionsQuery() async throws {
        MockRemoteServer.respond { request in
            #expect(request.url?.path == "/api/session")
            let query = request.url?.query ?? ""
            #expect(query.contains("parentID=root"))
            #expect(query.contains("order=desc"))
            #expect(query.contains("limit=100"))
            return (200, Data(#"""
            {"data":[
              {"id":"root","projectID":"p","title":"Root","time":{"updated":1730000000000},"location":{"directory":"/a"},"parentID":"root"},
              {"id":"child","projectID":"p","title":"Child","time":{"updated":1730000000000},"location":{"directory":"/a"},"parentID":"root","agent":"explore"}
            ]}
            """#.utf8))
        }

        let children = try await client().childSessions(server: server, parentID: "root")

        #expect(children.map(\.id) == ["child"])
        #expect(children.first?.agent == "explore")
        #expect(children.first?.parentID == "root")
    }

    @Test("REST 工具只给 task / subagent 填子代理字段")
    func decodesSubagentToolFields() async throws {
        MockRemoteServer.json(#"""
        {"data":[{"id":"m1","type":"assistant","content":[
          {"type":"tool","id":"t1","name":"task","state":{
            "status":"completed",
            "content":[{"type":"text","text":"done"}],
            "metadata":{"sessionID":"child-1"},
            "input":{"description":"查登录流程","agent":"explore"}
          }},
          {"type":"tool","id":"t2","name":"subagent","state":{
            "status":"running",
            "metadata":{"sessionID":"child-2"},
            "input":{"description":"修复失败测试","subagent_type":"fixer"}
          }},
          {"type":"tool","id":"t3","name":"bash","state":{
            "status":"completed",
            "metadata":{"sessionID":"not-a-subagent"},
            "input":{"description":"不该解析","agent":"bash"}
          }}
        ]}]}
        """#)

        let page = try await client().messagesPage(server: server, sessionID: "root", cursor: nil)
        let tools = try #require(page.messages.first?.tools)
        let task = try #require(tools.first { $0.id == "t1" })
        let subagent = try #require(tools.first { $0.id == "t2" })
        let bash = try #require(tools.first { $0.id == "t3" })

        #expect(task.isSubagentCall)
        #expect(task.subagentSessionID == "child-1")
        #expect(task.subagentAgent == "explore")
        #expect(task.subagentDescription == "查登录流程")
        #expect(subagent.subagentSessionID == "child-2")
        #expect(subagent.subagentAgent == "fixer")
        #expect(subagent.subagentDescription == "修复失败测试")
        #expect(bash.subagentSessionID == nil)
        #expect(bash.subagentAgent == nil)
        #expect(bash.subagentDescription == nil)
    }
}
