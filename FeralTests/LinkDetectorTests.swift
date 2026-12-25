@testable import FeralSharedCore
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

    @Test(
        "代码里的成员访问 / 文件名不会被当成裸域名链接",
        arguments: [
            "清理 ExerciseLocalizedView.id 的引用",
            "字段 user.id 为空",
            "改完 main.rs 记得重跑",
            "加载 libfoo.so 失败",
            "logger.info 打了一行日志",
        ]
    )
    func ignoresIdentifiers(_ text: String) {
        #expect(LinkDetector.firstURL(in: text) == nil)
    }

    @Test("跳过标识符假链接，继续找后面的真链接")
    func skipsIdentifierThenFindsURL() throws {
        let url = try #require(
            LinkDetector.firstURL(in: "先看 ExerciseLocalizedView.id，再看 https://example.com")
        )
        #expect(url.host == "example.com")
    }

    @Test("显式 scheme 或 www. 开头的地址不受标识符规则影响")
    func explicitSchemeOrWWW() throws {
        let explicit = try #require(LinkDetector.firstURL(in: "见 https://ExerciseLocalizedView.id"))
        #expect(explicit.host == "ExerciseLocalizedView.id")

        let www = try #require(LinkDetector.firstURL(in: "见 www.ExerciseLocalizedView.id"))
        #expect(www.host == "www.ExerciseLocalizedView.id")
    }
}
