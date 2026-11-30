import SwiftUI
import UIKit
import WebKit

/// SwiftUI 容器：加载本地 `chat.html`，把对话消息、流式文本、状态等
/// 通过 `TranscriptCommand` 桥接到 Web 端渲染。
struct ChatWebTranscript: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    let messages: [KimiChatMessage]
    let streamingText: String
    let streamingReasoning: String
    let isSending: Bool
    let isSearching: Bool
    let failure: String?
    let onDismissFailure: () -> Void

    @State private var loadFailed = false
    @State private var retryToken = 0

    var body: some View {
        let theme = colorScheme == .dark ? "dark" : "light"
        let fontScale = UIFontMetrics(forTextStyle: .body).scaledValue(for: 17) / 17
        _ = dynamicTypeSize // 让 Dynamic Type 变化触发 body 重算，从而更新 fontScale

        return ZStack {
            TranscriptWebView(
                loadFailed: $loadFailed,
                retryToken: retryToken,
                messages: messages,
                streamingText: streamingText,
                streamingReasoning: streamingReasoning,
                isSending: isSending,
                isSearching: isSearching,
                failure: failure,
                theme: theme,
                fontScale: fontScale,
                onDismissFailure: onDismissFailure
            )

            if loadFailed {
                VStack(spacing: 12) {
                    Text("聊天页加载失败")
                        .foregroundStyle(.secondary)
                    Button("重试") {
                        loadFailed = false
                        retryToken += 1
                    }
                }
                .padding()
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
            }
        }
    }
}

// MARK: - UIViewRepresentable

enum ChatWebResourceResolver {
    static func chatHTMLURL(in bundle: Bundle) -> URL? {
        bundle.url(forResource: "chat", withExtension: "html")
            ?? bundle.url(forResource: "chat", withExtension: "html", subdirectory: "ChatWeb")
    }
}

private struct TranscriptWebView: UIViewRepresentable {
    @Binding var loadFailed: Bool
    let retryToken: Int

    let messages: [KimiChatMessage]
    let streamingText: String
    let streamingReasoning: String
    let isSending: Bool
    let isSearching: Bool
    let failure: String?
    let theme: String
    let fontScale: Double
    let onDismissFailure: () -> Void

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()

        let schemeHandler = AttachmentSchemeHandler()
        config.setURLSchemeHandler(schemeHandler, forURLScheme: AttachmentSchemeHandler.scheme)

        let coordinator = context.coordinator
        config.userContentController.add(coordinator, name: "feral")

        let webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = coordinator
        webView.isOpaque = false
        webView.backgroundColor = .clear
        webView.scrollView.contentInsetAdjustmentBehavior = .never
        #if DEBUG
        webView.isInspectable = true
        #endif

        coordinator.webView = webView
        coordinator.schemeHandler = schemeHandler

        coordinator.loadPage(in: webView)
        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {
        let coordinator = context.coordinator

        if coordinator.lastRetryToken != retryToken {
            coordinator.lastRetryToken = retryToken
            coordinator.loadPage(in: webView)
        }

        coordinator.update(
            webView: webView,
            messages: messages,
            streamingText: streamingText,
            streamingReasoning: streamingReasoning,
            isSending: isSending,
            isSearching: isSearching,
            failure: failure,
            theme: theme,
            fontScale: fontScale
        )
    }

    func makeCoordinator() -> TranscriptWebViewCoordinator {
        TranscriptWebViewCoordinator(loadFailed: $loadFailed, onDismissFailure: onDismissFailure)
    }

    func dismantleUIView(_ uiView: WKWebView, coordinator: TranscriptWebViewCoordinator) {
        uiView.configuration.userContentController.removeScriptMessageHandler(forName: "feral")
    }

}

// MARK: - TranscriptWebViewCoordinator

@MainActor
final class TranscriptWebViewCoordinator: NSObject {
    private var pump: TranscriptCommandPump!
    private let onDismissFailure: () -> Void
    private var loadFailed: Binding<Bool>

    fileprivate var schemeHandler: AttachmentSchemeHandler?
    fileprivate weak var webView: WKWebView?
    fileprivate(set) var chatURL: URL?
    fileprivate(set) var lastRetryToken: Int = -1
    fileprivate(set) var isReady = false
    private var planner = TranscriptSyncPlanner()

    private var pendingStream: TranscriptCommand?
    private var streamTask: Task<Void, Never>?

    // 上一次 update 传入的状态，供 ready() 做全量同步。
    private var currentMessages: [KimiChatMessage] = []
    private var currentStreamingText: String = ""
    private var currentStreamingReasoning: String = ""
    private var currentIsSending: Bool = false
    private var currentIsSearching: Bool = false
    private var currentFailure: String?
    private var currentTheme: String = "light"
    private var currentFontScale: Double = 1.0

    init(loadFailed: Binding<Bool>, onDismissFailure: @escaping () -> Void) {
        self.loadFailed = loadFailed
        self.onDismissFailure = onDismissFailure
        super.init()

        let pump = TranscriptCommandPump { [weak self] command, completion in
            self?.send(command, completion: completion)
        }
        pump.onSendFailure = { [weak self] in
            self?.planner.noteSendFailure()
        }
        self.pump = pump
    }

