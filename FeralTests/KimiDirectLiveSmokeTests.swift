import Foundation
import Testing

@testable import Feral

private struct KimiDirectSmokeConfig {
    let origin: String
    let token: String

    static var current: Self? {
        let env = ProcessInfo.processInfo.environment
        guard let origin = env["FERAL_KIMI_DIRECT_URL"], !origin.isEmpty,
              let token = env["FERAL_KIMI_DIRECT_TOKEN"], !token.isEmpty
        else { return nil }
        return Self(origin: origin, token: token)
    }
}

@Suite("Kimi 直连公网冒烟（需环境变量开启）", .serialized)
struct KimiDirectLiveSmokeTests {
    private enum SmokeError: Error {
        case timeout
    }

    @Test(
        "真实 OpenTunnel + Caddy 链路下 info、sessions 与 WS 连接可用",
        .enabled(if: KimiDirectSmokeConfig.current != nil)
    )
    func liveInfoSessionsAndWebSocket() async throws {
        let config = try #require(KimiDirectSmokeConfig.current)
        let server = RemoteServer(
            id: "kimi-direct-live-smoke",
            name: "live-smoke",
            url: config.origin,
            token: config.token,
            provider: .kimiCode,
            deviceID: nil
        )
        let auth = KimiAuthStore(
            http: TestKimiAuthHTTP(),
            credentials: TestKimiCredentialStore(nil),
            deviceID: "smoke-device"
        )
        let client = KimiClient(
            server: server,
            auth: auth,
            session: RemoteClient.makeSession()
        )
        let info = try await client.info(server: server, url: config.origin)
        #expect(info.kapVersion?.hasPrefix("1.") == true)
        let sessions = try await client.sessions(server: server)
        #expect(!sessions.isEmpty)

        let stream = client.events(server: server)
        let received = try await withThrowingTaskGroup(of: Bool.self) { group in
            group.addTask {
                for try await event in stream {
                    if case .connected = event { return true }
                }
                return false
            }
            group.addTask {
                try await Task.sleep(for: .seconds(15))
                throw SmokeError.timeout
            }
            let result = try await group.next() ?? false
            group.cancelAll()
            return result
        }
        await client.live.stop()
        #expect(received)
    }
}
