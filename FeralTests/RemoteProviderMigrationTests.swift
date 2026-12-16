import Foundation
import Testing

@testable import Feral

@Suite("远程 provider 与迁移")
struct RemoteProviderMigrationTests {
    @Test("旧钥匙串 JSON 没有 provider 时按 OpenCode 解码")
    func legacyServerDecodesAsOpenCode() throws {
        let json = #"{"id":"s1","name":"Mac","url":"http://a:4096","token":"t","alternateURLs":[]}"#
        let server = try JSONDecoder().decode(RemoteServer.self, from: Data(json.utf8))
        #expect(server.provider == .opencode)
        #expect(server.deviceID == nil)
    }

    @Test("Kimi server 往返保留 provider 与 deviceID")
    func kimiServerRoundTrip() throws {
        let server = RemoteServer(
            name: "Mac",
            url: "https://code-rc.kimi.com",
            token: "",
            provider: .kimiCode,
            deviceID: "dev-1"
        )
        let decoded = try JSONDecoder().decode(RemoteServer.self, from: JSONEncoder().encode(server))
        #expect(decoded == server)
        #expect(decoded.id == server.id)
    }

    @Test("两类 provider 的能力开关固定")
    func capabilitiesByProvider() {
        #expect(RemoteCapabilities.forProvider(.opencode) == .openCode)
        #expect(RemoteCapabilities.forProvider(.opencode).subagentSessions)
        let kimi = RemoteCapabilities.forProvider(.kimiCode)
        #expect(!kimi.readReceipts)
        #expect(!kimi.agentSwitching)
        #expect(!kimi.mcpToggle)
        #expect(!kimi.globalTextSearch)
        #expect(!kimi.subagentSessions)
    }

    @Test("Kimi server 不依赖 urls 也能识别")
    func kimiIdentifiesWithoutURLs() {
        let server = RemoteServer(
            name: "Mac",
            url: "https://code-rc.kimi.com",
            token: "",
            provider: .kimiCode,
            deviceID: "dev-1"
        )
        #expect(RemoteServerInfo(version: "2.9.1", pid: nil, urls: nil).identifies(server))
    }
}
