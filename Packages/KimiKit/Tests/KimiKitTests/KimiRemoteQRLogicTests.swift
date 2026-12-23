import Testing
@testable import KimiKit

@Suite("KimiRemoteQR 二维码与深链会话解析")
struct KimiRemoteQRLogicTests {
    @Test("解析 kimi rc 二维码并兼容 session 路径与首尾空白（迁移 Feral 用例并扩充 sessionID）")
    func decodesKimiQR() {
        let cli = "https://code-rc.kimi.com/devices/c53a7df9-74e5-493a-a348-60cebd2d7896/?rc=1&from=kimi_code_cli"
        let q1 = KimiRemoteQR.decode(cli)
        #expect(q1?.deviceID == "c53a7df9-74e5-493a-a348-60cebd2d7896")
        #expect(q1?.sessionID == nil)
        #expect(KimiRemoteQR.decode("  \(cli)\n")?.deviceID == "c53a7df9-74e5-493a-a348-60cebd2d7896")

        let session = "https://code-rc.kimi.com/devices/dev-1/sessions/sess-1?rc=1&from=kimi_code_desktop"
        let q2 = KimiRemoteQR.decode(session)
        #expect(q2?.deviceID == "dev-1")
        #expect(q2?.sessionID == "sess-1")
        #expect(KimiRemoteQR.decode("https://code-rc.kimi.com/devices/dev_2?rc=1")?.deviceID == "dev_2")

        // 显式构造器
        let manual = KimiRemoteQR(deviceID: "d1", sessionID: "s1")
        #expect(manual.deviceID == "d1" && manual.sessionID == "s1")
        #expect(KimiRemoteQR(deviceID: "d1").sessionID == nil)
    }

    @Test("支持 .ai 域名、尾斜杠与 percent-decoded sessionID / deviceID")
    func aiDomainAndDeepLinks() {
        let ai = KimiRemoteQR.decode("https://code-rc.kimi.ai/devices/dev-ai/sessions/s%2D123/")
        #expect(ai == KimiRemoteQR(deviceID: "dev-ai", sessionID: "s-123"))

        let trailing = KimiRemoteQR.decode("https://code-rc.kimi.com/devices/dev-9/sessions/sess-9/?from=desktop")
        #expect(trailing == KimiRemoteQR(deviceID: "dev-9", sessionID: "sess-9"))

        let decodedDevice = KimiRemoteQR.decode("https://code-rc.kimi.ai/devices/dev%2D1")
        #expect(decodedDevice?.deviceID == "dev-1")

        // 别名 KimiQRParser 同样可调
        #expect(KimiQRParser.decode("https://code-rc.kimi.ai/devices/dev-8")?.deviceID == "dev-8")
    }

    @Test("拒绝非 Kimi Code 链接、危险路径与凭据（迁移全部非法用例）")
    func rejectsInvalidKimiQR() {
        let invalid = [
            "https://opencode.ai/pair#e30",
            "opencode://pair?url=http%3A%2F%2F127.0.0.1%3A4096&code=abc",
            "http://code-rc.kimi.com/devices/dev-1/?rc=1",
            "http://code-rc.kimi.ai/devices/dev-1",
            "https://evil.com/devices/dev-1/?rc=1",
            "https://code-rc.kimi.com.evil.com/devices/dev-1/?rc=1",
            "https://user:pass@code-rc.kimi.com/devices/dev-1/?rc=1",
            "https://user@code-rc.kimi.com/devices/dev-1",
            "https://code-rc.kimi.com:444/devices/dev-1/?rc=1",
            "https://code-rc.kimi.com:443/devices/dev-1/",
            "https://code-rc.kimi.com/devices/dev-1/?rc=1#frag",
            "https://code-rc.kimi.com/devices/",
            "https://code-rc.kimi.com/devices",
            "https://code-rc.kimi.com/devices/dev-1/extra",
            "https://code-rc.kimi.com/devices/dev-1/sessions/",
            "https://code-rc.kimi.com/devices/dev-1/sessions",
            "https://code-rc.kimi.com/devices/dev-1/sessions/s1/extra",
            "https://code-rc.kimi.com/devices/dev%2F1/?rc=1",
            "https://code-rc.kimi.com/devices/dev-1/sessions/s%2F1",
            "https://code-rc.kimi.com/devices/../rc/?rc=1",
            "https://code-rc.kimi.com//devices/dev-1",
            "not a url",
        ]
        for text in invalid {
            #expect(KimiRemoteQR.decode(text) == nil, "\(text)")
        }
    }

    @Test("未登录扫码记住设备与 sessionID，登录后只取出一次（迁移并扩充）")
    func pendingSurvivesUntilLoginAndConsumedOnce() {
        var session = KimiQRPairingSession()
        let url = "https://code-rc.kimi.com/devices/dev-1/?rc=1&from=kimi_code_cli"
        #expect(session.handleScan(url, loggedIn: false) == .waitForLogin(deviceID: "dev-1"))
        #expect(session.pendingDeviceID == "dev-1")
        #expect(session.pendingSessionID == nil)
        #expect(session.takePendingAfterLogin() == "dev-1")
        #expect(session.takePendingAfterLogin() == nil)
        #expect(session.pendingDeviceID == nil)

        // 带 session 的深链 pendingSessionID 保留并按次消费
        var s2 = KimiQRPairingSession()
        let deep = "https://code-rc.kimi.ai/devices/dev-2/sessions/sess-99?rc=1"
        #expect(s2.handleScan(deep, loggedIn: false)
            == .waitForLogin(deviceID: "dev-2", sessionID: "sess-99"))
        #expect(s2.pendingSessionID == "sess-99")
        let target = s2.takePendingTargetAfterLogin()
        #expect(target?.deviceID == "dev-2" && target?.sessionID == "sess-99")
        #expect(s2.pendingDeviceID == nil && s2.pendingSessionID == nil)
        #expect(s2.takePendingTargetAfterLogin() == nil)
    }

    @Test("已登录扫码直接返回设备与 session，无效扫码不清掉待连接，reset 清空全部")
    func loggedInScanAndInvalidScan() {
        var session = KimiQRPairingSession()
        let url = "https://code-rc.kimi.com/devices/dev-1/?rc=1&from=kimi_code_cli"
        _ = session.handleScan(url, loggedIn: false)
        #expect(session.handleScan("https://opencode.ai/pair#e30", loggedIn: false) == .invalid)
        #expect(session.pendingDeviceID == "dev-1")
        #expect(session.handleScan("https://code-rc.kimi.com/devices/dev-2/sessions/s2?rc=1", loggedIn: true)
            == .connect(deviceID: "dev-2", sessionID: "s2"))
        #expect(session.pendingDeviceID == nil)
        #expect(session.pendingSessionID == nil)

        _ = session.handleScan("https://code-rc.kimi.com/devices/dev-3/sessions/s3", loggedIn: false)
        #expect(session.pendingSessionID == "s3")
        // 扫无 session 的新设备码应清掉旧的 pendingSessionID
        _ = session.handleScan(url, loggedIn: false)
        #expect(session.pendingDeviceID == "dev-1" && session.pendingSessionID == nil)

        _ = session.handleScan("https://code-rc.kimi.com/devices/dev-3/sessions/s3", loggedIn: false)
        session.reset()
        #expect(session.pendingDeviceID == nil && session.pendingSessionID == nil)
    }
}
