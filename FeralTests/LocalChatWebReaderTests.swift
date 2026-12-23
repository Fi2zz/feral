import Foundation
import SwiftData
import SwiftusAgent
import SwiftusCore
import SwiftusFoundation
import SwiftusLLM
import Testing

@testable import Feral

@MainActor
@Suite("本地 Chat 链接正文读取与预读", .serialized)
struct LocalChatWebReaderTests {

    // MARK: - SSRF IP 判定纯函数

    @Test("IPv4 私网、回环、链路本地、未指定地址与 CGNAT 命中，公网边界不误判")
    func ipv4PrivateTable() {
        let blocked = [
            "127.0.0.1", "127.255.255.254", "10.1.2.3", "10.255.255.255",
            "172.16.5.1", "172.16.0.0", "172.31.255.255",
            "192.168.1.1", "192.168.0.1", "169.254.1.1", "169.254.169.254",
            "0.0.0.0", "0.1.2.3",
            // CGNAT 100.64.0.0/10
            "100.64.0.1", "100.127.255.255",
            // 非标准但常被用于绕过字符串前缀检查的写法
            "0x7f000001", "2130706433", "127.1", "0",
        ]
        for ip in blocked {
            #expect(WebPageReader.isPrivateOrLoopbackIP(ip), "\(ip) 应当被判定为私网/本地")
        }

        let allowed = [
            "8.8.8.8", "172.32.0.1", "172.15.0.1", "192.169.1.1", "1.1.1.1",
            "169.253.255.255", "100.63.255.255", "100.128.0.1", "11.0.0.1",
            "223.255.255.255", "93.184.216.34",
        ]
        for ip in allowed {
            #expect(!WebPageReader.isPrivateOrLoopbackIP(ip), "\(ip) 是公网地址，不应误拦")
        }
        // 普通域名本身不是 IP 字面量，IP 判定函数返回 false（域名由 hostResolver 解析后再判）
        #expect(!WebPageReader.isPrivateOrLoopbackIP("example.com"))
    }

    @Test("IPv6 回环、未指定、ULA、链路本地与 IPv4-mapped IPv6 命中，支持方括号")
    func ipv6PrivateAndMappedTable() {
        let blocked = [
            "::1", "::", "fd00::1", "fc00::abcd", "fdff:ffff::1",
            "fe80::1", "fe80::abcd:0:0:1", "febf::1",
            "::ffff:127.0.0.1", "::ffff:10.0.0.5", "::ffff:192.168.1.9", "::ffff:7f00:1",
            "[::1]", "[::ffff:127.0.0.1]", "[fd00::1]",
            // IPv4-compatible 与 NAT64 内嵌私网
            "::127.0.0.1", "64:ff9b::7f00:1",
            "fe80::1%en0",
        ]
        for ip in blocked {
            #expect(WebPageReader.isPrivateOrLoopbackIP(ip), "\(ip) 应当被拦截")
        }

        let allowed = [
            "2001:4860:4860::8888", "2606:4700:4700::1111",
            "::ffff:8.8.8.8", "[::ffff:8.8.8.8]",
            "fe00::1", "fbff::1", "2001:fc00::1", "2001:db8::1",
        ]
        for ip in allowed {
            #expect(!WebPageReader.isPrivateOrLoopbackIP(ip), "\(ip) 不应被误拦")
        }
    }

    @Test("fetch 在请求前拦截私网字面量、IPv6 方括号、内网解析与非 http(s) scheme")
    func preflightBlocksUnsafeURLsWithoutSending() async {
        let recorder = TransportRecorder()
        let reader = WebPageReader(
            hostResolver: { host in
                switch host {
                case "private.example": return ["127.0.0.1"]
                case "mixed.example": return ["93.184.216.34", "192.168.1.20"]
                case "cgnat.example": return ["100.64.10.2"]
                case "mapped.example": return ["::ffff:127.0.0.1"]
                case "public.example": return ["93.184.216.34"]
                case "dns-fail.example": return nil
                case "dns-empty.example": return []
                default: return nil
                }
            },
            performRequest: { request in
                recorder.record(request.url?.absoluteString ?? "")
                let response = HTTPURLResponse(
                    url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1",
                    headerFields: ["Content-Type": "text/plain"]
                )!
                return (response, Data("should never be reached".utf8))
            }
        )

        let blockedURLs = [
            "http://127.0.0.1/admin",
            "https://10.0.0.5/",
            "http://169.254.169.254/latest/meta-data/",
            "http://[::1]:8080/secret",
            "http://[::ffff:127.0.0.1]/",
            "http://[fd00::1]/",
            "https://private.example/a",
            "https://mixed.example/a",
            "https://cgnat.example/a",
            "https://mapped.example/a",
            "https://dns-fail.example/a",
            "https://dns-empty.example/a",
        ]
        for url in blockedURLs {
            await assertFetchThrows(.blockedHost) {
                try await reader.fetch(url: url, maxCharacters: 12_000)
            }
        }

        await assertFetchThrows(.unsupportedScheme) {
            try await reader.fetch(url: "file:///etc/passwd", maxCharacters: 12_000)
        }
        await assertFetchThrows(.unsupportedScheme) {
            try await reader.fetch(url: "ftp://public.example/file", maxCharacters: 12_000)
        }
        await assertFetchThrows(.unsupportedScheme) {
            try await reader.fetch(url: "javascript:alert(1)", maxCharacters: 12_000)
        }

        #expect(recorder.urls.isEmpty, "被 SSRF / scheme 拦截的 URL 一个请求都不能发出去")
    }

