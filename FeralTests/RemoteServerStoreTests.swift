@testable import FeralSharedCore
import Foundation
import Testing

@testable import Feral

@Suite("远程服务器存储", .serialized)
struct RemoteServerStoreTests {
    private let service = "com.fi2zz.feral.remote-servers.test.\(UUID().uuidString)"

    @Test("candidateURLs 去重且保留首选地址")
    func candidateURLsDedupe() {
        let server = RemoteServer(
            name: "Mac",
            url: "http://192.168.1.2:4096",
            token: "t",
            alternateURLs: ["http://192.168.1.2:4096/", "http://100.64.0.2:4096"]
        )

        #expect(server.candidateURLs == [
            "http://192.168.1.2:4096",
            "http://100.64.0.2:4096",
        ])
    }

    @Test("Keychain 往返、upsert 与删除")
    func keychainRoundTrip() throws {
        let store = RemoteServerStore(service: service)
        defer { try? KeychainStore.delete(service: service, account: "servers") }

        let first = RemoteServer(name: "A", url: "http://a:4096", token: "ta")
        try store.save([first])
        #expect(try store.load() == [first])

        var renamed = first
        renamed.name = "B"
        #expect(try store.upsert(renamed).map(\.name) == ["B"])
        #expect(try store.remove(id: first.id).isEmpty)
    }
}
