import Foundation
import Testing

@testable import Feral

@Suite("远程文件树模型", .serialized)
@MainActor
struct RemoteFileTreeModelTests {
    private let server = RemoteServer(name: "Mac", url: "http://192.168.1.2:4096", token: "tok")

    private func makeStore(_ api: FakeRemoteAPI) async -> RemoteMonitorStore {
        api.infoHandler = { _, _ in RemoteServerInfo(version: "2", pid: 1, urls: nil) }
        api.sessionsHandler = { _ in [] }
        api.eventsHandler = { _ in AsyncThrowingStream { _ in } }
        let store = RemoteMonitorStore(server: server, api: api, persistServer: { _ in }, sleep: { _ in })
        await store.connect()
        return store
    }

    @Test("一次拉全树并展开")
    func loadsFullTree() async {
        let api = FakeRemoteAPI()
        api.supportsFileFind = true
        api.findFilesHandler = { _, _, _, _ in
            [
                RemoteFileEntry(path: "src/", type: "directory"),
                RemoteFileEntry(path: "src/a.swift", type: "file"),
            ]
        }
        let store = await makeStore(api)
        let model = RemoteFileTreeModel(store: store, directory: "/repo")

        await model.load()
        #expect(model.fileCount == 1)
        #expect(model.rows.map(\.node.name) == ["src"])
        await model.toggle(model.rows[0].node)
        #expect(model.rows.map(\.node.name) == ["src", "a.swift"])
        #expect(model.rows[1].depth == 1)
    }

    @Test("find 不可用时逐层 list")
    func fallsBackToList() async {
        let api = FakeRemoteAPI()
        api.supportsFileFind = false
        api.listDirectoryHandler = { _, _, path in
            if path == "/repo" {
                return RemoteFileListing(directory: "/repo", entries: [
                    RemoteFileEntry(path: "docs/", type: "directory"),
                ])
            }
            #expect(path == "/repo/docs")
            return RemoteFileListing(directory: "/repo", entries: [
                RemoteFileEntry(path: "/repo/docs/a.md", type: "file"),
            ])
        }
        let store = await makeStore(api)
        let model = RemoteFileTreeModel(store: store, directory: "/repo")

        await model.load()
        await model.toggle(model.rows[0].node)
        #expect(model.rows.map(\.node.name) == ["docs", "a.md"])
    }

    @Test("find 失败时回退逐层 list")
    func fallsBackWhenFindFails() async {
        let api = FakeRemoteAPI()
        api.supportsFileFind = true
        api.findFilesHandler = { _, _, _, _ in throw RemoteError("500") }
        api.listDirectoryHandler = { _, _, _ in
            RemoteFileListing(directory: "/repo", entries: [
                RemoteFileEntry(path: "a.txt", type: "file"),
            ])
        }
        let store = await makeStore(api)
        let model = RemoteFileTreeModel(store: store, directory: "/repo")

        await model.load()
        #expect(model.error == nil)
        #expect(model.rows.map(\.node.name) == ["a.txt"])
    }

    @Test("读取根 .gitignore 并过滤忽略项")
    func filtersGitignored() async {
        let api = FakeRemoteAPI()
        api.supportsFileFind = true
        api.findFilesHandler = { _, _, _, _ in
            [
                RemoteFileEntry(path: ".build/", type: "directory"),
                RemoteFileEntry(path: ".build/a.o", type: "file"),
                RemoteFileEntry(path: "src/", type: "directory"),
                RemoteFileEntry(path: "src/a.swift", type: "file"),
            ]
        }
        api.readFileHandler = { _, _, path in
            path == ".gitignore" ? ".build/\n" : ""
        }
        let store = await makeStore(api)
        let model = RemoteFileTreeModel(store: store, directory: "/repo")

        await model.load()
        #expect(model.rows.map(\.node.name) == ["src"])
        #expect(model.fileCount == 1)
    }

    @Test("隐藏文件/目录不进入树")
    func filtersHidden() async {
        let api = FakeRemoteAPI()
        api.supportsFileFind = true
        api.findFilesHandler = { _, _, _, _ in
            [
                RemoteFileEntry(path: ".git/", type: "directory"),
                RemoteFileEntry(path: ".git/config", type: "file"),
                RemoteFileEntry(path: "src/", type: "directory"),
                RemoteFileEntry(path: "src/.env", type: "file"),
                RemoteFileEntry(path: "src/a.swift", type: "file"),
            ]
        }
        let store = await makeStore(api)
        let model = RemoteFileTreeModel(store: store, directory: "/repo")

        await model.load()
        #expect(model.rows.map(\.node.name) == ["src"])
        #expect(model.fileCount == 1)
        await model.toggle(model.rows[0].node)
        #expect(model.rows.map(\.node.name) == ["src", "a.swift"])

        await model.setShowsHiddenAndIgnored(true)
        await model.toggle(model.rows[0].node)
        #expect(model.rows.map(\.node.name) == ["src", "a.swift", ".env"])
    }

    @Test("Kimi 不支持 find/上传，走逐层加载")
    func kimiCapabilities() async {
        let api = FakeRemoteAPI()
        api.supportsFileFind = false
        api.listDirectoryHandler = { _, _, _ in
            RemoteFileListing(directory: "/repo", entries: [])
        }
        let store = await makeStore(api)
        #expect(!store.supportsFileFind)
        #expect(!store.supportsFileUpload)
        #expect(!store.supportsRawDownload)
    }

    @Test("5000 条时标记截断")
    func marksTruncated() async {
        let api = FakeRemoteAPI()
        api.supportsFileFind = true
        api.findFilesHandler = { _, _, _, _ in
            (0..<5000).map { RemoteFileEntry(path: "f\($0).txt", type: "file") }
        }
        let store = await makeStore(api)
        let model = RemoteFileTreeModel(store: store, directory: "/repo")

        await model.load()
        #expect(model.isTruncated)
    }

    @Test("文件大小懒加载")
    func loadsSize() async {
        let api = FakeRemoteAPI()
        api.supportsFileFind = true
        api.findFilesHandler = { _, _, _, _ in [
            RemoteFileEntry(path: "a.txt", type: "file"),
        ] }
        api.fileSizeHandler = { _, _, _ in 123 }
        let store = await makeStore(api)
        let model = RemoteFileTreeModel(store: store, directory: "/repo")

        await model.load()
        await model.loadSize(model.rows[0].node)
        #expect(model.row(for: "/repo/a.txt")?.node.byteCount == 123)
    }
}