    @Test("默认 getaddrinfo 解析八进制/十六进制/整数主机与真实域名解析均先校验")
    func defaultResolverBlocksNumericTricks() async {
        // 用默认 getaddrinfo hostResolver + 假 transport（不发真实网络包），验证数值型 trick host 被 DNS 结果拦截
        let recorder = TransportRecorder()
        let reader = WebPageReader(performRequest: { request in
            recorder.record(request.url?.absoluteString ?? "")
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (response, Data())
        })

        for url in ["http://0x7f000001/", "http://2130706433/", "http://127.1/", "http://0/"] {
            await assertFetchThrows(.blockedHost) {
                try await reader.fetch(url: url, maxCharacters: 12_000)
            }
        }
        #expect(recorder.urls.isEmpty)
    }

    // MARK: - 手动重定向与逐跳 SSRF 校验

    @Test("302 跳转到回环地址被拦截，且第二次请求绝不发出")
    func redirectToPrivateIPBlockedBeforeSecondRequest() async {
        let recorder = TransportRecorder()
        let reader = WebPageReader(
            hostResolver: { _ in ["93.184.216.34"] },
            performRequest: { request in
                let url = request.url!.absoluteString
                recorder.record(url)
                if url == "https://public.example/start" {
                    let response = HTTPURLResponse(
                        url: request.url!, statusCode: 302, httpVersion: "HTTP/1.1",
                        headerFields: ["Location": "http://127.0.0.1/secret"]
                    )!
                    return (response, Data())
                }
                Issue.record("第二次请求不应当发出：\(url)")
                let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
                return (response, Data("LEAKED".utf8))
            }
        )

        await assertFetchThrows(.blockedHost) {
            try await reader.fetch(url: "https://public.example/start", maxCharacters: 12_000)
        }
        #expect(recorder.urls == ["https://public.example/start"], "只发出第一跳请求")
    }

