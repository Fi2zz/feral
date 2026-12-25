import FeralSharedUI
import FeralSharedVoice
import FeralSharedCore
import SwiftUI
import UIKit

/// 会话详情：消息流 + 输入框 + 顶部返回 / 模型 / 会话操作。由 HomeView 的导航栈推入。
struct ChatView: View {
    let store: ChatStore
    let models: [ChatModel]
    let selectedModel: ChatModel
    @Binding var speechEnabled: Bool
    let onOpenSettings: () -> Void
    let onPickModel: (ChatModel) -> Void
    let onRenameCurrent: () -> Void
    let onDeleteCurrent: () -> Void
    let onStartNewConversation: () -> Void

    @Environment(\.scenePhase) private var scenePhase

    /// 自动播报 / 点播共用；工具栏扩展也要读它，所以保持 internal。
    @StateObject var speaker = TtsSpeaker()

    @State private var scroll = ChatScrollModel()
    @State private var toast = ChatToastModel()
    @State private var keyboardVisible = false
    @State private var isShowingModelPicker = false
    @State private var isShowingAgentActivity = false
    @State private var isShowingSkillManagement = false
    @State private var sharePayload: RemoteSharePayload?
    /// 点击追问建议 chip 后注入输入框草稿的载荷（token 单调递增，重复点同一条也会触发）。
    @State private var draftInjection: (text: String, token: Int)?

    var body: some View {
        ChatSurface(toast: toast) {
            ChatScrollSurface(
                signal: scrollSignal,
                resetID: store.conversationID,
                scroll: $scroll
            ) { width in
                ChatTranscript(
                    conversationID: store.conversationID,
                    messages: store.messages,
                    streamingText: store.streamingText,
                    streamingReasoning: store.streamingReasoning,
                    isSending: store.isSending,
                    isSearching: store.isSearching,
                    isAgentWorking: store.isSending && store.isAgentEnabled,
                    agentActivities: agentActivityModel.subagents,
                    subagentLive: store.liveSubagents,
                    speaker: speaker,
                    onDismissFailure: { id in store.deleteFailure(id) },
                    onStopSubagent: { id in store.stopSubagent(id) },
                    bubbleMaxWidth: width * 0.8,
                    pinnedID: scroll.pinnedID,
                    contextSummary: store.contextSummary
                )
            }
            .overlay {
                if !contentPresent {
                    Text("尽管问")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }
            .overlay(alignment: .bottom) {
                if disclaimerVisible {
                    ChatDisclaimerBar()
                }
            }
        } bottom: {
            ChatBottomBar(
                notice: speaker.notice,
                onDismissNotice: { speaker.clearNotice() },
                onNoticeSettings: {
                    speaker.clearNotice()
                    onOpenSettings()
                }
            ) {
                bottomBanners
            } composer: {
                composer
            }
            .animation(.easeOut(duration: 0.18), value: store.isSending)
        }
        // 聊天详情使用系统导航栏：模型和右侧两个按钮放进 toolbar。
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .principal) {
                modelButton
            }
            .sharedBackgroundVisibility(.hidden)
            ToolbarItem(placement: .topBarTrailing) {
                Button(action: onStartNewConversation) {
                    Image(systemName: "square.and.pencil")
                        .font(.system(size: 18, weight: .medium))
                        .foregroundStyle(.primary)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("新会话")
                .accessibilityIdentifier("chat.newConversation")
            }
            // 完全空白的新会话没有可置顶 / 重命名 / 删除的内容。
            if !store.conversationIsEmpty {
                ToolbarItem(placement: .topBarTrailing) {
                    conversationMenuButton
                }
            }
        }
        .sheet(isPresented: $isShowingAgentActivity) {
            AgentActivityPanel(model: agentActivityModel) {
                store.stop()
            }
        }
        .sheet(isPresented: $isShowingSkillManagement) {
            SkillManagementView(store: store)
        }
        .sheet(item: $sharePayload) { payload in
            if let url = payload.fileURL {
                RemoteShareSheet(items: [url])
            } else if let text = payload.text {
                RemoteShareSheet(items: [text])
            }
        }
        .task {
            store.reload()
            // 从列表页直接发起的会话：详情页出现时用户消息已经在库里了，
            // 不会再触发 messages.count 的 onChange；这里补一次钉住。
            if store.isSending,
               let last = store.messages.last,
               last.role == .user {
                scroll.pinToTop(last.id)
            }
        }
        .onChange(of: store.streamingText) { _, text in
            speaker.feed(text)
        }
        .onChange(of: store.isSending) { _, sending in
            if sending {
                speaker.beginTurn(autoPlay: speechEnabled)
            } else {
                speaker.endTurn(committed: lastAssistantSpeechItem())
            }
        }
        .onChange(of: store.messages.count) { oldCount, newCount in
            // 只认“新增了一条用户消息”：删除失败行、重载等变化不抢滚动。
            guard newCount > oldCount,
                  store.isSending,
                  let last = store.messages.last,
                  last.role == .user else { return }
            scroll.userDidSend()
            // ConversationKit 的 Push and Pin：把这条用户消息钉在顶部，
            // 助手回答在它下面长出来；用户一拖就自动解除。
            scroll.pinToTop(last.id)
        }
        .onChange(of: speechEnabled) { _, enabled in
            if !enabled { speaker.stop() }
        }
        .onChange(of: store.conversationID) { _, _ in
            speaker.stop()
        }
        .onChange(of: scenePhase) { _, phase in
            store.setAppActive(phase == .active)
            if phase != .active { speaker.stop() }
        }
        .onDisappear { speaker.stop() }
        .observesKeyboardVisibility($keyboardVisible)
    }