    @discardableResult
    func loadPage(in webView: WKWebView, bundle: Bundle = .main) -> Bool {
        isReady = false
        guard let url = ChatWebResourceResolver.chatHTMLURL(in: bundle) else {
            chatURL = nil
            loadFailed.wrappedValue = true
            return false
        }
        chatURL = url
        loadFailed.wrappedValue = false
        webView.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
        return true
    }

    func update(
        webView: WKWebView,
        messages: [KimiChatMessage],
        streamingText: String,
        streamingReasoning: String,
        isSending: Bool,
        isSearching: Bool,
        failure: String?,
        theme: String,
        fontScale: Double
    ) {
        self.currentMessages = messages
        self.currentStreamingText = streamingText
        self.currentStreamingReasoning = streamingReasoning
        self.currentIsSending = isSending
        self.currentIsSearching = isSearching
        self.currentFailure = failure
        self.currentTheme = theme
        self.currentFontScale = fontScale

        updateSchemeHandlerImages(messages)

        // 页面未就绪时只保留最新状态，由 ready() 做一次全量同步。
        guard isReady else { return }
        synchronize()
    }

    // MARK: - Private

    private func ready() {
        isReady = true
        synchronize(forceReset: true)
    }

    private func synchronize(forceReset: Bool = false) {
        let snapshot = TranscriptSnapshotBuilder.snapshot(
            messages: currentMessages,
            theme: currentTheme,
            fontScale: currentFontScale
        )
        let commands = planner.commands(
            snapshot: snapshot,
            stream: .stream(
                text: currentStreamingText,
                reasoning: currentStreamingReasoning,
                // 搜索阶段只显示用户消息和搜索状态，别提前冒出「正在生成…」。
                active: currentIsSending && !currentIsSearching
            ),
            status: .status(searching: currentIsSearching, failure: currentFailure ?? ""),
            theme: .themeUpdate(currentTheme, fontScale: currentFontScale),
            forceReset: forceReset
        )
        let containsReset = commands.contains { $0.type == "reset" }
        if containsReset {
            streamTask?.cancel()
            streamTask = nil
            pendingStream = nil
        }

        for command in commands {
            if command.type == "stream", !containsReset {
                if currentIsSending {
                    enqueueStream(command)
                } else {
                    streamTask?.cancel()
                    streamTask = nil
                    pendingStream = nil
                    pump.enqueue(command)
                }
            } else {
                pump.enqueue(command)
            }
        }
    }

    private func updateSchemeHandlerImages(_ messages: [KimiChatMessage]) {
        var images: [UUID: Data] = [:]
        for attachment in messages.flatMap(\.attachments) {
            if attachment.kind == .image, let data = attachment.imageData {
                images[attachment.id] = data
            }
        }
        schemeHandler?.update(images: images)
    }

    private func enqueueStream(_ command: TranscriptCommand) {
        pendingStream = command
        // 如果已有 flush 在排队，只更新 pending 值；没有才开新 50 ms 窗口。
        guard streamTask == nil else { return }
        streamTask = Task { [weak self] in
            guard let self else { return }
            repeat {
                try? await Task.sleep(for: .milliseconds(50))
                guard self.isReady else {
                    self.pendingStream = nil
                    break
                }
                self.flushStream()
            } while self.pendingStream != nil
            self.streamTask = nil
        }
    }

    private func flushStream() {
        guard let command = pendingStream else { return }
        pendingStream = nil
        pump.enqueue(command)
    }

    private func send(_ command: TranscriptCommand, completion: @escaping (Error?) -> Void) {
        guard let webView else {
            completion(NSError(domain: "ChatWebTranscript", code: -1, userInfo: [NSLocalizedDescriptionKey: "WKWebView 已释放"]))
            return
        }
        do {
            let json = try command.jsonString()
            webView.evaluateJavaScript("window.feral.receive(\(json))") { [weak self] _, error in
                if error == nil, command.type == "reset" {
                    self?.planner.noteFullSyncSucceeded()
                }
                completion(error)
            }
        } catch {
            completion(error)
        }
    }
}

// MARK: - WKScriptMessageHandler

extension TranscriptWebViewCoordinator: WKScriptMessageHandler {
    func userContentController(
        _ userContentController: WKUserContentController,
        didReceive message: WKScriptMessage
    ) {
        guard let body = message.body as? [String: Any],
              let type = body["type"] as? String else { return }

        switch type {
        case "ready":
            ready()
        case "openLink":
            if let urlString = body["url"] as? String,
               let url = URL(string: urlString),
               let scheme = url.scheme?.lowercased(),
               scheme == "http" || scheme == "https" {
                UIApplication.shared.open(url)
            }
        case "copyCode":
            if let text = body["text"] as? String {
                UIPasteboard.general.string = text
            }
        case "dismissFailure":
            onDismissFailure()
        default:
            break
        }
    }
}

// MARK: - WKNavigationDelegate

extension TranscriptWebViewCoordinator: WKNavigationDelegate {
    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
    ) {
        if let url = navigationAction.request.url, url.isFileURL {
            decisionHandler(.allow)
        } else {
            decisionHandler(.cancel)
        }
    }

    func webView(
        _ webView: WKWebView,
        didFailProvisionalNavigation navigation: WKNavigation!,
        withError error: Error
    ) {
        isReady = false
        loadFailed.wrappedValue = true
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        isReady = false
        guard let url = chatURL else { return }
        webView.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
    }
}