    @Test("302 跳转到内网域名、非 http scheme 与相对跳转重定向链")
    func redirectVariations() async throws {
        // 1) 跳转到内网域名（经解析）也拦截
        let domainJump = TransportRecorder()
        let domainReader = WebPageReader(
            hostResolver: { host in
                host == "internal.corp" ? ["10.1.2.3"] : ["93.184.216.34"]
            },
            performRequest: { request in
                domainJump.record(request.url!.absoluteString)
                let response = HTTPURLResponse(
                    url: request.url!, statusCode: 301, httpVersion: nil,
                    headerFields: ["Location": "https://internal.corp/admin"]
                )!
                return (response, Data())
            }
        )
        await assertFetchThrows(.blockedHost) {
            try await domainReader.fetch(url: "https://public.example/a", maxCharacters: 12_000)
        }
        #expect(domainJump.urls.count == 1)

        // 2) 跳转到 file:// 拒绝
        let schemeJump = TransportRecorder()
        let schemeReader = WebPageReader(hostResolver: { _ in ["93.184.216.34"] }, performRequest: { request in
            schemeJump.record(request.url!.absoluteString)
            let response = HTTPURLResponse(
                url: request.url!, statusCode: 302, httpVersion: nil,
                headerFields: ["Location": "file:///etc/passwd"]
            )!
            return (response, Data())
        })
        await assertFetchThrows(.unsupportedScheme) {
            try await schemeReader.fetch(url: "https://public.example/a", maxCharacters: 12_000)
        }
        #expect(schemeJump.urls.count == 1)

        // 3) 合法相对跳转 + 307 跟随到公网成功，最终 URL 为落地页 URL
        let okJump = TransportRecorder()
        let okReader = WebPageReader(
            hostResolver: { _ in ["93.184.216.34"] },
            performRequest: { request in
                let url = request.url!.absoluteString
                okJump.record(url)
                if url == "https://public.example/start" {
                    let r = HTTPURLResponse(
                        url: request.url!, statusCode: 301, httpVersion: nil,
                        headerFields: ["Location": "/mid"]
                    )!
                    return (r, Data())
                }
                if url == "https://public.example/mid" {
                    let r = HTTPURLResponse(
                        url: request.url!, statusCode: 307, httpVersion: nil,
                        headerFields: ["Location": "https://cdn.public.example/final?x=1"]
                    )!
                    return (r, Data())
                }
                let r = HTTPURLResponse(
                    url: request.url!, statusCode: 200, httpVersion: nil,
                    headerFields: ["Content-Type": "text/plain"]
                )!
                return (r, Data("落地页正文".utf8))
            }
        )
        let page = try await okReader.fetch(url: "https://public.example/start", maxCharacters: 12_000)
        #expect(okJump.urls == [
            "https://public.example/start",
            "https://public.example/mid",
            "https://cdn.public.example/final?x=1",
        ])
        #expect(page.url == "https://cdn.public.example/final?x=1")
        #expect(page.text == "落地页正文")
    }

    @Test("超过最多 5 次重定向跳数抛错且停止继续请求")
    func tooManyRedirectsStops() async {
        let recorder = TransportRecorder()
        let reader = WebPageReader(hostResolver: { _ in ["93.184.216.34"] }, performRequest: { request in
            let url = request.url!
            recorder.record(url.absoluteString)
            let next = "https://public.example/hop\(recorder.urls.count)"
            let r = HTTPURLResponse(
                url: url, statusCode: 302, httpVersion: nil,
                headerFields: ["Location": next]
            )!
            return (r, Data())
        })
        await assertFetchThrows(.tooManyRedirects) {
            try await reader.fetch(url: "https://public.example/hop0", maxCharacters: 12_000)
        }
        // 首发 1 次 + 跟随 5 次跳转 = 6 次请求，第 6 次响应仍是跳转时停止，不再发第 7 次
        #expect(recorder.urls.count == 6)
    }

    // MARK: - 响应类型、大小与截断

    @Test("text/markdown 与 text/plain 直接 passthrough 保留 # 号")
    func markdownAndPlainPassthrough() async throws {
        let markdown = "# 一级标题\n\n保留 **加粗** 与 #tag，不做 HTML 剥离"
        let reader = WebPageReader(
            hostResolver: { _ in ["93.184.216.34"] },
            performRequest: { request in
                let r = HTTPURLResponse(
                    url: request.url!, statusCode: 200, httpVersion: nil,
                    headerFields: ["Content-Type": "text/markdown; charset=utf-8"]
                )!
                return (r, Data(markdown.utf8))
            }
        )
        let page = try await reader.fetch(url: "https://public.example/doc.md", maxCharacters: 12_000)
        #expect(page.isPassthrough)
        #expect(!page.truncated)
        #expect(page.text == markdown, "passthrough 必须原样保留 # 与 markdown 符号")
        #expect(page.text.contains("<page") == false)

        let plainReader = WebPageReader(
            hostResolver: { _ in ["93.184.216.34"] },
            performRequest: { request in
                let r = HTTPURLResponse(
                    url: request.url!, statusCode: 200, httpVersion: nil,
                    headerFields: ["Content-Type": "text/plain"]
                )!
                return (r, Data("plain text <tag> 原样".utf8))
            }
        )
        let plain = try await plainReader.fetch(url: "https://public.example/a.txt", maxCharacters: 12_000)
        #expect(plain.isPassthrough)
        #expect(plain.text == "plain text <tag> 原样")
    }

    @Test("超大 Content-Length 与实际超限 body 拒绝，二进制/PDF/图片类型拒绝")
    func sizeAndContentTypeLimits() async throws {
        // Content-Length 声明超限（即使本次假 transport body 很小也必须在读取前拦）
        let bigHeader = WebPageReader(hostResolver: { _ in ["93.184.216.34"] }, performRequest: { request in
            let r = HTTPURLResponse(
                url: request.url!, statusCode: 200, httpVersion: nil,
                headerFields: ["Content-Type": "text/html", "Content-Length": "\(9 * 1024 * 1024)"]
            )!
            return (r, Data("<html><body>tiny</body></html>".utf8))
        })
        await assertFetchThrows(.tooLarge) {
            try await bigHeader.fetch(url: "https://public.example/big", maxCharacters: 12_000)
        }

        // 实际 data.count 超限
        let bigBody = WebPageReader(hostResolver: { _ in ["93.184.216.34"] }, performRequest: { request in
            let r = HTTPURLResponse(
                url: request.url!, statusCode: 200, httpVersion: nil,
                headerFields: ["Content-Type": "text/plain"]
            )!
            return (r, Data(repeating: 0x61, count: 8 * 1024 * 1024 + 16))
        })
        await assertFetchThrows(.tooLarge) {
            try await bigBody.fetch(url: "https://public.example/big2", maxCharacters: 12_000)
        }

        for mime in ["application/pdf", "image/png", "application/octet-stream"] {
            let reader = WebPageReader(hostResolver: { _ in ["93.184.216.34"] }, performRequest: { request in
                let r = HTTPURLResponse(
                    url: request.url!, statusCode: 200, httpVersion: nil,
                    headerFields: ["Content-Type": mime]
                )!
                return (r, Data([0x25, 0x50, 0x44, 0x46, 0x00, 0xFF]))
            })
            do {
                _ = try await reader.fetch(url: "https://public.example/file", maxCharacters: 12_000)
                Issue.record("应当拒绝 \(mime)")
            } catch let error as WebPageError {
                guard case .unsupportedContentType = error else {
                    Issue.record("期望 unsupportedContentType，实际 \(error)")
                    continue
                }
                #expect(error.localizedDescription.contains("不支持的网页内容类型"))
            } catch {
                Issue.record("非预期错误类型 \(error)")
            }
        }
    }

    @Test("HTML 提取、无 Content-Type 嗅探 HTML、空正文与 HTTP 错误与 12000 截断")
    func htmlExtractionTruncationAndErrors() async throws {
        let html = """
        <!doctype html><html><head><title>文章标题</title></head>
        <body><nav>导航不该进来</nav><article><p>第一段正文内容。</p><p>第二段正文内容。</p></article></body></html>
        """
        let reader = WebPageReader(
            hostResolver: { _ in ["93.184.216.34"] },
            performRequest: { request in
                let r = HTTPURLResponse(
                    url: request.url!, statusCode: 200, httpVersion: nil,
                    headerFields: ["Content-Type": "text/html; charset=utf-8"]
                )!
                return (r, Data(html.utf8))
            }
        )
        let page = try await reader.fetch(url: "https://public.example/post", maxCharacters: 12_000)
        #expect(!page.isPassthrough)
        #expect(page.title == "文章标题")
        #expect(page.text.contains("第一段正文内容。"))
        #expect(!page.text.contains("导航不该进来"))
        #expect(!page.truncated)

        // FetchedPage 转换与 SearchPrompt 注入通道兼容
        let fetched = page.toFetchedPage()
        #expect(fetched.url == "https://public.example/post")
        #expect(fetched.text == page.text)
        #expect(page.fetchedPage == fetched)
        let block = SearchPrompt.pagesBlock([fetched])
        #expect(block.contains("<page_contents>"))
        #expect(block.contains("<page url=\"https://public.example/post\">"))

        // 无 Content-Type 但包含 <html
        let sniffReader = WebPageReader(hostResolver: { _ in ["93.184.216.34"] }, performRequest: { request in
            let r = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (r, Data("<html><body><p>嗅探正文 OK</p></body></html>".utf8))
        })
        let sniffed = try await sniffReader.fetch(url: "https://public.example/sniff", maxCharacters: 12_000)
        #expect(!sniffed.isPassthrough)
        #expect(sniffed.text.contains("嗅探正文 OK"))

        // 空正文（纯 JS 页面）
        let jsOnly = WebPageReader(hostResolver: { _ in ["93.184.216.34"] }, performRequest: { request in
            let r = HTTPURLResponse(
                url: request.url!, statusCode: 200, httpVersion: nil,
                headerFields: ["Content-Type": "text/html"]
            )!
            return (r, Data("<html><head></head><body><script>bootApp()</script></body></html>".utf8))
        })
        do {
            _ = try await jsOnly.fetch(url: "https://public.example/js", maxCharacters: 12_000)
            Issue.record("纯 JS 空正文应当抛错")
        } catch let error as WebPageError {
            #expect(error == .emptyContent)
            #expect(error.localizedDescription.contains("网页正文为空"))
        }

        // HTTP 404
        let notFound = WebPageReader(hostResolver: { _ in ["93.184.216.34"] }, performRequest: { request in
            let r = HTTPURLResponse(url: request.url!, statusCode: 404, httpVersion: nil, headerFields: nil)!
            return (r, Data("not found".utf8))
        })
        await assertFetchThrows(.httpError(404)) {
            try await notFound.fetch(url: "https://public.example/404", maxCharacters: 12_000)
        }

        // 长文截断：尽量在换行边界截断并附 [正文已截断]
        let paragraph = String(repeating: "这是一段用于验证截断的正文内容。", count: 30) // 450 字/段
        let longText = (0..<40).map { "\(paragraph) 段落\($0)" }.joined(separator: "\n\n")
        let longReader = WebPageReader(hostResolver: { _ in ["93.184.216.34"] }, performRequest: { request in
            let r = HTTPURLResponse(
                url: request.url!, statusCode: 200, httpVersion: nil,
                headerFields: ["Content-Type": "text/plain"]
            )!
            return (r, Data(longText.utf8))
        })
        let truncated = try await longReader.fetch(url: "https://public.example/long", maxCharacters: 12_000)
        #expect(truncated.truncated)
        #expect(truncated.text.hasSuffix("\n\n[正文已截断]"))
        #expect(truncated.text.count <= 12_000)
        #expect(truncated.text.contains("段落"))
    }

    // MARK: - HTMLTextExtractor fixtures

    @Test("属性里带 >、script/style 里带 < > 与注释不会切断正文或泄漏代码")
    func tokenizerHandlesAnglesInAttrsAndScripts() {
        let html = """
        <html><head><title>属性测试 &amp; 标题</title>
        <style>.nav > a { content: "<span>fake</span>"; }</style>
        </head>
        <body>
          <nav>顶部导航</nav>
          <!-- 这是一个秘密注释 secret-comment -->
          <div data-x="a>b" data-y='c<d' class="card">
            <script>if (a<b) { var s = "</div><p>假段落</p>"; alert(1>2); }</script>
            <article>
              <h1>主标题</h1>
              <p>第一段包含 <strong>加粗</strong> 与 <a href="https://example.com">链接文字</a>。</p>
              <p>第二段 &amp; &lt;保留大于小于&gt; &nbsp; 空格。</p>
            </article>
          </div>
          <footer>底部版权信息</footer>
        </body></html>
        """
        let result = HTMLTextExtractor.extract(from: html)
        #expect(result.title == "属性测试 & 标题")
        let text = result.text
        #expect(text.contains("主标题"))
        #expect(text.contains("第一段包含 加粗 与 链接文字。"))
        #expect(text.contains("&lt;保留大于小于&gt;") == false, "命名实体 &lt; &gt; 必须解码")
        #expect(text.contains("<保留大于小于>"))
        #expect(!text.contains("顶部导航"))
        #expect(!text.contains("底部版权信息"))
        #expect(!text.contains("secret-comment"))
        #expect(!text.contains("alert"))
        #expect(!text.contains("假段落"))
        #expect(!text.contains("fake"))
        #expect(!text.contains("data-x"))
        #expect(!text.contains("\n\n\n"), "连续空行要压缩到最多一个空行")
    }

    @Test("article 优先且多 article 取最长，main 次之，正文为空回退")
    func containerPriorityAndFallbacks() {
        // 多 article 取文本最长者，忽略 nav/aside
        let multiArticle = """
        <body>
          <nav>NAV_MARK</nav>
          <article><p>短</p></article>
          <article><p>这是一篇更长的文章正文，包含足够多的事实细节与数据，应该被选中。</p></article>
          <aside>ASIDE_MARK</aside>
        </body>
        """
        let r1 = HTMLTextExtractor.extract(from: multiArticle)
        #expect(r1.text.contains("更长文章") || r1.text.contains("更长的文章"))
        #expect(!r1.text.contains("短\n") && r1.text.trimmingCharacters(in: .whitespacesAndNewlines) != "短")
        #expect(!r1.text.contains("NAV_MARK"))
        #expect(!r1.text.contains("ASIDE_MARK"))

        // 没有 article 用 main
        let mainHTML = """
        <html><body><header>HEADER_MARK</header><main><h2>小节</h2><p>MAIN_BODY_MARK</p><ul><li>列表甲</li><li>列表乙</li></ul></main></body></html>
        """
        let r2 = HTMLTextExtractor.extract(from: mainHTML)
        #expect(r2.text.contains("MAIN_BODY_MARK"))
        #expect(r2.text.contains("列表甲"))
        #expect(r2.text.contains("- 列表甲") || r2.text.contains("-列表甲"))
        #expect(!r2.text.contains("HEADER_MARK"))

        // article 存在但正文为空 -> 回退到有内容的正文
        let emptyArticle = """
        <html><body><article><img src="x.png" alt=""></article><div><p>FALLBACK_PARAGRAPH</p></div></body></html>
        """
        let r3 = HTMLTextExtractor.extract(from: emptyArticle)
        #expect(r3.text.contains("FALLBACK_PARAGRAPH"))

        // 没有 article/main/body 的普通段落也能提取
        let bare = "<div><p>裸段落 A</p><p>裸段落 B</p></div>"
        let r4 = HTMLTextExtractor.extract(from: bare)
        #expect(r4.text.contains("裸段落 A") && r4.text.contains("裸段落 B"))

        // title 缺失时用 og:title
        let og = "<html><head><meta property=\"og:title\" content=\"OG 标题 &amp; 副标题\"></head><body><p>正文</p></body></html>"
        let r5 = HTMLTextExtractor.extract(from: og)
        #expect(r5.title == "OG 标题 & 副标题")
    }

    @Test("HTML 命名实体、十进制/十六进制数字实体与非法 scalar 安全解码")
    func entityDecoding() {
        #expect(HTMLTextExtractor.decodeEntities("&amp;&lt;&gt;&quot;&apos;") == "&<>\"'")
        #expect(HTMLTextExtractor.decodeEntities("&mdash;&ndash;&hellip;&ldquo;&rdquo;&lsquo;&rsquo;&copy;&reg;") == "—–…“”‘’©®")
        #expect(HTMLTextExtractor.decodeEntities("&#20013;&#x6587;") == "中文")
        #expect(HTMLTextExtractor.decodeEntities("A&nbsp;B").contains("A") && HTMLTextExtractor.decodeEntities("A&nbsp;B").contains("B"))
        // 非法 scalar：surrogate、超出 Unicode 上限、0 —— 不 crash
        let invalid = HTMLTextExtractor.decodeEntities("前&#xD800;中&#1114112;后&#0;尾")
        #expect(invalid.contains("前") && invalid.contains("尾"))
        // 未知实体原样保留
        #expect(HTMLTextExtractor.decodeEntities("AT&T &unknownentity;") == "AT&T &unknownentity;")
    }

    @Test("表单 iframe noscript svg head 等内容整块排除")
    func excludedContainersSkipped() {
        let html = """
        <html><head><title>T</title><meta name="description" content="META_DESC"></head>
        <body>
        <form><input value="FORM_MARK"><label>FORM_LABEL</label></form>
        <iframe><p>IFRAME_MARK</p></iframe>
        <noscript>NOSCRIPT_MARK</noscript>
        <svg><text>SVG_MARK</text></svg>
        <article><p>唯一正文 MARK</p></article>
        </body></html>
        """
        let r = HTMLTextExtractor.extract(from: html)
        #expect(r.text.contains("唯一正文 MARK"))
        for banned in ["FORM_MARK", "FORM_LABEL", "IFRAME_MARK", "NOSCRIPT_MARK", "SVG_MARK", "META_DESC"] {
            #expect(!r.text.contains(banned), "不应包含 \(banned)")
        }
        #expect(r.title == "T")
    }

    // MARK: - ChatStore 链接自动预读集成

    @Test("发送带 URL 的消息自动预读正文并拼入 <page_contents>，与 C1 reminder 共存，完成后清理状态")
    func chatStorePrefetchesURLsIntoPrompt() async throws {
        let context = try makeCleanContext()
        let defaults = try isolatedDefaults()
        let reader = FakePageReader { url, maxChars in
            #expect(maxChars == 12_000)
            return FetchedWebPage(
                url: url,
                title: "示例文章",
                text: "ARTICLE_MARKER_网页正文事实_42",
                isPassthrough: false,
                truncated: false
            )
        }
        let box = StreamCaptureBox()
        var storeRef: ChatStore?

        let store = ChatStore(
            modelContext: context,
            runtime: RuntimeStore(),
            shouldSearch: { _, _ in
                // 模拟意图判断有网络延迟，链接抓取应与其并行而不是串行追加
                try? await _Concurrency.Task.sleep(for: .milliseconds(50))
                return false
            },
            stream: { question, _, _, _, includesSearch in
                box.capture(question: question, linkSummary: storeRef?.linkFetchSummary, includesSearch: includesSearch)
                return Self.textStream("已读完链接并回答")
            },
            defaults: defaults,
            webPageReader: reader
        )
        storeRef = store
        store.reload()

        await store.send("帮我看看 https://example.com/post 和 https://example.com/post 讲了啥")

        #expect(reader.requestedURLs == ["https://example.com/post"], "重复链接去重后只抓一次")
        #expect(box.question.contains("<page_contents>"), "预读正文必须走现有 <page_contents> 通道")
        #expect(box.question.contains("ARTICLE_MARKER_网页正文事实_42"))
        #expect(box.question.contains("<system-reminder>"), "C1 的日期 reminder 必须保留")
        #expect(box.question.contains("帮我看看 https://example.com/post 和 https://example.com/post 讲了啥"))
        #expect(box.includesSearch == true, "附带正文后 includesSearchResults 应为 true")
        #expect(box.linkFetchSummary?.contains("已附带") == true, "开始生成时胶囊展示已附带提示，实际：\(box.linkFetchSummary ?? "nil")")
        #expect(store.linkFetchSummary == nil, "发送完成后状态胶囊自动清理")
        #expect(store.isSending == false)
        #expect(store.messages.last?.content == "已读完链接并回答")
        #expect(!store.messages.contains { $0.role == .failure })
    }

    @Test("无链接、图片直链、代码标识符或寒暄不触发抓取")
    func chatStoreSkipsNonLinkMessages() async throws {
        let context = try makeCleanContext()
        let defaults = try isolatedDefaults()
        let reader = FakePageReader { url, _ in
            FetchedWebPage(url: url, text: "SHOULD_NOT_APPEAR")
        }
        let box = StreamCaptureBox()

        let store = ChatStore(
            modelContext: context,
            runtime: RuntimeStore(),
            shouldSearch: { _, _ in false },
            stream: { question, _, _, _, _ in
                box.capture(question: question, linkSummary: nil, includesSearch: false)
                return Self.textStream("收到")
            },
            defaults: defaults,
            webPageReader: reader
        )
        store.reload()

        for text in [
            "你好呀",
            "看看这张图片 https://example.com/cat.png 和 https://example.com/dog.JPG?size=2",
            "这是类型名 com.fi2zz.feral 和 user.id，不是网址",
        ] {
            await store.send(text)
        }

        #expect(reader.requestedURLs.isEmpty, "图片直链、代码标识符与普通寒暄绝不抓取")
        #expect(!box.question.contains("SHOULD_NOT_APPEAR"))
        #expect(box.linkFetchSummary == nil)

        // 单测 URL 提取规则本身：最多 2 个、去重、排除图片、只取 http(s)
        let extracted = ChatStore.extractLinkURLs(
            from: "先看 https://a.com/1，再看 https://b.com/2?x=.png 和图片 https://c.com/x.jpg 以及 https://a.com/1 重复 还有 https://d.com/4",
            limit: 2
        )
        #expect(extracted.count == 2)
        #expect(extracted.allSatisfy { !$0.hasSuffix(".jpg") })
        #expect(ChatStore.extractLinkURLs(from: "ftp://a.com https://ok.com/a", limit: 2) == ["https://ok.com/a"])
        #expect(ChatStore.extractLinkURLs(from: "链接见 [详情](https://example.com/post)。", limit: 2) == ["https://example.com/post"])
        #expect(ChatStore.extractLinkURLs(from: "https://en.wikipedia.org/wiki/Swift_(programming_language)", limit: 2) == ["https://en.wikipedia.org/wiki/Swift_(programming_language)"])
        #expect(ChatStore.extractLinkURLs(from: "变量名 abchttps://not-a-link.example 和 my_https://x.example", limit: 2).isEmpty)
    }

    @Test("链接抓取全部失败或部分失败均不阻塞发送、不弹致命错误，成功部分仍注入")
    func chatStoreLinkFetchFailureDoesNotBlockSend() async throws {
        let context = try makeCleanContext()
        let defaults = try isolatedDefaults()
        let reader = FakePageReader { url, _ in
            if url.contains("bad") {
                throw WebPageError.blockedHost
            }
            return FetchedWebPage(url: url, title: "好页面", text: "GOOD_PAGE_ONLY", isPassthrough: false)
        }
        let box = StreamCaptureBox()
        var storeRef: ChatStore?

        let store = ChatStore(
            modelContext: context,
            runtime: RuntimeStore(),
            shouldSearch: { _, _ in false },
            stream: { question, _, _, _, _ in
                box.capture(question: question, linkSummary: storeRef?.linkFetchSummary, includesSearch: false)
                return Self.textStream("正常回答")
            },
            defaults: defaults,
            webPageReader: reader
        )
        storeRef = store
        store.reload()

        // 全部失败
        await store.send("读一下 https://bad.example.com/1")
        #expect(store.messages.last?.content == "正常回答")
        #expect(!store.messages.contains { $0.role == .failure }, "链接读取失败绝不能落库 failure 错误气泡")
        #expect(!box.question.contains("<page_contents>"))
        #expect(box.linkFetchSummary?.contains("链接正文读取失败") == true)
        #expect(store.linkFetchSummary == nil)

        // 一个失败一个成功
        box.reset()
        await store.send("对比 https://good.example.com/ok 和 https://bad.example.com/2")
        #expect(store.messages.last?.content == "正常回答")
        #expect(box.question.contains("GOOD_PAGE_ONLY"))
        #expect(!box.question.contains("<page url=\"https://bad.example.com/2\""))
        #expect(box.linkFetchSummary?.contains("已附带") == true)
    }

    // MARK: - WebFetchTool 与 WebSearchTool 文案

    @Test("WebFetchTool 参数 schema、引用提示、主文本与透传说明与错误 ToolResult")
    @ContextTreeActor
    func webFetchToolContract() async throws {
        let reader = FakePageReader { url, maxChars in
            if url.contains("fail") {
                throw WebPageError.blockedHost
            }
            if url.contains("raw") {
                return FetchedWebPage(url: url, title: "", text: "# RAW_MD\nverbatim", isPassthrough: true, truncated: false)
            }
            return FetchedWebPage(url: url, title: "页面标题", text: "正文 \(maxChars)", isPassthrough: false, truncated: false)
        }
        let tool = WebFetchTool(reader: reader)

        #expect(tool.name == "web_fetch")
        #expect(tool.description.contains("web_fetch") == false || !tool.description.isEmpty)
        #expect(tool.riskLevel == .low)
        #expect((tool.timeout ?? 0) >= 25)

        let schema = tool.schema.objectValue
        let parameters = schema?["parameters"]?.objectValue
        #expect(parameters?["type"]?.stringValue == "object")
        #expect(parameters?["required"]?.arrayValue?.compactMap(\.stringValue) == ["url"])
        #expect(parameters?["properties"]?.objectValue?["url"]?.objectValue?["type"]?.stringValue == "string")
        #expect(parameters?["properties"]?.objectValue?["max_characters"]?.objectValue?["type"]?.stringValue == "integer")

        let mainResult = try await tool.call(ToolContext(ToolCall(
            name: "web_fetch",
            arguments: ["url": .string("https://example.com/a")]
        )))
        #expect(!mainResult.failed)
        #expect(mainResult.content.contains("The returned content is the main text extracted from the page."))
        #expect(mainResult.content.contains("正文 12000"), "默认 max_characters 应为 12000，实际：\(mainResult.content)")
        #expect(mainResult.content.contains("If you use it in your answer, cite this page as a markdown link, e.g. [title](url)."))

        let rawResult = try await tool.call(ToolContext(ToolCall(
            name: "web_fetch",
            arguments: ["url": .string("https://example.com/raw"), "max_characters": .int(500)]
        )))
        #expect(!rawResult.failed)
        #expect(rawResult.content.contains("full response body, returned verbatim."))
        #expect(rawResult.content.contains("# RAW_MD"))
        #expect(rawResult.content.contains("正文 500") == false)

        let failResult = try await tool.call(ToolContext(ToolCall(
            name: "web_fetch",
            arguments: ["url": .string("https://fail.example/")]
        )))
        #expect(failResult.failed)
        #expect(!failResult.content.isEmpty)
        #expect(failResult.content.contains("内网") || failResult.content.contains("失败"))
    }

    @Test("WebSearchTool description 引导深读，AgentRunner 子代理默认可用 web_fetch")
    @ContextTreeActor
    func agentRunnerRegistersWebFetchForChildren() async throws {
        #expect(WebSearchTool(sessionID: UUID()).description.contains("web_fetch"))

        let context = Context.root(name: "web-fetch-agent-test")
        let broker = await MainActor.run { AgentQuestionBroker() }
        let reader = FakePageReader { url, _ in
            FetchedWebPage(url: url, title: "深读页", text: "CHILD_FETCHED_BODY_999", isPassthrough: false)
        }
        let llm = FetchChildLlm()
        let runner = AgentRunner(
            context: context,
            provider: llm,
            sessionID: UUID(),
            questionBroker: broker,
            search: { _, _, _ in SearchBundle.empty },
            webPageReader: reader
        )

        let result = try await runner.run(
            system: "system",
            conversation: [],
            question: "深读这个链接 https://example.com/post",
            images: [],
            headers: [:]
        ) { _ in } onLive: { _ in }

        #expect(result.reply == "最终回答：已深读")
        #expect(result.subagents.first?.status == "success")
        #expect(result.subagents.first?.tools.contains("web_fetch") == true)
        #expect(llm.childSawFetchToolInTools)
        #expect(llm.childToolResultText.contains("CHILD_FETCHED_BODY_999"))
        #expect(reader.requestedURLs == ["https://example.com/post"])
    }

    // MARK: - 测试辅助

    private final class TransportRecorder: @unchecked Sendable {
        private let lock = NSLock()
        private var storage: [String] = []
        var urls: [String] {
            lock.lock()
            defer { lock.unlock() }
            return storage
        }
        func record(_ url: String) {
            lock.lock()
            storage.append(url)
            lock.unlock()
        }
    }

    private final class FakePageReader: WebPageFetching, @unchecked Sendable {
        private let lock = NSLock()
        private var calls: [(url: String, maxCharacters: Int)] = []
        private let handler: @Sendable (String, Int) async throws -> FetchedWebPage

        init(handler: @escaping @Sendable (String, Int) async throws -> FetchedWebPage) {
            self.handler = handler
        }

        var requestedURLs: [String] {
            lock.lock()
            defer { lock.unlock() }
            return calls.map(\.url)
        }

        func fetch(url: String, maxCharacters: Int) async throws -> FetchedWebPage {
            lock.lock()
            calls.append((url, maxCharacters))
            lock.unlock()
            return try await handler(url, maxCharacters)
        }
    }

    private final class StreamCaptureBox: @unchecked Sendable {
        private let lock = NSLock()
        private var _question = ""
        private var _linkFetchSummary: String?
        private var _includesSearch = false

        var question: String { lock.lock(); defer { lock.unlock() }; return _question }
        var linkFetchSummary: String? { lock.lock(); defer { lock.unlock() }; return _linkFetchSummary }
        var includesSearch: Bool { lock.lock(); defer { lock.unlock() }; return _includesSearch }

        func capture(question: String, linkSummary: String?, includesSearch: Bool) {
            lock.lock()
            _question = question
            _linkFetchSummary = linkSummary
            _includesSearch = includesSearch
            lock.unlock()
        }

        func reset() {
            lock.lock()
            _question = ""
            _linkFetchSummary = nil
            _includesSearch = false
            lock.unlock()
        }
    }

    private func assertFetchThrows(
        _ expected: WebPageError,
        _ operation: () async throws -> FetchedWebPage
    ) async {
        do {
            let page = try await operation()
            Issue.record("预期抛出 \(expected)，却成功返回了 \(page.url)")
        } catch let error as WebPageError {
            #expect(error == expected, "预期 \(expected)，实际 \(error)")
        } catch {
            Issue.record("预期 \(expected)，实际非 WebPageError：\(error)")
        }
    }

    private func makeCleanContext() throws -> ModelContext {
        let context = try TestStore.freshContext()
        for summary in try context.fetch(FetchDescriptor<ChatContextSummary>()) {
            context.delete(summary)
        }
        try context.save()
        return context
    }

    private func isolatedDefaults() throws -> UserDefaults {
        let defaults = try #require(UserDefaults(suiteName: "local-chat-webreader-\(UUID().uuidString)"))
        KimiConversationStore.startNew(in: defaults)
        return defaults
    }

    private static func textStream(_ text: String) -> AsyncThrowingStream<LlmStreamEvent, Error> {
        AsyncThrowingStream { continuation in
            continuation.yield(.textDelta(text))
            continuation.yield(.done(LlmStreamDone()))
            continuation.finish()
        }
    }
}

