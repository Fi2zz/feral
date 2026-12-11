import Foundation
import Testing

@testable import Feral

@Suite("链接卡片检测")
struct LinkDetectorTests {
    @Test("bundle id / 钥匙串 service 里的 com.fi 不会被当成链接")
    func ignoresBundleIdentifierPrefix() {
        #expect(LinkDetector.firstURL(in: "钥匙串 service com.fi2zz.feral.example") == nil)
    }

    @Test("真正的链接照常识别")
    func findsRealURL() throws {
        let url = try #require(LinkDetector.firstURL(in: "见 https://example.com/a?x=1。"))
        #expect(url.absoluteString == "https://example.com/a?x=1")
    }

    @Test("跳过假链接，继续找后面的真链接")
    func skipsFalsePositive() throws {
        let url = try #require(
            LinkDetector.firstURL(in: "钥匙串 service com.fi2zz.feral 然后是 https://example.com")
        )
        #expect(url.host == "example.com")
    }

    @Test("句子末尾的句号不影响裸域名")
    func trailingPeriod() throws {
        let url = try #require(LinkDetector.firstURL(in: "See example.com."))
        #expect(url.host == "example.com")
    }
}
