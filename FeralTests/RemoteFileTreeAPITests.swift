import Foundation
import Testing

@testable import Feral

@Suite("远程文件树 API", .serialized)
struct RemoteFileTreeAPITests {
    private let server = RemoteServer(name: "Mac", url: "http://192.168.1.2:4096", token: "tok")

    private func client() -> RemoteClient {
        RemoteClient(session: MockRemoteServer.session())
    }

    @Test("info 解码 paths.tmp")
    func decodesInfoPaths() throws {
        let info = try JSONDecoder().decode(
            RemoteServerInfo.self,
            from: Data(#"{"version":"2.4.3","pid":1,"urls":[],"paths":{"tmp":"/tmp/oc"}}"#.utf8)
        )
        #expect(info.paths?.tmp == "/tmp/oc")
    }

    @Test("fs/find 递归列表")
    func findsFiles() async throws {
        MockRemoteServer.respond { request in
            #expect(request.url?.path == "/api/fs/find")
            let components = try #require(URLComponents(url: request.url!, resolvingAgainstBaseURL: false))
            let query = Dictionary(uniqueKeysWithValues: (components.queryItems ?? []).map { ($0.name, $0.value ?? "") })
            #expect(query["location[directory]"] == "/repo")
            #expect(query["query"] == "")
            #expect(query["limit"] == "5000")
            return (200, Data(#"{"location":{"directory":"/repo"},"data":[{"path":"src/","type":"directory"},{"path":"src/a.swift","type":"file"}]}"#.utf8))
        }

        let entries = try await client().findFiles(
            server: server, directory: "/repo", query: "", limit: 5000
        )
        #expect(entries.map(\.path) == ["src/", "src/a.swift"])
        #expect(entries[0].isDirectory)
    }

    @Test("fs/list 带 location，避免默认目录")
    func listsWithLocation() async throws {
        MockRemoteServer.respond { request in
            #expect(request.url?.path == "/api/fs/list")
            let components = try #require(URLComponents(url: request.url!, resolvingAgainstBaseURL: false))
            let query = Dictionary(uniqueKeysWithValues: (components.queryItems ?? []).map { ($0.name, $0.value ?? "") })
            #expect(query["location[directory]"] == "/repo")
            #expect(query["path"] == "/repo/docs")
            return (200, Data(#"{"location":{"directory":"/repo"},"data":[{"path":"docs/","type":"directory"}]}"#.utf8))
        }

        let listing = try await client().listDirectory(
            server: server, directory: "/repo", path: "/repo/docs"
        )
        #expect(listing.directory == "/repo")
        #expect(listing.entries.map(\.path) == ["docs/"])
    }

    @Test("Range 0-0 读取文件大小")
    func readsSize() async throws {
        MockRemoteServer.respond(headers: ["Content-Range": "bytes 0-0/19037"]) { request in
            #expect(request.value(forHTTPHeaderField: "Range") == "bytes=0-0")
            #expect(request.url?.path == "/api/fs/read/README.md")
            return (206, Data([0]))
        }

        let size = try await client().fileSize(
            server: server, directory: "/repo", path: "README.md"
        )
        #expect(size == 19037)
    }

    @Test("零字节文件大小")
    func readsZeroSize() async throws {
        MockRemoteServer.respond(headers: ["Content-Range": "bytes 0-0/0"]) { _ in
            (206, Data())
        }
        let size = try await client().fileSize(
            server: server, directory: "/repo", path: "empty.txt"
        )
        #expect(size == 0)
    }

    @Test("中文和空格路径只编码一次")
    func encodesCJKOnce() async throws {
        MockRemoteServer.respond { request in
            let url = request.url?.absoluteString ?? ""
            #expect(url.contains("%E8%AE%AD%E7%BB%83%20%E8%AE%A1%E5%88%92.md"))
            #expect(!url.contains("%25"))
            return (200, Data())
        }
        _ = try await client().readFileData(
            server: server, directory: "/repo", path: "docs/训练 计划.md"
        )
    }

    @Test("416 空文件仍能读到 0")
    func readsEmpty416() async throws {
        MockRemoteServer.respond(headers: ["Content-Range": "bytes */0"]) { _ in
            (416, Data())
        }
        let size = try await client().fileSize(
            server: server, directory: "/repo", path: "empty.txt"
        )
        #expect(size == 0)
    }

    @Test("200 忽略 Range 时不读整文件")
    func ignoresFullBody() async throws {
        MockRemoteServer.respond(headers: ["Content-Length": "100"]) { _ in
            (200, Data(repeating: 0, count: 100))
        }
        let size = try await client().fileSize(
            server: server, directory: "/repo", path: "big.bin"
        )
        #expect(size == nil)
    }

    @Test("读取原始二进制")
    func readsRawData() async throws {
        MockRemoteServer.respond { request in
            #expect(request.url?.path == "/api/fs/read/a.bin")
            return (200, Data([0x00, 0xFF]))
        }

        let data = try await client().readFileData(
            server: server, directory: "/repo", path: "a.bin"
        )
        #expect(data == Data([0x00, 0xFF]))
    }
}
