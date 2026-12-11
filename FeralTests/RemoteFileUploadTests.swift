import Foundation
import Testing

@testable import Feral

@Suite("远程文件上传", .serialized)
struct RemoteFileUploadTests {
    private let server = RemoteServer(name: "Mac", url: "http://192.168.1.2:4096", token: "tok")

    @Test("文件名清洗")
    func sanitizesName() {
        #expect(RemoteFileUpload.sanitizedName("a/b:c.txt") == "a_b_c.txt")
        #expect(RemoteFileUpload.sanitizedName("训练 计划.md") == "训练 计划.md")
    }

    @Test("目标路径带 uuid 目录")
    func buildsTargetPath() {
        let id = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!
        #expect(
            RemoteFileUpload.targetPath(tmp: "/tmp/oc", name: "a.txt", id: id)
                == "/tmp/oc/uploads/00000000-0000-0000-0000-000000000001/a.txt"
        )
    }

    @Test("octet-stream 上传并返回服务端路径")
    func uploads() async throws {
        let source = FileManager.default.temporaryDirectory
            .appendingPathComponent("feral-upload-\(UUID().uuidString).txt")
        try Data("hello".utf8).write(to: source)
        defer { try? FileManager.default.removeItem(at: source) }

        MockRemoteServer.respond { request in
            #expect(request.httpMethod == "POST")
            #expect(request.url?.path == "/api/experimental/fs/write")
            #expect(request.value(forHTTPHeaderField: "Content-Type") == "application/octet-stream")
            let components = try #require(URLComponents(url: request.url!, resolvingAgainstBaseURL: false))
            let query = Dictionary(uniqueKeysWithValues: (components.queryItems ?? []).map { ($0.name, $0.value ?? "") })
            #expect(query["location[directory]"] == "/repo")
            #expect(query["path"]?.hasPrefix("/tmp/oc/uploads/") == true)
            #expect(query["path"]?.hasSuffix("/a.txt") == true)
            return (200, Data(#"{"data":{"path":"/tmp/oc/uploads/x/a.txt"}}"#.utf8))
        }

        let client = RemoteClient(session: MockRemoteServer.session())
        let path = try await client.uploadFile(
            server: server, directory: "/repo", sourceURL: source,
            name: "a.txt", tmp: "/tmp/oc", progress: { _ in }
        )
        #expect(path == "/tmp/oc/uploads/x/a.txt")
    }
}