    private var modelButton: some View {
        ChatModelButton(
            models: models,
            model: selectedModel,
            isEnabled: true,
            agentEnabled: Binding(
                get: { store.isAgentEnabled },
                set: { store.setAgentEnabled($0) }
            ),
            isPresented: $isShowingModelPicker,
            onSelect: onPickModel
        )
    }

    @ViewBuilder
    private var bottomBanners: some View {
        if store.pendingAgentQuestion == nil {
            SkillPickerBar(store: store) {
                isShowingSkillManagement = true
            }
        }
        if let linkSummary = store.linkFetchSummary {
            HStack(spacing: 6) {
                Image(systemName: "link")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text(linkSummary)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(.secondary.opacity(0.1), in: .capsule)
            .frame(maxWidth: .infinity, alignment: .center)
            .accessibilityIdentifier("chat.linkFetchSummary")
        }
        if let status = store.compactionStatusText {
            HStack(spacing: 6) {
                if status != "已预约整理上下文" {
                    ProgressView()
                        .controlSize(.small)
                }
                Text(status)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(.secondary.opacity(0.1), in: .capsule)
            .frame(maxWidth: .infinity, alignment: .center)
            .accessibilityIdentifier("chat.compactionStatus")
        }
        if store.isSending,
           store.isAgentEnabled,
           !agentActivityModel.subagents.isEmpty {
            AgentActivityCapsule(model: agentActivityModel) {
                isShowingAgentActivity = true
            }
            .padding(.horizontal, 16)
            .transition(.move(edge: .bottom).combined(with: .opacity))
        }
        if showFollowUpBar {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(Array(store.followUpSuggestions.enumerated()), id: \.offset) { index, suggestion in
                        Button {
                            insertFollowUpSuggestion(suggestion)
                        } label: {
                            Text(suggestion)
                                .font(.caption)
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 7)
                                .background(.secondary.opacity(0.12), in: .capsule)
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("chat.followUpSuggestion.\(index)")
                    }
                }
                .padding(.horizontal, 16)
            }
            .accessibilityIdentifier("chat.followUpSuggestions")
        }
    }

    private var showFollowUpBar: Bool {
        !store.followUpSuggestions.isEmpty
            && store.pendingAgentQuestion == nil
            && !store.isSending
            && store.linkFetchSummary == nil
            && store.compactionStatusText == nil
    }

