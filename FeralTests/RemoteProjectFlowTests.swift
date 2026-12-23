import Foundation
import Testing

@testable import Feral

@Suite("远程项目新建与目录浏览", .serialized)
@MainActor
struct RemoteProjectFlowTests {
    private func kimiClient() -> KimiClient {
        let auth = KimiAuthStore(
            http: TestKimiAuthHTTP(),
            credentials: TestKimiCredentialStore(testKimiCredential()),
            deviceID: "test-device"
        )
        return KimiClient(
            server: testKimiServer(), auth: auth, session: MockRemoteServer.session()
        )
    }

    private func makeStore(_ api: FakeRemoteAPI, server: RemoteServer) async -> RemoteMonitorStore {
        api.infoHandler = { _, _ in RemoteServerInfo(version: "1", pid: 1, urls: nil) }
        let root = RemoteSession(
            id: "s1", projectID: "p", title: "已有", directory: "/a",
            updatedAt: Date(timeIntervalSince1970: 1), idleMilliseconds: nil,
            viewedMilliseconds: nil, model: nil, parentID: nil
        )
        api.sessionsHandler = { _ in [root] }
        api.activeHandler = { _ in [] }
        api.eventsHandler = { _ in AsyncThrowingStream { _ in } }
        api.messagesHandler = { _, _, _ in RemoteMessagesPage(messages: []) }
        api.pendingHandler = { _, _, _ in RemotePendingRequests() }
        api.modelsHandler = { _, _ in [] }
        let store = RemoteMonitorStore(
            server: server, api: api, persistServer: { _ in }, sleep: { _ in }
        )
        await store.connect()
        return store
    }

    @Test("Kimi browseDirectories 命中 fs::browse 并解析目录项与上级")
    func kimiBrowseDirectories() async throws {
        MockRemoteServer.respond { request in
            #expect(request.url?.path.hasSuffix("/api/v1/fs::browse") == true)
            return (200, Data(#"{"code":0,"msg":"ok","data":{"path":"/Users/fitz/Apps","parent":"/Users/fitz","entries":[{"name":"demo","path":"/Users/fitz/Apps/demo","is_dir":true}]}}"#.utf8))
        }
        let page = try await kimiClient().browseDirectories(server: testKimiServer(), path: "/Users/fitz/Apps")
        #expect(page.path == "/Users/fitz/Apps")
        #expect(page.parentPath == "/Users/fitz")
        #expect(page.entries.map(\.path) == ["/Users/fitz/Apps/demo"])
        #expect(page.entries.map(\.isDirectory) == [true])
    }

    @Test("Kimi createDirectory 与 registerProject 请求参数正确")
    func kimiCreateAndRegister() async throws {
        MockRemoteServer.respond { request in
            let path = request.url?.path ?? ""
            let bodyData = MockRemoteServer.body(of: request) ?? Data()
            let body = (try? JSONSerialization.jsonObject(with: bodyData)) as? [String: Any]
            if path.hasSuffix("/api/v1/fs::mkdir") {
                #expect(request.httpMethod == "POST")
                #expect(body?["path"] as? String == "/Users/fitz/Apps/newproj")
                return (200, Data(#"{"code":0,"msg":"ok","data":{"path":"/Users/fitz/Apps/newproj"}}"#.utf8))
            }
            #expect(path.hasSuffix("/api/v1/workspaces"))
            #expect(body?["root"] as? String == "/Users/fitz/Apps/newproj")
            #expect(body?["name"] as? String == "新项目")
            #expect(body?["idempotency_key"] != nil)
            return (200, Data(#"{"code":0,"msg":"ok","data":{"id":"wm_12345678-abcd-abcd-abcd-1234567890ab","root":"/Users/fitz/Apps/newproj","name":"新项目","kind":"managed"}}"#.utf8))
        }
        let client = kimiClient()
        let created = try await client.createDirectory(server: testKimiServer(), path: "/Users/fitz/Apps/newproj")
        #expect(created == "/Users/fitz/Apps/newproj")
        let project = try await client.registerProject(
            server: testKimiServer(), root: "/Users/fitz/Apps/newproj", name: "新项目"
        )
        #expect(project.name == "新项目")
        #expect(project.directory == "/Users/fitz/Apps/newproj")
    }

    @Test("Store 新建 Kimi 项目先注册再建会话，已注册目录不重复注册")
    func storeCreateProjectFlow() async {
        let api = FakeRemoteAPI()
        let dir = "/Users/fitz/newproj"
        var registered: [(String, String?)] = []
        var projects = [RemoteProject(id: "p-old", name: "旧项目", directory: "/a")]
        api.projectsHandler = { _ in projects }
        api.registerProjectHandler = { _, root, name in
            registered.append((root, name))
            projects.append(RemoteProject(id: "p-new", name: name ?? "newproj", directory: root))
            return RemoteProject(id: "p-new", name: name ?? "newproj", directory: root)
        }
        api.createSessionHandler = { _, directory in
            RemoteSession(
                id: "s-new", projectID: "p-new", title: "新会话", directory: directory,
                updatedAt: .init(), idleMilliseconds: nil, viewedMilliseconds: nil,
                model: nil, parentID: nil
            )
        }

        let store = await makeStore(api, server: testKimiServer())
        let created = await store.createProjectAndSession(root: dir, name: "新项目")
        #expect(created?.directory == dir)
        #expect(registered.count == 1 && registered.first?.1 == "新项目")

        let again = await store.createProjectAndSession(root: dir, name: nil)
        #expect(again != nil)
        #expect(registered.count == 1)

        let failApi = FakeRemoteAPI()
        failApi.registerProjectHandler = { _, _, _ in throw RemoteError("路径不存在") }
        let failStore = await makeStore(failApi, server: testKimiServer())
        let failed = await failStore.createProjectAndSession(root: "/bad", name: nil)
        #expect(failed == nil)
        #expect(failStore.sessionActionError != nil)
    }

    @Test("Store 不使用项目与 OpenCode 目录浏览回退路径")
    func noProjectAndOpenCodeBrowse() async throws {
        let api = FakeRemoteAPI()
        api.browseDirectoriesHandler = { _, _ in
            RemoteDirectoryPage(path: "/Users/fitz", parentPath: "/", entries: [])
        }
        var sessionDirs: [String] = []
        api.createSessionHandler = { _, directory in
            sessionDirs.append(directory)
            return RemoteSession(
                id: "s-free", projectID: "", title: "", directory: directory,
                updatedAt: .init(), idleMilliseconds: nil, viewedMilliseconds: nil,
                model: nil, parentID: nil
            )
        }
        let store = await makeStore(api, server: testKimiServer())
        let created = await store.createSessionWithoutProject()
        #expect(created?.directory == "/Users/fitz")
        #expect(sessionDirs == ["/Users/fitz"])

        MockRemoteServer.json(#"""
        {"location":{"directory":"/Users/fitz"},"data":[
          {"path":"Apps","type":"directory"},
          {"path":"note.txt","type":"file"},
          {"path":"/Users/fitz/Repo","type":"directory"}
        ]}
        """#)
        let page = try await RemoteClient(session: MockRemoteServer.session())
            .browseDirectories(server: RemoteServer(name: "Mac", url: "http://127.0.0.1:4096", token: "t"), path: nil)
        #expect(page.path == "/Users/fitz")
        #expect(page.parentPath == "/Users")
        #expect(Set(page.entries.map(\.path)) == ["/Users/fitz/Apps", "/Users/fitz/Repo"])
    }
}
