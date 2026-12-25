import FeralSharedVoice
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// 输入条宿主：草稿、附件、语音、选择器和发送校验都在这里。
/// 列表根页和 Chat 详情共用，发送前可以插入「开新会话 + 导航」。
struct ChatComposerHost: View {
    let store: ChatStore?
    let modelTitle: String
    let keyboardVisible: Bool
    var resetToken: Int = 0
    var allowsAttachments = true
    var allowsImages = true
    var allowsSearch = true
    var placeholder = "尽管问，或做个任务…"
    var willStartConversation: (() -> Void)? = nil
    var onOpenSettings: () -> Void = {}
    var onError: (String) -> Void = { _ in }
    /// 按住说话前停播；列表根页没有播报状态，保持默认空实现。
    var onWillStartRecording: () -> Void = {}
    var sessionKey: VoiceSessionKey? = nil
    /// 外部草稿注入（如追问建议 chip 点击）：token 变化时若草稿为空则填入，非空则换行追加（绝不覆盖已有输入）。
    var draftInjection: (text: String, token: Int)? = nil

    @Environment(\.scenePhase) private var scenePhase

    @State private var draft = ""
    @State private var attachments: [PendingAttachment] = []
    @State private var editingAttachmentID: UUID?
    @State private var isPickingPhotos = false
    @State private var isPickingFiles = false
    @StateObject private var voice = VoiceInputController()
    @State private var boundVoiceKey: VoiceSessionKey?
    @State private var fallbackDraftID = UUID()
    @State private var awakeToken = UUID()

    private var currentVoiceKey: VoiceSessionKey {
        sessionKey ?? store.map { .localConversation($0.conversationID) }
            ?? .localDraft(fallbackDraftID)
    }

    var body: some View {
        VStack(spacing: 4) {
            if canSendSkillImmediately {
                HStack {
                    Spacer()
                    Button {
                        send()
                    } label: {
                        Label("发送技能", systemImage: "arrow.up")
                            .font(.caption.weight(.semibold))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                    }
                    .buttonStyle(.borderedProminent)
                    .accessibilityLabel("发送")
                    .accessibilityIdentifier("composer.send")
                }
                .padding(.horizontal, 16)
            }

            ChatComposer(
                text: $draft,
                isSending: store?.isSending ?? false,
                isSearching: store?.isSearching ?? false,
                keyboardVisible: keyboardVisible,
                attachments: attachments,
                imagesAllowed: imagesAllowed,
                allowsAttachments: allowsAttachments,
                placeholder: placeholder,
                voice: voice,
                onRemoveAttachment: { id in attachments.removeAll { $0.id == id } },
                onEditAttachment: { editingAttachmentID = $0 },
                onPickPhotos: { isPickingPhotos = true },
                onPickFiles: { isPickingFiles = true },
                onSend: { send() },
                onStop: { store?.stop() },
                onPasteImages: { attachments.appendPastedImages($0, onError: onError) },
                onWillStartRecording: onWillStartRecording
            )
        }
        .voiceModeOverlay(voice, title: modelTitle)
        .animation(.easeOut(duration: 0.15), value: voice.phase != .idle)
        .onAppear(perform: configureVoice)
        .onChange(of: resetToken) { _, _ in
            draft = ""
            attachments = []
        }
        .onChange(of: draftInjection?.token) { _, _ in
            guard let draftInjection else { return }
            draft = Self.mergedDraft(current: draft, injected: draftInjection.text)
        }
        .onChange(of: scenePhase) { _, phase in
            ScreenAwakeController.shared.setForegroundActive(phase == .active)
            if phase != .active { voice.cancel() }
        }
        .onChange(of: currentVoiceKey) { _, _ in
            voice.cancel()
            boundVoiceKey = nil
            configureVoice()
        }
        .onChange(of: voice.phase) { _, phase in
            if phase == .idle { ScreenAwakeController.shared.release(awakeToken) }
            else { ScreenAwakeController.shared.hold(awakeToken) }
        }
        .onDisappear {
            voice.cancel()
            ScreenAwakeController.shared.release(awakeToken)
        }
        .photoAttachmentPicker(
            isPresented: $isPickingPhotos,
            attachments: $attachments,
            editingAttachmentID: $editingAttachmentID,
            onError: onError
        )
        .fileImporter(
            isPresented: $isPickingFiles,
            allowedContentTypes: TextFileLoader.allowedContentTypes,
            allowsMultipleSelection: true
        ) { result in
            switch result {
            case .success(let urls): urls.forEach(addTextFile)
            case .failure(let error): onError(error.localizedDescription)
            }
        }
        .alert(
            voice.alert?.title ?? "",
            isPresented: voiceAlertBinding,
            presenting: voice.alert
        ) { alert in
            if alert.opensSettings {
                Button("去设置") {
                    voice.dismissAlert()
                    if alert == .missingKey {
                        onOpenSettings()
                    } else {
                        openSystemSettings()
                    }
                }
            }
            Button("好", role: .cancel) { voice.dismissAlert() }
        } message: { alert in
            Text(alert.message)
        }
    }

