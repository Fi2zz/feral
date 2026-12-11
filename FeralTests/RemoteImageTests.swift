import Foundation
import Testing

@testable import Feral

@Suite("远程历史图片", .serialized)
@MainActor
struct RemoteImageTests {
    @Test("旧 outbox 里的 RemoteImage 仍能解码")
    func legacyImageDecodes() throws {
        let json = #"{"id":"i1","data":"AQID","mime":"image/jpeg","name":null}"#
        let image = try JSONDecoder().decode(RemoteImage.self, from: Data(json.utf8))
        #expect(image.data != nil)
        #expect(image.remote == nil)
    }

    @Test("只有 ref 的图片可编解码且 data 为空")
    func refOnlyImageRoundTrip() throws {
        let ref = RemoteImageRef(sessionID: "s", fileID: "f", mime: "image/png", name: nil)
        let image = RemoteImage(id: "i2", remote: ref)
        let decoded = try JSONDecoder().decode(RemoteImage.self, from: JSONEncoder().encode(image))
        #expect(decoded.data == nil)
        #expect(decoded.remote == ref)
    }

    @Test("按 ref 拉取一次并写回消息")
    func loadsRemoteImage() async {
        let server = RemoteServer(name: "Mac", url: "http://192.168.1.2:4096", token: "tok")
        let api = FakeRemoteAPI()
        api.infoHandler = { _, _ in RemoteServerInfo(version: "1", pid: 1, urls: nil) }
        api.sessionsHandler = { _ in
            [RemoteSession(
                id: "s1", projectID: "p", title: "A", directory: "/a",
                updatedAt: .init(), idleMilliseconds: nil, viewedMilliseconds: nil,
                model: nil, parentID: nil
            )]
        }
        api.eventsHandler = { _ in AsyncThrowingStream { _ in } }
        let ref = RemoteImageRef(sessionID: "s1", fileID: "f1", mime: "image/png", name: nil)
        api.messagesHandler = { _, _, _ in
            RemoteMessagesPage(messages: [
                RemoteMessage(id: "m1", role: .user, images: [RemoteImage(id: "i1", remote: ref)]),
            ])
        }
        api.mediaHandler = { _, _, _ in Data([1, 2, 3]) }

        let store = RemoteMonitorStore(
            server: server,
            api: api,
            persistServer: { _ in },
            sleep: { _ in }
        )
        await store.connect()
        await store.select("s1")
        await store.loadRemoteImage(messageID: "m1", imageID: "i1")
        await store.loadRemoteImage(messageID: "m1", imageID: "i1")

        #expect(store.messages.first?.images.first?.data == Data([1, 2, 3]))
        #expect(api.mediaCalls.count == 1)
    }

    @Test("并发点按同一张图只请求一次")
    func dedupesConcurrentLoads() async {
        let server = RemoteServer(name: "Mac", url: "http://192.168.1.2:4096", token: "tok")
        let api = FakeRemoteAPI()
        api.infoHandler = { _, _ in RemoteServerInfo(version: "1", pid: 1, urls: nil) }
        api.sessionsHandler = { _ in
            [RemoteSession(
                id: "s1", projectID: "p", title: "A", directory: "/a",
                updatedAt: .init(), idleMilliseconds: nil, viewedMilliseconds: nil,
                model: nil, parentID: nil
            )]
        }
        api.eventsHandler = { _ in AsyncThrowingStream { _ in } }
        let ref = RemoteImageRef(sessionID: "s1", fileID: "f1", mime: "image/png", name: nil)
        api.messagesHandler = { _, _, _ in
            RemoteMessagesPage(messages: [
                RemoteMessage(id: "m1", role: .user, images: [RemoteImage(id: "i1", remote: ref)]),
            ])
        }
        let gate = ImageGate()
        api.mediaHandler = { _, _, _ in
            await gate.wait()
            return Data([9])
        }

        let store = RemoteMonitorStore(
            server: server,
            api: api,
            persistServer: { _ in },
            sleep: { _ in }
        )
        await store.connect()
        await store.select("s1")

        let first = _Concurrency.Task {
            await store.loadRemoteImage(messageID: "m1", imageID: "i1")
        }
        for _ in 0..<200 where api.mediaCalls.isEmpty {
            await _Concurrency.Task.yield()
        }
        #expect(api.mediaCalls.count == 1)

        let second = _Concurrency.Task {
            await store.loadRemoteImage(messageID: "m1", imageID: "i1")
        }
        for _ in 0..<50 where api.mediaCalls.count == 1 {
            await _Concurrency.Task.yield()
        }
        #expect(api.mediaCalls.count == 1)

        await gate.release()
        await first.value
        await second.value
        #expect(store.messages.first?.images.first?.data == Data([9]))
    }
}

private actor ImageGate {
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private var opened = false

    func wait() async {
        if opened { return }
        await withCheckedContinuation { waiters.append($0) }
    }

    func release() {
        opened = true
        for waiter in waiters { waiter.resume() }
        waiters = []
    }
}
