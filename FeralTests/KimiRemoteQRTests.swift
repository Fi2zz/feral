import Foundation
import Testing

@testable import Feral

@Suite("Kimi Code 二维码", .serialized)
struct KimiRemoteQRTests {
    @Test("解析 kimi rc 二维码并兼容 session 路径与首尾空白")
    func decodesKimiQR() {
        let cli = "https://code-rc.kimi.com/devices/c53a7df9-74e5-493a-a348-60cebd2d7896/?rc=1&from=kimi_code_cli"
        #expect(KimiRemoteQR.decode(cli)?.deviceID == "c53a7df9-74e5-493a-a348-60cebd2d7896")
        #expect(KimiRemoteQR.decode("  \(cli)\n")?.deviceID == "c53a7df9-74e5-493a-a348-60cebd2d7896")
        let session = "https://code-rc.kimi.com/devices/dev-1/sessions/sess-1?rc=1&from=kimi_code_desktop"
        #expect(KimiRemoteQR.decode(session)?.deviceID == "dev-1")
        #expect(KimiRemoteQR.decode("https://code-rc.kimi.com/devices/dev_2?rc=1")?.deviceID == "dev_2")
    }

    @Test("拒绝非 Kimi Code 链接、危险路径与凭据")
    func rejectsInvalidKimiQR() {
        let invalid = [
            "https://opencode.ai/pair#e30",
            "opencode://pair?url=http%3A%2F%2F127.0.0.1%3A4096&code=abc",
            "http://code-rc.kimi.com/devices/dev-1/?rc=1",
            "https://evil.com/devices/dev-1/?rc=1",
            "https://code-rc.kimi.com.evil.com/devices/dev-1/?rc=1",
            "https://user:pass@code-rc.kimi.com/devices/dev-1/?rc=1",
            "https://code-rc.kimi.com:444/devices/dev-1/?rc=1",
            "https://code-rc.kimi.com/devices/dev-1/?rc=1#frag",
            "https://code-rc.kimi.com/devices/",
            "https://code-rc.kimi.com/devices/dev-1/extra",
            "https://code-rc.kimi.com/devices/dev-1/sessions/",
            "https://code-rc.kimi.com/devices/dev%2F1/?rc=1",
            "https://code-rc.kimi.com/devices/../rc/?rc=1",
            "not a url",
        ]
        for text in invalid {
            #expect(KimiRemoteQR.decode(text) == nil, "\(text)")
        }
    }

    @Test("未登录扫码记住设备，登录后只取出一次")
    func pendingSurvivesUntilLoginAndConsumedOnce() {
        var session = KimiQRPairingSession()
        let url = "https://code-rc.kimi.com/devices/dev-1/?rc=1&from=kimi_code_cli"
        #expect(session.handleScan(url, loggedIn: false) == .waitForLogin(deviceID: "dev-1"))
        #expect(session.pendingDeviceID == "dev-1")
        #expect(session.takePendingAfterLogin() == "dev-1")
        #expect(session.takePendingAfterLogin() == nil)
        #expect(session.pendingDeviceID == nil)
    }

    @Test("已登录扫码直接返回设备，无效扫码不清掉待连接")
    func loggedInScanAndInvalidScan() {
        var session = KimiQRPairingSession()
        let url = "https://code-rc.kimi.com/devices/dev-1/?rc=1&from=kimi_code_cli"
        _ = session.handleScan(url, loggedIn: false)
        #expect(session.handleScan("https://opencode.ai/pair#e30", loggedIn: false) == .invalid)
        #expect(session.pendingDeviceID == "dev-1")
        #expect(session.handleScan("https://code-rc.kimi.com/devices/dev-2/?rc=1", loggedIn: true)
            == .connect(deviceID: "dev-2"))
        #expect(session.pendingDeviceID == nil)
        _ = session.handleScan(url, loggedIn: false)
        session.reset()
        #expect(session.pendingDeviceID == nil)
    }
}