    private var imagesAllowed: Bool {
        allowsAttachments && allowsImages
    }

    /// 选中技能且空草稿、无附件、非发送/搜索中时可一键直接执行技能（ChatComposer 内部 canSend 不含技能态，
    /// 故在宿主侧补一个发送入口，不修改 ChatComposer.swift）。
    private var canSendSkillImmediately: Bool {
        guard store?.activeSkill != nil, store?.isSending == false, store?.isSearching == false else { return false }
        return draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && attachments.isEmpty
    }

    static func canSendDraft(_ draft: String, hasAttachments: Bool, activeSkill: ChatSkill?) -> Bool {
        !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || hasAttachments || activeSkill != nil
    }

    /// 外部文本填入草稿规则：空草稿直接填入；非空草稿按 `typeBelow` 换行追加，绝不覆盖已有输入。
    static func mergedDraft(current: String, injected: String) -> String {
        guard !injected.isEmpty else { return current }
        if current.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return injected
        }
        return current + "\n" + injected
    }

    private func configureVoice() {
        ScreenAwakeController.shared.setForegroundActive(scenePhase == .active)
        voice.onRecordingStarted = { boundVoiceKey = currentVoiceKey }
        voice.onTranscript = { deliverVoice($0, forEditing: false) }
        voice.onTranscriptForEditing = { deliverVoice($0, forEditing: true) }
    }

    private func deliverVoice(_ text: String, forEditing: Bool) {
        let result = VoiceTranscriptDelivery.decision(query: .init(
            text: text, boundKey: boundVoiceKey, currentKey: currentVoiceKey,
            forEditing: forEditing,
            isSending: store?.isSending ?? false, isSearching: store?.isSearching ?? false
        ))
        switch result {
        case let .send(value):
            draft = value
            send(text: value)
        case let .keepDraft(value): draft = value
        case .discardAndNotify:
            onError("已取消切走后完成的语音输入，避免发错会话")
        }
    }

    private func send(text explicitText: String? = nil) {
        let text = explicitText ?? draft
        let pending = attachments
        guard Self.canSendDraft(text, hasAttachments: !pending.isEmpty, activeSkill: store?.activeSkill) else {
            return
        }
        guard imagesAllowed || !pending.contains(where: \.isImage) else {
            onError("当前模型不支持图片，请切换到支持视觉的模型。")
            return
        }
        // 正在生成或搜索时不要把草稿清掉；语音转写也走这里，文本会留在输入框里等下一轮。
        guard ChatStore.allowsSending(
            isSending: store?.isSending ?? false,
            isSearching: store?.isSearching ?? false
        ) else { return }
        draft = ""
        attachments = []
        willStartConversation?()
        _Concurrency.Task {
            await store?.send(text, attachments: pending, searchEnabled: allowsSearch)
        }
    }

    // MARK: - 附件

    private func addTextFile(_ url: URL) {
        do {
            var attachment = try TextFileLoader.load(url: url)
            guard case .textFile(_, let name, let text) = attachment else { return }
            let remaining = max(0, TextFileLoader.maxTotalChars - textCharCount)
            guard remaining > 0 else {
                onError("文本附件总字数已达上限（\(TextFileLoader.maxTotalChars) 字）。")
                return
            }
            if text.count > remaining {
                attachment = .textFile(name: name, text: TextFileLoader.truncate(text, to: remaining))
            }
            attachments.append(attachment)
        } catch {
            onError(error.localizedDescription)
        }
    }

    private var textCharCount: Int {
        attachments.compactMap(\.text).reduce(0) { $0 + $1.count }
    }

    private var voiceAlertBinding: Binding<Bool> {
        Binding(get: { voice.alert != nil }, set: { if !$0 { voice.dismissAlert() } })
    }

    private func openSystemSettings() {
        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
        UIApplication.shared.open(url)
    }
}
