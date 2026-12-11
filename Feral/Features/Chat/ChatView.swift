import Combine
import SwiftUI
import UIKit

/// 会话详情：消息流 + 输入框 + 顶部返回 / 模型 / 会话操作。由 HomeView 的导航栈推入。
struct ChatView: View {
    let store: ChatStore
    let selectedModel: ChatModel
    @Binding var speechEnabled: Bool
    let onBack: () -> Void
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

    var body: some View {
        ChatSurface(toast: toast) {
            ChatHeader(onBack: onBack) {
                headerCenter
            } trailing: {
                headerTrailing
            }
        } content: {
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
        .sheet(isPresented: $isShowingAgentActivity) {
            AgentActivityPanel(model: agentActivityModel) {
                store.stop()
            }
        }
        .onReceive(NotificationCenter.default.publisher(
            for: UIResponder.keyboardWillShowNotification
        )) { _ in
            keyboardVisible = true
        }
        .onReceive(NotificationCenter.default.publisher(
            for: UIResponder.keyboardWillHideNotification
        )) { _ in
            keyboardVisible = false
        }
        .task { store.reload() }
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
            guard newCount > oldCount, store.messages.last?.role == .user else { return }
            scroll.userDidSend()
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
    }

    private var headerCenter: some View {
        ChatModelButton(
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
    private var headerTrailing: some View {
        GlassCircleButton(
            systemImage: "square.and.pencil",
            label: "新会话",
            action: onStartNewConversation
        )
        .accessibilityIdentifier("chat.newConversation")

        // 完全空白的新会话没有可置顶 / 重命名 / 删除的内容。
        if !store.conversationIsEmpty {
            conversationMenuButton
        }
    }

    @ViewBuilder
    private var bottomBanners: some View {
        if store.isSending,
           store.isAgentEnabled,
           !agentActivityModel.subagents.isEmpty {
            AgentActivityCapsule(model: agentActivityModel) {
                isShowingAgentActivity = true
            }
            .padding(.horizontal, 16)
            .transition(.move(edge: .bottom).combined(with: .opacity))
        }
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
                onOpenSettings: onOpenSettings,
                onError: showToast,
                onWillStartRecording: { speaker.stop() }
            )
        }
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