/// 子代理第一轮调用 web_fetch，第二轮根据工具返回收尾；主代理第一轮 spawn，第二轮汇总。
@ContextTreeActor
private final class FetchChildLlm: LlmProvider {
    let name = "fetch-child"
    private var parentCalls = 0
    private var childCalls = 0
    private(set) var childSawFetchToolInTools = false
    private(set) var childToolResultText = ""

    func chat(_ request: LlmRequest) async throws -> LlmResult {
        let isChild = request.messages.first?.content.contains("内部子助手") == true
        if isChild {
            childSawFetchToolInTools = (request.tools ?? []).contains {
                ($0.objectValue?["name"]?.stringValue ?? $0.objectValue?["function"]?.objectValue?["name"]?.stringValue) == "web_fetch"
            }
            childCalls += 1
            if childCalls == 1 {
                var result = LlmResult(content: "", provider: name, model: name)
                result.toolCalls = [
                    LlmToolCall(id: "wf-1", name: "web_fetch", arguments: #"{"url":"https://example.com/post"}"#)
                ]
                return result
            }
            childToolResultText = request.messages.map(\.content).joined(separator: "\n")
            return LlmResult(content: "子简报：已读链接", provider: name, model: name)
        }

        parentCalls += 1
        if parentCalls == 1 {
            var result = LlmResult(content: "", provider: name, model: name)
            result.toolCalls = [
                LlmToolCall(id: "sp-1", name: "spawn_agent", arguments: #"{"task":"读取 https://example.com/post 并总结"}"#)
            ]
            return result
        }
        return LlmResult(content: "最终回答：已深读", provider: name, model: name)
    }

    func chatStream(_ request: LlmRequest) -> AsyncThrowingStream<LlmStreamEvent, Error> {
        let isChild = request.messages.first?.content.contains("内部子助手") == true
        if isChild {
            childSawFetchToolInTools = (request.tools ?? []).contains {
                ($0.objectValue?["name"]?.stringValue ?? $0.objectValue?["function"]?.objectValue?["name"]?.stringValue) == "web_fetch"
            }
            childCalls += 1
            if childCalls == 1 {
                return AsyncThrowingStream { continuation in
                    var done = LlmStreamDone()
                    done.toolCalls = [
                        LlmToolCall(id: "wf-1", name: "web_fetch", arguments: #"{"url":"https://example.com/post"}"#)
                    ]
                    continuation.yield(.done(done))
                    continuation.finish()
                }
            }
            childToolResultText = request.messages.map(\.content).joined(separator: "\n")
            return AsyncThrowingStream { continuation in
                continuation.yield(.textDelta("子简报：已读链接"))
                continuation.yield(.done(LlmStreamDone()))
                continuation.finish()
            }
        }
        return AsyncThrowingStream { $0.finish() }
    }
}
