import FeralSharedCore
import KimiKit
import MarkdownUI
import SwiftUI
import UIKit

/// Kimi `:btw` 旁路速问浮层：只读、不打断主任务、可多轮追问。
/// 顶部说明 + 消息列表（Markdown / reasoning 折叠 / fork_boundary 标签）+ 底部输入与停止/结束。
struct BtwChatSheet: View {
    let store: RemoteMonitorStore
    let server: RemoteServer
    let rootSessionID: String
    let btwAgentID: String
    let initialQuestion: String?

    @Environment(\.dismiss) private var dismiss
    @State private var inputText = ""
    @State private var isSending = false
    @State private var isClosing = false
    @State private var showingEndConfirm = false
    @State private var didSendInitial = false
    @State private var expandedReasoningIDs: Set<String> = []
    @State private var toast = ChatToastModel()

    init(
        server: RemoteServer,
        rootSessionID: String,
        btwAgentID: String,
        initialQuestion: String? = nil,
        store: RemoteMonitorStore
    ) {
        self.store = store
        self.server = server
        self.rootSessionID = rootSessionID
        self.btwAgentID = btwAgentID
        self.initialQuestion = initialQuestion
    }

    private var rootID: String { KimiScope.root(rootSessionID) }
    private var pureAgentID: String { KimiScope.pureAgent(btwAgentID) }
    private var scopedKey: String {
        KimiSubagentKey.scopeKey(sessionID: rootID, agentID: pureAgentID)
    }
    private var transcript: RemoteSubagentTranscript? {
        store.subagentTranscripts[scopedKey]
    }
    private var messages: [RemoteMessage] { transcript?.messages ?? [] }
    private var isEnded: Bool {
        store.isBtwEnded(agentID: pureAgentID, sessionID: rootID)
    }
    private var isRunning: Bool {
        !isEnded && store.activeSessionIDs.contains(scopedKey)
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            infoBar
            Divider()
            messageList
            Divider()
            composer
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(FeralTheme.chatBackground)
        .chatToast(toast)
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        .alert("结束这条旁路对话？", isPresented: $showingEndConfirm) {
            Button("结束", role: .destructive) {
                _Concurrency.Task { await closeAndDismiss() }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("关闭后旁路记录不再保留在主任务中。")
        }
        .task(id: scopedKey) {
            store.markPresentedBtw(agentID: pureAgentID)
            await store.activateBtwSession(sessionID: rootID, agentID: pureAgentID)
            let initial = initialQuestion?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if !initial.isEmpty, !didSendInitial {
                didSendInitial = true
                await send(initial, clearInput: false)
            }
        }
        .onAppear { store.markPresentedBtw(agentID: pureAgentID) }
        .onDisappear { store.markPresentedBtw(agentID: nil) }
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text("旁路速问")
                    .font(.headline)
                Text(isEnded
                     ? "旁路对话已结束"
                     : "不离开当前会话的只读速问")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            Button(isEnded ? "完成" : "结束") {
                if isEnded {
                    _Concurrency.Task { await closeAndDismiss() }
                } else {
                    showingEndConfirm = true
                }
            }
            .font(.caption.weight(.semibold))
            .buttonStyle(.bordered)
            .controlSize(.small)
            .disabled(isClosing)
            .accessibilityIdentifier("remote.btw.end")
        }
        .padding(.horizontal, 16)
        .padding(.top, 14)
        .padding(.bottom, 10)
    }

    private var infoBar: some View {
        HStack(spacing: 6) {
            Image(systemName: "lock.fill")
                .font(.caption2)
            Text("只读速问 · 基于当前会话上下文，不影响主任务进度")
                .font(.caption2)
            Spacer(minLength: 0)
        }
        .foregroundStyle(.secondary)
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .accessibilityIdentifier("remote.btw.info")
    }

