import PhotosUI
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
    var allowsSearch = true
    var placeholder = "尽管问，或做个任务…"
    var willStartConversation: (() -> Void)? = nil
    var onOpenSettings: () -> Void = {}
    var onError: (String) -> Void = { _ in }
    /// 按住说话前停播；列表根页没有播报状态，保持默认空实现。
    var onWillStartRecording: () -> Void = {}

    @Environment(\.scenePhase) private var scenePhase

    @State private var draft = ""
    @State private var attachments: [PendingAttachment] = []
    @State private var photoSelection: [PhotosPickerItem] = []
    @State private var isPickingPhotos = false
    @State private var isPickingFiles = false
    @StateObject private var voice = VoiceInputController()

    var body: some View {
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
            onPickPhotos: { isPickingPhotos = true },
            onPickFiles: { isPickingFiles = true },
            onSend: { send() },
            onStop: { store?.stop() },
            onPasteImages: { addPastedImages($0) },
            onWillStartRecording: onWillStartRecording
        )
        .voiceModeOverlay(voice, title: modelTitle)
        .animation(.easeOut(duration: 0.15), value: voice.phase != .idle)
        .onAppear(perform: configureVoice)
        .onChange(of: resetToken) { _, _ in
            draft = ""
            attachments = []
        }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { voice.cancel() }
        }
        .onChange(of: photoSelection) { _, items in
            guard !items.isEmpty else { return }
            let remaining = max(0, ImageLoader.maxImages - imageCount)
            let picked = Array(items.prefix(remaining))
            photoSelection = []
            _Concurrency.Task { await addImages(picked) }
        }
        .photosPicker(
            isPresented: $isPickingPhotos,
            selection: $photoSelection,
            maxSelectionCount: ImageLoader.maxImages,
            matching: .images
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
        allowsAttachments && ChatLlmConfig.selectedModel.acceptsImages
    }

    private func configureVoice() {
        voice.onTranscript = { text in
            draft = text
            let action = VoiceTranscriptDelivery.action(
                isSending: store?.isSending ?? false,
                isSearching: store?.isSearching ?? false
            )
            if action == .send { send(text: text) }
        }
        voice.onTranscriptForEditing = { text in
            draft = text
        }
    }

    private func send(text explicitText: String? = nil) {
        let text = explicitText ?? draft
        let pending = attachments
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !pending.isEmpty else {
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

    @MainActor
    private func addImages(_ items: [PhotosPickerItem]) async {
        for item in items {
            guard let data = try? await item.loadTransferable(type: Data.self) else { continue }
            do {
                attachments.append(try ImageLoader.load(data: data))
            } catch {
                onError(error.localizedDescription)
            }
        }
    }

    /// 粘贴板里的图片；和相册选择共用数量上限与压缩链路。
    private func addPastedImages(_ images: [UIImage]) {
        let remaining = max(0, ImageLoader.maxImages - imageCount)
        guard remaining > 0 else {
            onError("最多只能带 \(ImageLoader.maxImages) 张图片。")
            return
        }
        for image in images.prefix(remaining) {
            do {
                attachments.append(try ImageLoader.load(image: image))
            } catch {
                onError(error.localizedDescription)
            }
        }
    }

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

    private var imageCount: Int {
        attachments.filter(\.isImage).count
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
