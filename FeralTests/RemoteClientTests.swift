import Foundation
import Testing

@testable import Feral

@Suite("远程 OpenCode 客户端", .serialized)
struct RemoteClientTests {
    private func client() -> RemoteClient {
        RemoteClient(session: MockRemoteServer.session())
    }

    private func link(_ urls: String...) -> OpenCodePairingLink {
        let json = #"{"code":"abc","urls":[\#(urls.map { "\"\($0)\"" }.joined(separator: ","))]}"#
        return OpenCodePairingLink.decode(json)!
    }

    @Test("配对：两个地址并发，第一个 200 胜出")
    func redeemsFirstReachable() async throws {
        MockRemoteServer.respond { request in
            let host = request.url?.host
            if host == "192.168.1.2" { return (500, Data("no".utf8)) }
            if host == "100.64.0.2" {
                if request.url?.path == "/auth/connect/abc" {
                    return (200, Data(#"{"token":"tok","device":{"name":"MacBook"}}"#.utf8))
                }
                return (200, Data(#"{"version":"1","pid":1,"urls":["http://100.64.0.2:4096"]}"#.utf8))
            }
            return (404, Data())
        }

        let server = try await client().redeemPairing(link(
            "http://192.168.1.2:4096", "http://100.64.0.2:4096"
        ))

        #expect(server.url == "http://100.64.0.2:4096")
        #expect(server.token == "tok")
        #expect(server.name == "MacBook")
    }

    @Test("配对码 401 与 404 给不同错误")
    func redemptionErrors() async throws {
        MockRemoteServer.json(#"{"error":{"message":"used"}}"#, status: 401)
        do {
            _ = try await client().redeemPairing(link("http://192.168.1.2:4096"))
            Issue.record("401 不该成功")
        } catch let error as RemoteError {
            #expect(error.statusCode == 401)
            #expect(error.message.contains("过期"))
        }

        MockRemoteServer.json("", status: 404)
        do {
            _ = try await client().redeemPairing(link("http://192.168.1.2:4096"))
            Issue.record("404 不该成功")
        } catch let error as RemoteError {
            #expect(error.statusCode == 404)
            #expect(error.message.contains("不支持配对"))
        }
    }

    @Test("SSE 每条 data 行直接解码，不依赖空行")
    func streamsDataLines() async throws {
        MockRemoteServer.respond { _ in
            (200, Data(#"data: {"type":"session.text.delta","data":{"sessionID":"s","assistantMessageID":"m","ordinal":0,"delta":"你好"}}"#.utf8))
        }
        let server = RemoteServer(name: "Mac", url: "http://192.168.1.2:4096", token: "tok")

        var received: [RemoteEvent] = []
        for try await event in client().events(server: server) {
            received.append(event)
        }

        #expect(received == [.textDelta(sessionID: "s", messageID: "m", ordinal: 0, delta: "你好")])
    }

    @Test("请求带 Basic opencode:token 和 UA")
    func sendsAuthHeaders() async throws {
        MockRemoteServer.json(#"{"data":[]}"#)
        let server = RemoteServer(name: "Mac", url: "http://192.168.1.2:4096", token: "tok")

        _ = try await client().sessions(server: server)

        let request = try #require(MockRemoteServer.lastRequest)
        #expect(request.url?.path == "/api/session")
        #expect(request.value(forHTTPHeaderField: "User-Agent") == "Feral/0.1.0")
        let expected = "Basic " + Data("opencode:tok".utf8).base64EncodedString()
        #expect(request.value(forHTTPHeaderField: "Authorization") == expected)
    }

    @Test("消息按时间升序返回（最新在最后）")
    func messagesAscending() async throws {
        MockRemoteServer.json(#"""
        {"data":[{"id":"m3","type":"user","text":"3"},{"id":"m2","type":"user","text":"2"},{"id":"m1","type":"user","text":"1"}]}
        """#)
        let server = RemoteServer(name: "Mac", url: "http://192.168.1.2:4096", token: "tok")

        let messages = try await client().messages(server: server, sessionID: "s1")

        #expect(messages.map(\.id) == ["m1", "m2", "m3"])
    }

    @Test("消息首页带 order=desc，翻页带 cursor，并解出下一页游标")
    func messagesPageUsesCursor() async throws {
        MockRemoteServer.json(#"""
        {"data":[{"id":"m2","type":"user","text":"2"},{"id":"m1","type":"user","text":"1"}],"cursor":{"next":"c1"}}
        """#)
        let server = RemoteServer(name: "Mac", url: "http://192.168.1.2:4096", token: "tok")

        let page = try await client().messagesPage(server: server, sessionID: "s1", cursor: nil)

        #expect(page.messages.map(\.id) == ["m1", "m2"])
        #expect(page.nextCursor == "c1")
        let firstQuery = try #require(MockRemoteServer.lastRequest?.url?.query)
        #expect(firstQuery.contains("order=desc"))
        #expect(!firstQuery.contains("cursor="))

        _ = try await client().messagesPage(server: server, sessionID: "s1", cursor: "c1")
        let nextQuery = try #require(MockRemoteServer.lastRequest?.url?.query)
        #expect(nextQuery.contains("cursor=c1"))
        #expect(!nextQuery.contains("order=desc"))
    }

    @Test("assistant 消息解出模型、agent 和耗时")
    func decodesTurnMetadata() async throws {
        MockRemoteServer.json(#"""
        {"data":[{"id":"m1","type":"assistant","content":[],
          "model":{"id":"deepseek-v4.1-flash","providerID":"opencode-go","variant":"high"},
          "agent":"build",
          "time":{"created":1700000000000,"completed":1700000375000}}]}
        """#)
        let server = RemoteServer(name: "Mac", url: "http://192.168.1.2:4096", token: "tok")

        let page = try await client().messagesPage(server: server, sessionID: "s1", cursor: nil)
        let message = try #require(page.messages.first)

        #expect(message.model?.modelID == "deepseek-v4.1-flash")
        #expect(message.model?.providerID == "opencode-go")
        #expect(message.model?.variant == "high")
        #expect(message.agent == "build")
        #expect(message.durationMilliseconds == 375_000)
    }

    @Test("从最新 assistant 消息解出 context 用量与模型")
    func decodesContextUsage() async throws {
        MockRemoteServer.json(#"""
        {"data":[
          {"id":"m3","type":"assistant","model":{"id":"kimi-k3","providerID":"opencode-go"},
           "tokens":{"input":100,"output":20,"reasoning":5,"cache":{"read":10,"write":2}},"content":[]},
          {"id":"m2","type":"assistant","model":{"id":"old","providerID":"p"},
           "tokens":{"input":1,"output":1,"reasoning":0,"cache":{"read":0,"write":0}},"content":[]}
        ]}
        """#)
        let server = RemoteServer(name: "Mac", url: "http://192.168.1.2:4096", token: "tok")

        let page = try await client().messagesPage(server: server, sessionID: "s1", cursor: nil)

        #expect(page.contextUsage?.tokens == 137)
        #expect(page.contextUsage?.modelProviderID == "opencode-go")
        #expect(page.contextUsage?.modelID == "kimi-k3")
    }

    @Test("模型列表解出 context 上限")
    func decodesModelContextLimit() async throws {
        MockRemoteServer.json(#"""
        {"data":[{"id":"kimi-k3.1-pro","modelID":"kimi-k3","providerID":"opencode-go","name":"Kimi","enabled":true,"limit":{"context":200000}}]}
        """#)
        let server = RemoteServer(name: "Mac", url: "http://192.168.1.2:4096", token: "tok")

        let models = try await client().models(server: server, directory: "/work/feral")

        #expect(models.first?.contextLimit == 200_000)
        #expect(models.first?.catalogID == "kimi-k3.1-pro")
        let query = try #require(MockRemoteServer.lastRequest?.url?.query)
        #expect(query.contains("location%5Bdirectory%5D=/work/feral"))
    }

    @Test("session 列表解出 working / unread 所需字段")
    func decodesSessions() async throws {
        MockRemoteServer.json(#"""
        {"data":[{"id":"s1","projectID":"p1","title":"修 bug","time":{"updated":1730000000000,"idle":1730000000500,"viewed":1730000000000},"location":{"directory":"/tmp/project"},"model":{"id":"m","providerID":"openai"},"parentID":null}]}
        """#)
        let server = RemoteServer(name: "Mac", url: "http://192.168.1.2:4096", token: "tok")

        let sessions = try await client().sessions(server: server)

        #expect(sessions.count == 1)
        #expect(sessions[0].id == "s1")
        #expect(sessions[0].title == "修 bug")
        #expect(sessions[0].directory == "/tmp/project")
        #expect(sessions[0].isUnread)
        #expect(sessions[0].model == "openai/m")
    }

    @Test("prompt 把图片内联成 data URL")
    func promptEncodesImages() async throws {
        MockRemoteServer.json("", status: 200)
        let server = RemoteServer(name: "Mac", url: "http://192.168.1.2:4096", token: "tok")
        let image = RemoteImage(id: "img-1", data: Data([1, 2, 3]), mime: "image/jpeg", name: "a.jpg")

        try await client().prompt(
            server: server, sessionID: "s1", text: "", images: [image],
            files: [], delivery: nil, messageID: "msg_1"
        )

        let body = try #require(MockRemoteServer.lastRequest?.bodyData)
        let json = try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any])
        let files = try #require(json["files"] as? [[String: Any]])
        #expect(files.first?["uri"] as? String
                == "data:image/jpeg;base64,\(Data([1, 2, 3]).base64EncodedString())")
        #expect(files.first?["name"] as? String == "a.jpg")
        #expect(json["text"] as? String == "")
    }

    @Test("user 消息从 files 解出图片")
    func decodesUserImages() async throws {
        MockRemoteServer.json(#"""
        {"data":[{"id":"m1","type":"user","text":"","files":[
          {"mime":"image/jpeg","data":"AQID","name":"a.jpg"},
          {"mime":"image/png","uri":"data:image/png;base64,BAU=","name":"b.png"},
          {"mime":"image/webp","source":{"uri":"data:image/webp;base64,Bgc="},"name":"c.webp"}
        ]}]}
        """#)
        let server = RemoteServer(name: "Mac", url: "http://192.168.1.2:4096", token: "tok")

        let messages = try await client().messages(server: server, sessionID: "s1")

        #expect(messages.first?.images.map(\.data) == [Data([1, 2, 3]), Data([4, 5]), Data([6, 7])])
        #expect(messages.first?.images.map(\.mime) == ["image/jpeg", "image/png", "image/webp"])
    }

    @Test("空 data、非图片 mime 不产生图片；空 data 会回退到 uri")
    func skipsEmptyImageData() async throws {
        MockRemoteServer.json(#"""
        {"data":[
          {"id":"m1","type":"user","text":"","files":[{"mime":"image/jpeg","data":""}]},
          {"id":"m2","type":"user","text":"","files":[{"mime":"text/plain","data":"AQID"}]},
          {"id":"m3","type":"user","text":"","files":[
            {"mime":"image/jpeg","data":"","uri":"data:image/jpeg;base64,AQID"}
          ]}
        ]}
        """#)
        let server = RemoteServer(name: "Mac", url: "http://192.168.1.2:4096", token: "tok")

        let messages = try await client().messages(server: server, sessionID: "s1")
        let byID = Dictionary(uniqueKeysWithValues: messages.map { ($0.id, $0) })

        #expect(byID["m1"]?.images.isEmpty == true)
        #expect(byID["m2"]?.images.isEmpty == true)
        #expect(byID["m3"]?.images.map(\.data) == [Data([1, 2, 3])])
    }

    @Test("session diff 带 from 和 context，过滤已删除文件")
    func sessionDiffFiles() async throws {
        MockRemoteServer.json(#"""
        {"data":[
          {"file":"out/report.pdf","patch":"","additions":1,"deletions":0,"status":"added"},
          {"file":"out/old.png","patch":"","additions":0,"deletions":1,"status":"deleted"},
          {"file":"out/deck.pptx","status":"modified"}
        ]}
        """#)
        let server = RemoteServer(name: "Mac", url: "http://192.168.1.2:4096", token: "tok")

        let files = try await client().sessionDiffFiles(
            server: server, sessionID: "s1", from: "u1"
        )

        #expect(files == ["out/report.pdf", "out/deck.pptx"])
        let request = try #require(MockRemoteServer.lastRequest)
        #expect(request.url?.path == "/api/session/s1/diff")
        let query = request.url?.query ?? ""
        #expect(query.contains("from=u1"))
        #expect(query.contains("context=0"))
    }

    @Test("URLSession 取消抛 CancellationError，不包装成网络错误")
    func cancellationIsNotNetworkError() async {
        MockRemoteServer.respond { _ in throw URLError(.cancelled) }
        let server = RemoteServer(name: "Mac", url: "http://192.168.1.2:4096", token: "tok")

        do {
            _ = try await client().sessions(server: server)
            Issue.record("取消应该抛错")
        } catch {
            #expect(error is CancellationError)
            #expect(!(error is RemoteError))
        }
    }
}

private extension URLRequest {
    /// URLSession 会把 httpBody 转成 stream，测试两种形态都要能取到。
    var bodyData: Data? {
        if let httpBody { return httpBody }
        guard let httpBodyStream else { return nil }
        httpBodyStream.open()
        defer { httpBodyStream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while httpBodyStream.hasBytesAvailable {
            let read = httpBodyStream.read(&buffer, maxLength: buffer.count)
            guard read > 0 else { break }
            data.append(contentsOf: buffer[..<read])
        }
        return data
    }
}
