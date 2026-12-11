import Foundation
import Testing

@testable import Feral

@Suite("配对码解析")
struct OpenCodePairingLinkTests {
    private func base64URL(_ text: String) -> String {
        Data(text.utf8).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    @Test("JSON 配对码")
    func decodesJSON() throws {
        let link = try #require(OpenCodePairingLink.decode(
            #"{"code":"abc-_1","urls":["http://192.168.1.2:4096","http://100.64.0.2:4096"],"name":"Mac"}"#
        ))

        #expect(link.code == "abc-_1")
        #expect(link.candidateOrigins == ["http://192.168.1.2:4096", "http://100.64.0.2:4096"])
        #expect(link.name == "Mac")
    }

    @Test("pair 页面 base64url")
    func decodesPairPage() throws {
        let payload = #"{"code":"abc","urls":["http://192.168.1.2:4096"]}"#
        let url = "https://opencode.ai/pair#\(base64URL(payload))"
        let link = try #require(OpenCodePairingLink.decode(url))

        #expect(link.origin == "http://192.168.1.2:4096")
        #expect(link.code == "abc")
    }

    @Test("deep link 与 /auth/connect 直链")
    func decodesDeepLinkAndDirect() throws {
        let deep = try #require(OpenCodePairingLink.decode(
            "opencode-ios://pair?code=abc&url=http://192.168.1.2:4096&url=http://100.64.0.2:4096&name=Mac"
        ))
        #expect(deep.candidateOrigins == ["http://192.168.1.2:4096", "http://100.64.0.2:4096"])
        #expect(deep.name == "Mac")

        let direct = try #require(OpenCodePairingLink.decode(
            "http://192.168.1.2:4096/auth/connect/abc"
        ))
        #expect(direct.origin == "http://192.168.1.2:4096")
        #expect(direct.code == "abc")
    }

    @Test("loopback 只在没有其他地址时保留")
    func filtersLoopback() throws {
        let link = try #require(OpenCodePairingLink.decode(
            #"{"code":"abc","urls":["http://127.0.0.1:4096","http://192.168.1.2:4096"]}"#
        ))
        #expect(link.redeemOrigins == ["http://192.168.1.2:4096"])

        let onlyLoopback = try #require(OpenCodePairingLink.decode(
            #"{"code":"abc","urls":["http://127.0.0.1:4096"]}"#
        ))
        #expect(onlyLoopback.isLoopback)
        #expect(onlyLoopback.redeemOrigins == ["http://127.0.0.1:4096"])
    }

    @Test("尾部斜杠会去重")
    func deduplicatesOrigins() throws {
        let link = try #require(OpenCodePairingLink.decode(
            #"{"code":"abc","urls":["http://192.168.1.2:4096/","http://192.168.1.2:4096"]}"#
        ))
        #expect(link.candidateOrigins == ["http://192.168.1.2:4096"])
    }

    @Test("坏 code、缺地址、未知参数都拒绝")
    func rejectsMalformed() {
        #expect(OpenCodePairingLink.decode(#"{"code":"a/b","urls":["http://a:4096"]}"#) == nil)
        #expect(OpenCodePairingLink.decode(#"{"code":"abc","urls":[]}"#) == nil)
        #expect(OpenCodePairingLink.decode("opencode-ios://pair?code=abc&url=http://a:4096&token=x") == nil)
        #expect(OpenCodePairingLink.decode("https://opencode.ai/pair#not-base64!!") == nil)
    }
}