    private var messageList: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    if isEnded {
                        HStack(spacing: 6) {
                            Image(systemName: "checkmark.circle.fill")
                                .foregroundStyle(.secondary)
                            Text("旁路对话已结束")
                                .font(.caption.weight(.medium))
                                .foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity, alignment: .center)
                        .padding(.vertical, 6)
                        .accessibilityIdentifier("remote.btw.ended")
                    }
                    if messages.isEmpty, transcript?.isLoading == true {
                        VStack(spacing: 8) {
                            ProgressView().controlSize(.small)
                            Text("正在加载旁路对话…")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 36)
                    } else if messages.isEmpty,
                              let error = transcript?.error, !isEnded {
                        VStack(spacing: 10) {
                            Text(error)
                                .font(.callout)
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.center)
                            Button("重试") {
                                _Concurrency.Task {
                                    await store.loadBtwTranscript(
                                        sessionID: rootID, agentID: pureAgentID
                                    )
                                }
                            }
                            .buttonStyle(.bordered)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 36)
                    } else if messages.isEmpty, !isRunning {
                        Text("问一句配置、报错或术语；不会影响主任务继续运行。")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 36)
                    }
                    ForEach(messages) { message in
                        messageRow(message)
                            .id(btwRowID(message))
                    }
                    if isRunning {
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.small)
                            Text("正在思考…")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .id("btw-thinking")
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 16)
                .padding(.vertical, 14)
            }
            .onChange(of: messages.last?.id) { _, _ in
                withAnimation(.easeOut(duration: 0.18)) {
                    if isRunning {
                        proxy.scrollTo("btw-thinking", anchor: .bottom)
                    } else if let last = messages.last {
                        proxy.scrollTo(btwRowID(last), anchor: .bottom)
                    }
                }
            }
            .onChange(of: isRunning) { _, running in
                guard running else { return }
                withAnimation(.easeOut(duration: 0.18)) {
                    proxy.scrollTo("btw-thinking", anchor: .bottom)
                }
            }
        }
    }

    private func btwRowID(_ message: RemoteMessage) -> String {
        "btw-\(message.id)"
    }

    @ViewBuilder
    private func messageRow(_ message: RemoteMessage) -> some View {
        if message.kindHint == "fork_boundary" {
            ForkBoundaryRow(text: "继承主会话上下文的分界线")
        } else {
            switch message.role {
            case .user:
                HStack {
                    Spacer(minLength: 36)
                    Text(message.text)
                        .font(.callout)
                        .textSelection(.enabled)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(Color.accentColor.opacity(0.14), in: RoundedRectangle(cornerRadius: 16))
                }
                .frame(maxWidth: .infinity, alignment: .trailing)
            case .assistant:
                assistantRow(message)
            case .system:
                Text(message.text)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            case .shell:
                Text(message.text)
                    .font(.system(.caption, design: .monospaced))
                    .padding(8)
                    .background(.secondary.opacity(0.08), in: .rect(cornerRadius: 10))
            }
        }
    }

    private func assistantRow(_ message: RemoteMessage) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if !message.reasoning.isEmpty {
                let expanded = expandedReasoningIDs.contains(message.id)
                VStack(alignment: .leading, spacing: 6) {
                    Button {
                        withAnimation(.snappy(duration: 0.18)) {
                            if expanded {
                                expandedReasoningIDs.remove(message.id)
                            } else {
                                expandedReasoningIDs.insert(message.id)
                            }
                        }
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "chevron.right")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.tertiary)
                                .rotationEffect(.degrees(expanded ? 90 : 0))
                            Image(systemName: "brain")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                            Text(RemoteToolPresentation.reasoningTitle(
                                durationMilliseconds: message.reasoningDurationMilliseconds
                            ))
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.secondary)
                            Spacer(minLength: 0)
                        }
                        .frame(minHeight: 30)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(RemoteToolPresentation.reasoningTitle(
                        durationMilliseconds: message.reasoningDurationMilliseconds
                    ))
                    if expanded {
                        ReasoningText(text: message.reasoning)
                    }
                }
            }
            if !message.text.isEmpty {
                Markdown(MarkdownContent(MarkdownImagePreprocessor.process(message.text)))
                    .markdownTheme(FeralMarkdownTheme.theme)
                    .textSelection(.enabled)
            }
            if !message.tools.isEmpty {
                HStack(spacing: 4) {
                    Image(systemName: "wrench.and.screwdriver")
                        .font(.caption2)
                    Text("只读工具 \(message.tools.count) 次")
                        .font(.caption2)
                }
                .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 16))
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var composer: some View {
        VStack(alignment: .leading, spacing: 6) {
            if isEnded {
                Text("旁路对话已结束，无法继续发送")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 16)
            }
            HStack(alignment: .bottom, spacing: 8) {
                TextField(
                    isEnded ? "旁路对话已结束" : "继续追问（只读，不影响主任务）…",
                    text: $inputText,
                    axis: .vertical
                )
                .lineLimit(1...4)
                .font(.callout)
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .background(.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 16))
                .disabled(isEnded || isSending)
                .accessibilityIdentifier("remote.btw.input")

                if isRunning {
                    Button {
                        _Concurrency.Task {
                            await store.stopBtw(agentID: pureAgentID, sessionID: rootID)
                        }
                    } label: {
                        Image(systemName: "stop.fill")
                            .font(.subheadline.weight(.semibold))
                            .frame(width: 34, height: 34)
                    }
                    .buttonStyle(.bordered)
                    .tint(.red)
                    .clipShape(Circle())
                    .accessibilityLabel("停止旁路回答")
                    .accessibilityIdentifier("remote.btw.stop")
                }

                Button {
                    _Concurrency.Task { await send(inputText, clearInput: true) }
                } label: {
                    Group {
                        if isSending {
                            ProgressView().controlSize(.small)
                        } else {
                            Image(systemName: "arrow.up")
                                .font(.subheadline.weight(.semibold))
                        }
                    }
                    .frame(width: 34, height: 34)
                }
                .buttonStyle(.borderedProminent)
                .clipShape(Circle())
                .disabled(
                    isEnded || isSending
                        || inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                )
                .accessibilityLabel("发送旁路追问")
                .accessibilityIdentifier("remote.btw.send")
            }
            .padding(.horizontal, 12)
            .padding(.bottom, 10)
            .padding(.top, 8)
        }
    }

    private func send(_ raw: String, clearInput: Bool) async {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !isSending, !isEnded, !isClosing else { return }
        isSending = true
        defer { isSending = false }
        let error = await store.sendBtwMessage(
            agentID: pureAgentID, text: text, sessionID: rootID
        )
        if let error {
            toast.show(error)
        } else if clearInput {
            inputText = ""
        }
    }

    private func closeAndDismiss() async {
        guard !isClosing else { return }
        isClosing = true
        defer { isClosing = false }
        let closed = await store.closeBtwSession(
            agentID: pureAgentID, sessionID: rootID
        )
        if closed {
            dismiss()
        } else if let error = store.sendError {
            toast.show(error)
        }
    }
}
