import UIKit
import WebKit

/// Pele 把 Mermaid 渲染成 SVG，这里用一块共享的离屏 `WKWebView` 截成图片。
///
/// 一份源码一次只渲染一张，请求按到达顺序串行；最后一张完成 `idleTimeout`
/// 后销毁 WebView，内存警告时立刻销毁。缓存和去重由 `MermaidCache` 负责。
@MainActor
final class MermaidWebViewRenderer: NSObject, WKNavigationDelegate {
    static let shared = MermaidWebViewRenderer()

    /// 最后一张图渲染完后，WebView（和它的 web content 进程）还能活多久。
    var idleTimeout: Duration = .seconds(60)

    /// 单张图最大渲染尺寸，再大显示时也会缩到屏幕宽度。
    private static let maxWidth: CGFloat = 1_200
    private static let maxHeight: CGFloat = 4_000
    private static let restingSize = CGSize(width: 800, height: 600)

    private var webView: WKWebView?
    private var loadTask: Task<Void, Error>?
    private var loadContinuation: CheckedContinuation<Void, Error>?
    private var idleTask: Task<Void, Never>?
    private var tail: Task<Void, Never>?
    private var pending = 0
    private var memoryObserver: NSObjectProtocol?

    private override init() {
        super.init()
        memoryObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.purge() }
        }
    }

    deinit {
        if let memoryObserver {
            NotificationCenter.default.removeObserver(memoryObserver)
        }
    }

    /// `MermaidCache` 的默认渲染器。
    static func render(source: String, isDark: Bool) async -> UIImage? {
        await shared.image(source: source, isDark: isDark)
    }

    /// 渲染一张图；失败返回 nil（语法错误、页面加载失败、进程被杀都算）。
    func image(source: String, isDark: Bool) async -> UIImage? {
        idleTask?.cancel()
        let previous = tail
        let task = Task { @MainActor [weak self] () -> UIImage? in
            await previous?.value
            guard let self, !Task.isCancelled else { return nil }
            self.pending += 1
            defer { self.pending -= 1 }
            return await self.perform(source: source, isDark: isDark)
        }
        tail = Task { _ = await task.value }
        let result = await task.value
        if pending == 0 {
            scheduleIdle()
        }
        return result
    }

    /// 内存警告或进程结束时调用。
    func purge() {
        idleTask?.cancel()
        idleTask = nil
        reset()
    }

    // MARK: - 渲染

    private func perform(source: String, isDark: Bool) async -> UIImage? {
        do {
            let webView = try await readyWebView()
            guard let size = try await draw(source: source, isDark: isDark, in: webView) else {
                return nil
            }
            // 截图范围必须和页面内容一样大，否则会裁掉图或者留下空白。
            webView.frame = CGRect(origin: webView.frame.origin, size: size)
            webView.scrollView.contentInset = .zero
            webView.scrollView.scrollIndicatorInsets = .zero
            webView.scrollView.setContentOffset(.zero, animated: false)
            try? await Task.sleep(for: .milliseconds(50))
            let configuration = WKSnapshotConfiguration()
            configuration.rect = CGRect(origin: .zero, size: size)
            configuration.afterScreenUpdates = true
            return try await webView.takeSnapshot(configuration: configuration)
        } catch {
            reset()
            return nil
        }
    }

    private func draw(source: String, isDark: Bool, in webView: WKWebView) async throws -> CGSize? {
        let payload = try JSONSerialization.data(
            withJSONObject: ["source": source, "theme": isDark ? "dark" : "light"]
        )
        let argument = String(decoding: payload, as: UTF8.self)
        let value = try await webView.evaluateJavaScript("__renderMermaid(\(argument))")
        guard let json = value as? String,
              let result = try? JSONDecoder().decode(PageResult.self, from: Data(json.utf8)),
              result.error == nil,
              let width = result.width,
              let height = result.height,
              width >= 1,
              height >= 1
        else {
            return nil
        }
        return CGSize(width: width, height: height)
    }

    private struct PageResult: Decodable {
        let width: Double?
        let height: Double?
        let error: String?
    }

    // MARK: - 页面

    private func readyWebView() async throws -> WKWebView {
        if let webView, let loadTask, webView.window != nil {
            try await loadTask.value
            return webView
        }
        guard let page = Self.page, let host = Self.hostWindow() else {
            throw MermaidRenderError.unavailable
        }

        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.suppressesIncrementalRendering = true
        let webView = WKWebView(
            frame: CGRect(origin: CGPoint(x: -20_000, y: 0), size: Self.restingSize),
            configuration: configuration
        )
        webView.navigationDelegate = self
        webView.isUserInteractionEnabled = false
        webView.accessibilityElementsHidden = true
        webView.isInspectable = false
        webView.isOpaque = false
        webView.backgroundColor = .clear
        webView.scrollView.isScrollEnabled = false
        // 离屏窗口里 y=0 会吃进状态栏安全区，把页面内容整体往下顶。
        webView.scrollView.contentInsetAdjustmentBehavior = .never
        // 放进窗口、移到屏幕外：不在窗口里的 WKWebView 会被系统挂起。
        host.insertSubview(webView, at: 0)
        self.webView = webView

        let load: Task<Void, Error> = Task { @MainActor [weak self] in
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                guard let self else {
                    continuation.resume(throwing: MermaidRenderError.unavailable)
                    return
                }
                self.loadContinuation = continuation
                webView.loadHTMLString(page, baseURL: nil)
            }
        }
        loadTask = load
        do {
            try await load.value
        } catch {
            reset()
            throw error
        }
        return webView
    }

    private func reset() {
        webView?.navigationDelegate = nil
        webView?.removeFromSuperview()
        webView = nil
        loadTask = nil
        if let continuation = loadContinuation {
            loadContinuation = nil
            continuation.resume(throwing: MermaidRenderError.unavailable)
        }
    }

    /// WebView 销毁后，下一次渲染重新加载页面。
    private func scheduleIdle() {
        idleTask?.cancel()
        let timeout = idleTimeout
        idleTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: timeout)
            guard !Task.isCancelled, let self, self.pending == 0 else { return }
            self.reset()
        }
    }

    private static func hostWindow() -> UIWindow? {
        let windows = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)
        return windows.first(where: \.isKeyWindow) ?? windows.first
    }

    // MARK: - WKNavigationDelegate

    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction
    ) async -> WKNavigationActionPolicy {
        // 页面由字符串加载，除了 about:blank 什么都不放行。
        navigationAction.request.url?.absoluteString == "about:blank" ? .allow : .cancel
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        finishLoad()
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        finishLoad(throwing: error)
    }

    func webView(
        _ webView: WKWebView,
        didFailProvisionalNavigation navigation: WKNavigation!,
        withError error: Error
    ) {
        finishLoad(throwing: error)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        reset()
    }

    private func finishLoad(throwing error: Error? = nil) {
        guard let continuation = loadContinuation else { return }
        loadContinuation = nil
        if let error {
            continuation.resume(throwing: error)
        } else {
            continuation.resume()
        }
    }

    // MARK: - 页面内容

    private static let page: String? = {
        guard let url = Bundle.main.url(forResource: "pele.global", withExtension: "js"),
              let script = try? String(contentsOf: url, encoding: .utf8)
        else {
            return nil
        }
        return makePage(script: script)
    }()

    private static func makePage(script: String) -> String {
        // 内联脚本里的 `</script` 会提前结束标签，转义后仍是合法的 JS。
        let safeScript = script.replacingOccurrences(of: "</script", with: "<\\/script")
        return """
        <!doctype html>
        <html><head><meta charset="utf-8">
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; script-src 'unsafe-inline' 'unsafe-eval'; style-src 'unsafe-inline'">
        <meta name="viewport" content="width=device-width, initial-scale=1, maximum-scale=1">
        <style>
          html, body { margin: 0; padding: 0; background: transparent; }
          #diagram {
            display: inline-block;
            padding: 16px;
            line-height: 0;
            --pele-font: -apple-system, "SF Pro Text", "Helvetica Neue", sans-serif;
            --pele-font-mono: "SF Mono", Menlo, monospace;
            --pele-radius: 6px;
          }
          #diagram[data-theme="light"] {
            --pele-bg: #f2f2f7;
            --pele-fg: #1c1c1e;
            --pele-muted: #636366;
            --pele-line: #636366;
            --pele-surface: #ffffff;
            --pele-surface-alt: #e5e5ea;
            --pele-border: #c7c7cc;
            --pele-accent: #007aff;
            --pele-critical: #ff3b30;
            --pele-error: #ff3b30;
          }
          #diagram[data-theme="dark"] {
            --pele-bg: #1c1c1e;
            --pele-fg: #f2f2f7;
            --pele-muted: #98989d;
            --pele-line: #8e8e93;
            --pele-surface: #2c2c2e;
            --pele-surface-alt: #242426;
            --pele-border: #48484a;
            --pele-accent: #0a84ff;
            --pele-critical: #ff453a;
            --pele-error: #ff453a;
          }
          #diagram > svg { display: block; }
        </style>
        </head><body><div id="diagram"></div>
        <script>\(safeScript)</script>
        <script>
        window.__renderMermaid = function (payload) {
          try {
            var host = document.getElementById('diagram');
            host.dataset.theme = payload.theme === 'dark' ? 'dark' : 'light';
            var background = getComputedStyle(host).getPropertyValue('--pele-bg').trim();
            document.documentElement.style.background = background;
            document.body.style.background = background;
            var result = pele.render(payload.source, {
              idPrefix: 'mermaid-diagram',
              images: false,
              linkSchemes: ['http', 'https', 'mailto'],
              linkRel: 'noopener noreferrer'
            });
            if (!result || !result.svg || !(result.width > 0) || !(result.height > 0)) {
              throw new Error('No diagram');
            }
            host.innerHTML = result.svg;
            var element = host.querySelector('svg');
            if (!element) throw new Error('No diagram');
            var fit = Math.min(1, \(maxWidth) / result.width, \(maxHeight) / result.height);
            element.setAttribute('width', result.width * fit);
            element.setAttribute('height', result.height * fit);
            element.style.maxWidth = 'none';
            var rect = host.getBoundingClientRect();
            return JSON.stringify({ width: Math.ceil(rect.width), height: Math.ceil(rect.height) });
          } catch (error) {
            return JSON.stringify({ error: String((error && error.message) || error) });
          }
        };
        </script></body></html>
        """
    }
}

nonisolated enum MermaidRenderError: Error, Equatable {
    case unavailable
}
