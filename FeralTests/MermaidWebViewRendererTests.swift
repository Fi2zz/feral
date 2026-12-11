import Testing
import UIKit

@testable import Feral

@Suite("Mermaid 渲染器")
@MainActor
struct MermaidWebViewRendererTests {
    @Test("把 mermaid 源码渲染成图片", .timeLimit(.minutes(1)))
    func rendersDiagram() async {
        let window = testWindow()
        defer { window.isHidden = true }

        let image = await MermaidWebViewRenderer.shared.image(
            source: "flowchart LR\n  A[开始] --> B{判断}\n  B -->|是| C[结束]",
            isDark: false
        )

        #expect(image != nil)
        #expect((image?.size.width ?? 0) > 100)
        #expect((image?.size.height ?? 0) > 50)
    }

    @Test("语法错误返回 nil，不留下坏页面", .timeLimit(.minutes(1)))
    func invalidSourceReturnsNil() async {
        let window = testWindow()
        defer { window.isHidden = true }

        let image = await MermaidWebViewRenderer.shared.image(
            source: "this is not a diagram",
            isDark: false
        )

        #expect(image == nil)
    }

    @Test("深色主题也能渲染", .timeLimit(.minutes(1)))
    func rendersDarkTheme() async {
        let window = testWindow()
        defer { window.isHidden = true }

        let image = await MermaidWebViewRenderer.shared.image(
            source: "graph TD\n  A[开始] --> B[结束]",
            isDark: true
        )

        #expect(image != nil)
        #expect((image?.size.width ?? 0) > 100)
    }

    @Test("宽图按上限渲染完整，不被裁掉", .timeLimit(.minutes(1)))
    func rendersWideDiagram() async {
        let window = testWindow()
        defer { window.isHidden = true }

        let image = await MermaidWebViewRenderer.shared.image(
            source: "flowchart LR\n  A[一] --> B[二] --> C[三] --> D[四] --> E[五] --> F[六]",
            isDark: false
        )

        #expect(image != nil)
        #expect((image?.size.width ?? 0) > 500)
        #expect((image?.size.width ?? 0) <= 1_300)
    }

    /// 离屏 WebView 必须挂在一个窗口里；单测没有 App 的窗口，自己造一个。
    private func testWindow() -> UIWindow {
        let scene = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .first
        let window: UIWindow
        if let scene {
            window = UIWindow(windowScene: scene)
        } else {
            window = UIWindow(frame: UIScreen.main.bounds)
        }
        window.frame = CGRect(x: 0, y: 0, width: 800, height: 600)
        window.isHidden = false
        return window
    }
}