    /// 会话页顶部的「…」：置顶、重命名、删除当前会话，以及语音播报开关。
    private var conversationMenuButton: some View {
        ConversationActionMenu(
            isPinned: store.isPinned(store.conversationID),
            speechEnabled: speechEnabled,
            canDelete: !store.conversationIsEmpty,
            onTogglePin: {
                store.togglePinned(store.conversationID)
            },
            onRename: onRenameCurrent,
            onDelete: onDeleteCurrent,
            onToggleSpeech: {
                if !speechEnabled, !DeepSeekKeyStore.isSaved() {
                    speaker.presentMissingKey()
                } else {
                    speechEnabled.toggle()
                }
            },
            onCompactContext: { instruction in
                _Concurrency.Task { await store.compactContext(instruction: instruction) }
            },
            onRegenerateTitle: {
                _Concurrency.Task { await store.regenerateTitle(for: store.conversationID) }
            },
            onExportMarkdown: {
                exportMarkdownToShare()
            },
            onCopyMarkdown: {
                copyMarkdownToPasteboard()
            }
        ) {
            Image(systemName: "ellipsis")
                .font(.system(size: 18, weight: .medium))
                .foregroundStyle(.primary)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .accessibilityLabel("会话操作")
    }

    @ViewBuilder
    private var composer: some View {
        if let question = store.pendingAgentQuestion {
            AgentQuestionCard(
                question: question,
                onAnswer: { store.answerAgentQuestion($0) },
                onCancel: { store.cancelAgentQuestion() }
            )
        } else {
            ChatComposerHost(
                store: store,
                modelTitle: selectedModel.title,
                keyboardVisible: keyboardVisible,
                allowsImages: selectedModel.acceptsImages,
                onOpenSettings: onOpenSettings,
                onError: showToast,
                onWillStartRecording: { speaker.stop() },
                sessionKey: .localConversation(store.conversationID),
                draftInjection: draftInjection
            )
        }
    }

    private func currentExportTitle() -> String {
        store.conversations.first(where: { $0.id == store.conversationID })?.title ?? "对话"
    }

    private func exportMarkdownToShare() {
        do {
            let markdown = store.markdownForConversation(store.conversationID, includeReasoning: true)
            let url = try ChatMarkdownExporter.writeTemporaryMarkdownFile(
                title: currentExportTitle(),
                markdown: markdown
            )
            sharePayload = RemoteSharePayload(fileURL: url)
        } catch {
            showToast("导出 Markdown 失败，请重试")
        }
    }

    private func copyMarkdownToPasteboard() {
        UIPasteboard.general.string = store.markdownForConversation(store.conversationID, includeReasoning: true)
        showToast("已复制 Markdown")
    }

    private func insertFollowUpSuggestion(_ suggestion: String) {
        let nextToken = (draftInjection?.token ?? 0) + 1
        draftInjection = (text: suggestion, token: nextToken)
        store.clearFollowUpSuggestions()
    }

    private var scrollSignal: ChatScrollSignal {
        ChatScrollSignal(
            messageCount: store.messages.count,
            lastMessageID: store.messages.last?.id,
            streamingText: store.streamingText,
            streamingReasoning: store.streamingReasoning,
            isSending: store.isSending
        )
    }

    private var contentPresent: Bool {
        !store.messages.isEmpty || store.isSending
    }

    private var disclaimerVisible: Bool {
        contentPresent && !keyboardVisible
    }

    private func showToast(_ message: String) {
        toast.show(message)
    }

    private func lastAssistantSpeechItem() -> TtsSpeechItem? {
        // 只有最后一条是助手正文才朗读；失败消息 / 用户消息不碰上一轮内容。
        guard let last = store.messages.last, last.role == .assistant else { return nil }
        return TtsSpeechItem(id: last.id.uuidString, text: last.content)
    }

    private var agentActivityModel: AgentActivityModel {
        AgentActivityBuilder.build(
            events: store.agentProgress,
            pendingQuestion: store.pendingAgentQuestion,
            isSending: store.isSending
        )
    }
}
