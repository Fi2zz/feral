import Testing
@testable import KimiKit

@Suite("KimiDirectLink 直连链接解析")
struct KimiDirectLinkTests {
    @Test("KimiDirectLink 解析 fragment token、拒绝非 origin 地址并生成稳定 id（迁移 Feral 用例）")
    func directLinkParsing() throws {
        let link = try #require(KimiDirectLink(
            rawString: "  https://Node.Example.com:443/#foo=1&token=a%2Bb  "
        ))
        #expect(link.origin == "https://node.example.com")
        #expect(link.token == "a+b")
        let info = link.serverInfo(token: " a+b ")
        #expect(info.token == "a+b")
        #expect(info.url == "https://node.example.com")
        #expect(info.id == "kimi-direct-node.example.com")
        #expect(info.name == "node.example.com")

        let named = link.serverInfo(token: "t", name: "  办公室电脑  ")
        #expect(named.name == "办公室电脑")
        #expect(named.token == "t")

        let bare = try #require(KimiDirectLink(rawString: "http://192.168.1.5:58728/"))
        #expect(bare.origin == "http://192.168.1.5:58728")
        #expect(bare.token == nil)
        #expect(bare.serverInfo(token: "t").id == "kimi-direct-192.168.1.5:58728")

        #expect(KimiDirectLink(rawString: "ftp://example.com") == nil)
        #expect(KimiDirectLink(rawString: "https://example.com/subpath") == nil)
        #expect(KimiDirectLink(rawString: "https://user:pw@example.com") == nil)
        #expect(KimiDirectLink(rawString: "not a url") == nil)
    }

    @Test("normalizedOrigin 默认端口剥离、非法端口/query/fragment/user 拒绝")
    func normalizedOriginRules() {
        #expect(KimiDirectLink.normalizedOrigin("http://Example.COM:80/") == "http://example.com")
        #expect(KimiDirectLink.normalizedOrigin("https://example.com:443") == "https://example.com")
        #expect(KimiDirectLink.normalizedOrigin("https://example.com:8443/") == "https://example.com:8443")
        #expect(KimiDirectLink.normalizedOrigin("https://example.com/?token=x") == nil)
        #expect(KimiDirectLink.normalizedOrigin("https://example.com/#token=x") == nil)
        #expect(KimiDirectLink.normalizedOrigin("https://example.com:0") == nil)
        #expect(KimiDirectLink.normalizedOrigin("https://example.com:70000") == nil)
        #expect(KimiDirectLink.normalizedOrigin("https://example.com:abc") == nil)
        // fragment 里多个 key 时只取 token，且只取第一个 token
        let multi = KimiDirectLink(rawString: "https://example.com/#a=1&token=first&token=second")
        #expect(multi?.token == "first")
        let emptyToken = KimiDirectLink(rawString: "https://example.com/#token=")
        #expect(emptyToken != nil && emptyToken?.token == nil)
    }
}
