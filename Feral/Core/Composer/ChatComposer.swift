import FeralSharedVoice
import FeralSharedCore
import SwiftUI
import UIKit

/// 输入条：空着且没聚焦时是一行胶囊；聚焦或有内容时展开成卡片。
/// 形态参考 Kimi：左侧加号、右侧语音；有内容时语音左侧再出现发送。
struct ChatComposer: View {
    @Binding var text: String
    let isSending: Bool
    var isStopping = false
    let isSearching: Bool
    let keyboardVisible: Bool
    let attachments: [PendingAttachment]
    let imagesAllowed: Bool
    var allowsAttachments = true
    var placeholder = "尽管问，或做个任务…"
    let voice: VoiceInputController
    let onRemoveAttachment: (UUID) -> Void
    var onEditAttachment: (UUID) -> Void = { _ in }
    let onPickPhotos: () -> Void
    let onPickFiles: () -> Void
    let onSend: () -> Void
    let onStop: () -> Void
    /// 粘贴板里的图片；和相册选择走同一份附件逻辑。
    var onPasteImages: ([UIImage]) -> Void = { _ in }
    /// 按住说话前先停播；录音会把音频会话切到 `.record`。
    var onWillStartRecording: () -> Void = {}
    var isRemote = false
    var commands: [RemoteCommand] = []
    var mentionFiles: [RemoteFileEntry] = []
    /// 非 nil 时提及文件菜单改走宿主插入逻辑（Kimi 转为附件块且不重复塞 @path 文本）。
    var onPickMentionFile: ((RemoteFileEntry) -> Void)? = nil
    var remoteFiles: [RemoteFileAttachment] = []
    var allowsRemoteUpload = false
    var onRemoveRemoteFile: (UUID) -> Void = { _ in }
    var onRetryRemoteFile: (UUID) -> Void = { _ in }
    var onPickRemoteFiles: () -> Void = {}
    var onUploadRemoteFiles: () -> Void = {}
    var onSendDelivery: ((RemoteDelivery) -> Void)? = nil
    /// 历史输入入口（Kimi 本地持久化，仅填入草稿不自动发送）。
    var onShowPromptHistory: (() -> Void)? = nil

    private static let controlSize: CGFloat = 36
    private static let cornerRadius: CGFloat = 26

    @State private var focused = false

    /// 空输入时先显示轻量占位；点一下才放进真正的 TextField，避免抢走按住说话。
    @State private var isEditingText = false
    /// 只有用户点过占位区才在输入框出现时聚焦；只消费一次，视图重建不会抢焦点。
    @State private var shouldFocusOnAppear = false
    @State private var isVoiceMode = false
    /// 内联输入框的排版宽度；用来判断内容是否超过两行。
    @State private var editorWidth: CGFloat = 0
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    /// 放大到全屏编辑；草稿仍绑定同一份 `text`。
    @State private var isExpandedEditorPresented = false
    @State private var expandedFocused = false
    /// 从全屏页发送后，等 cover 真正消失再把焦点交还底部输入框，避免两边抢第一响应者。
    @State private var shouldRefocusInlineAfterDismiss = false

    private var isCompact: Bool {
        isVoiceFieldEmpty && !isEditingText && !isSending && !isSearching && !isVoiceMode
    }

    var body: some View {
        VStack(spacing: 0) {
            composerCard
                .padding(.horizontal, 16)

            if keyboardVisible {
                Color(uiColor: .systemBackground)
                    .frame(height: 24)
                    .frame(maxWidth: .infinity)
            }
        }
        .animation(.snappy(duration: 0.18), value: isCompact)
        .animation(.snappy(duration: 0.18), value: canSend)
        .animation(.snappy(duration: 0.18), value: attachments.count)
        .animation(.snappy(duration: 0.18), value: remoteFiles.count)
        .animation(.snappy(duration: 0.18), value: isVoiceMode)
        .onChange(of: voice.phase) { old, phase in
            if phase == .idle, old == .transcribing || !text.isEmpty {
                isVoiceMode = false
            }
        }
        .onChange(of: focused) { _, isFocused in
            if !isFocused, isVoiceFieldEmpty, !isVoiceMode, !isSending, !isSearching {
                isEditingText = false
            }
        }
        .onChange(of: isCompact) { _, compact in
            // 收起为紧凑条时清掉焦点，避免重新展开（如电脑重连）后自动聚焦输入框。
            if compact && focused { focused = false }
        }
        .fullScreenCover(
            isPresented: $isExpandedEditorPresented,
            onDismiss: refocusInlineAfterExpandedEditor
        ) {
            expandedEditor
        }
    }

    @ViewBuilder
    private var composerCard: some View {
        if isVoiceMode {
            voiceModeBar
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .glassSurface(
                    in: .rect(cornerRadius: Self.cornerRadius),
                    tint: Color(uiColor: .systemBackground).opacity(0.25)
                )
                .background(FeralTheme.composerBackground, in: .rect(cornerRadius: Self.cornerRadius))
                .shadow(color: .black.opacity(0.06), radius: 16, y: 5)
                .zIndex(1)
        } else if isCompact {
            compactBar
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .glassSurface(
                    in: .rect(cornerRadius: Self.cornerRadius),
                    tint: Color(uiColor: .systemBackground).opacity(0.25)
                )
                .background(FeralTheme.composerBackground, in: .rect(cornerRadius: Self.cornerRadius))
                .shadow(color: .black.opacity(0.06), radius: 16, y: 5)
                .zIndex(1)
        } else {
            expandedCard
                .padding(14)
                .glassSurface(
                    in: .rect(cornerRadius: Self.cornerRadius),
                    tint: Color(uiColor: .systemBackground).opacity(0.25)
                )
                .background(FeralTheme.composerBackground, in: .rect(cornerRadius: Self.cornerRadius))
                .shadow(color: .black.opacity(0.07), radius: 18, y: 6)
                .zIndex(1)
        }
    }

    // MARK: - 失焦：一行胶囊

    private var voiceModeBar: some View {
        HStack(spacing: 8) {
            if allowsAttachments {
                plusButton
            }

            Text(voice.phase == .transcribing ? "正在转写…" : "按住说话")
                .font(.body)
                .foregroundStyle(voice.phase == .recording ? .primary : .secondary)
                .frame(maxWidth: .infinity)
                .contentShape(Rectangle())
                .modifier(HoldToTalkModifier(
                    delay: .milliseconds(100),
                    enabled: true,
                    onPress: {
                        onWillStartRecording()
                        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                        voice.press()
                    },
                    onDrag: voice.dragChanged,
                    onRelease: voice.release,
                    onReleaseWithLocation: { voice.release(location: $0) },
                    onDragLocation: { voice.dragChanged(location: $0) },
                    onCancel: { voice.cancel() }
                ))
                .accessibilityAddTraits(.isButton)

            Button {
                isVoiceMode = false
                isEditingText = true
                focused = true
            } label: {
                controlGlyph("keyboard")
            }
            .buttonStyle(.plain)
            .accessibilityLabel("切换到键盘输入")
        }
    }

    private var compactBar: some View {
        HStack(spacing: 8) {
            if allowsAttachments {
                plusButton
            }

            Button {
                isEditingText = true
                shouldFocusOnAppear = true
            } label: {
                Text(placeholder)
                    .font(.body)
                    .foregroundStyle(Color(uiColor: .placeholderText))
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 2)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("输入消息")
            .accessibilityIdentifier("composer.input")

            voiceButton
        }
    }

    // MARK: - 聚焦 / 有内容：展开卡片

    private var expandedCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            if !attachments.isEmpty {
                attachmentStrip
            }
            editingField
            expandedBottomRow
        }
    }

    private var expandedBottomRow: some View {
        HStack(spacing: 8) {
            if allowsAttachments {
                plusButton
            }
            Spacer(minLength: 0)
            if !isSearching && !isSending {
                voiceButton
            }
            trailingControl
        }
    }

    // MARK: - 文本

    private var editingField: some View {
        let showsExpand = showsExpandButton
        return ZStack(alignment: .topLeading) {
            if text.isEmpty {
                Text(placeholder)
                    .font(.body)
                    .foregroundStyle(Color(uiColor: .placeholderText))
                    .padding(.horizontal, 2)
                    .allowsHitTesting(false)
            }
            ComposerTextEditor(
                text: $text,
                isFocused: $focused,
                allowsImages: imagesAllowed,
                onSend: send,
                onPasteImages: onPasteImages,
                avoidsTopTrailingControl: showsExpand,
                accessibilityIdentifier: "composer.input.field"
            )
            .frame(maxWidth: .infinity, alignment: .topLeading)
        }
        .overlay(alignment: .topTrailing) {
            if showsExpand {
                expandButton
            }
        }
        .onGeometryChange(for: CGFloat.self) { proxy in
            proxy.size.width
        } action: { width in
            editorWidth = width
        }
        .onAppear {
            guard shouldFocusOnAppear else { return }
            shouldFocusOnAppear = false
            if isVoiceFieldEmpty { focused = true }
        }
        .onChange(of: focused) { _, isFocused in
            if !isFocused && isVoiceFieldEmpty {
                isEditingText = false
            }
        }
    }

    private var showsExpandButton: Bool {
        // 读取环境字号，Dynamic Type 变化时重新按新字体重算行数。
        _ = dynamicTypeSize
        let font = UIFont.preferredFont(forTextStyle: .body)
        return ComposerTextMetrics.exceedsTwoLines(text, width: editorWidth, font: font)
    }

    private var isVoiceFieldEmpty: Bool {
        text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && attachments.isEmpty && remoteFiles.isEmpty
    }

    // MARK: - 放大编辑

    private var expandButton: some View {
        Button {
            // 先让出第一响应者，否则底部输入框会在 cover 里把焦点抢回去。
            focused = false
            isExpandedEditorPresented = true
        } label: {
            Image(systemName: "arrow.up.left.and.arrow.down.right")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.secondary)
                .frame(width: 28, height: 28)
                .background(.secondary.opacity(0.08), in: .rect(cornerRadius: 8))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("放大编辑")
        .accessibilityIdentifier("composer.expand")
    }

    private var expandedEditor: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Button {
                    closeExpandedEditor()
                } label: {
                    controlGlyph("xmark")
                }
                .buttonStyle(.plain)
                .accessibilityLabel("关闭放大编辑")
                .accessibilityIdentifier("composer.expand.close")

                Spacer(minLength: 0)

                trailingControlArea(
                    send: sendFromExpandedEditor,
                    stop: onStop,
                    delivery: onSendDelivery.map { action in
                        { choice in
                            closeExpandedEditor()
                            action(choice)
                        }
                    },
                    sendIdentifier: "composer.expanded.send"
                )
            }
            .padding(.horizontal, 20)
            .padding(.top, 8)

            if !attachments.isEmpty || !remoteFiles.isEmpty {
                attachmentStrip
                    .padding(.horizontal, 20)
                    .padding(.top, 10)
            }

            GeometryReader { proxy in
                ZStack(alignment: .topLeading) {
                    if text.isEmpty {
                        Text(placeholder)
                            .font(.body)
                            .foregroundStyle(Color(uiColor: .placeholderText))
                            .padding(.horizontal, 2)
                            .allowsHitTesting(false)
                    }
                    ComposerTextEditor(
                        text: $text,
                        isFocused: $expandedFocused,
                        allowsImages: imagesAllowed,
                        onSend: sendFromExpandedEditor,
                        onPasteImages: onPasteImages,
                        maxLines: nil,
                        fixedHeight: max(0, proxy.size.height - 20),
                        accessibilityIdentifier: "composer.expanded.input"
                    )
                }
                .padding(.horizontal, 20)
                .padding(.top, 12)
                .padding(.bottom, 8)
            }
        }
        .background(FeralTheme.chatBackground.ignoresSafeArea())
        .onAppear { expandedFocused = true }
    }

    private func closeExpandedEditor() {
        expandedFocused = false
        isExpandedEditorPresented = false
    }

    private func refocusInlineAfterExpandedEditor() {
        guard shouldRefocusInlineAfterDismiss else { return }
        shouldRefocusInlineAfterDismiss = false
        isEditingText = true
        focused = true
    }

    private func sendFromExpandedEditor() {
        // 空草稿或正在生成/搜索时保持全屏页，避免回车误关页面。
        guard canSend, !isSending, !isSearching else { return }
        // 发送后保持“继续输入”的体验，但焦点等 cover 消失后再还，避免键盘闪动。
        shouldRefocusInlineAfterDismiss = true
        closeExpandedEditor()
        onSend()
    }

    // MARK: - ＋

    private var plusButton: some View {
        Menu {
            if isRemote {
                Button {
                    onPickPhotos()
                } label: {
                    Label(imagesAllowed ? "照片" : "照片（当前模型不支持）", systemImage: "photo")
                }
                .disabled(!imagesAllowed)

                Button {
                    onPickRemoteFiles()
                } label: {
                    Label("选择文件", systemImage: "folder")
                }

                if allowsRemoteUpload {
                    Button {
                        onUploadRemoteFiles()
                    } label: {
                        Label("上传文件", systemImage: "arrow.up.doc")
                    }
                }

                if let onShowPromptHistory {
                    Button {
                        onShowPromptHistory()
                    } label: {
                        Label("历史输入", systemImage: "clock.arrow.circlepath")
                    }
                    .accessibilityIdentifier("remote.composer.history")
                }
                if !commands.isEmpty {
                    Section("命令") {
                        ForEach(commands) { command in
                            Button("/" + command.name) { text += "/" + command.name + " " }
                        }
                    }
                }
                if !mentionFiles.isEmpty {
                    Section("提及文件") {
                        ForEach(mentionFiles.prefix(30)) { file in
                            Button(file.path) {
                                if let onPickMentionFile {
                                    onPickMentionFile(file)
                                } else {
                                    text += "@" + file.path + " "
                                }
                            }
                        }
                    }
                }
            } else {
                Button {
                    onPickPhotos()
                } label: {
                    Label(imagesAllowed ? "照片" : "照片（当前模型不支持）", systemImage: "photo")
                }
                .disabled(!imagesAllowed)

                Button {
                    onPickFiles()
                } label: {
                    Label("文件", systemImage: "doc.text")
                }
            }
        } label: {
            controlGlyph("plus")
        }
        .tint(.primary)
        .accessibilityLabel(isRemote ? "插入命令或文件" : "添加附件")
        .accessibilityIdentifier(isRemote ? "remote.composer.plus" : "composer.attach")
    }

    // MARK: - 语音

    private var voiceButton: some View {
        Button {
            isVoiceMode = true
            isEditingText = false
            focused = false
        } label: {
            controlGlyph("dot.radiowaves.right")
        }
        .buttonStyle(.plain)
        .accessibilityLabel("按住说话")
        .accessibilityHint("点一下进入按住说话。")
        .accessibilityIdentifier("composer.voice")
    }

    // MARK: - 发送 / 停止

    private var trailingControls: ComposerTrailingControls {
        ComposerTrailingControls.resolve(
            isSending: isSending,
            canSend: canSend,
            hasDeliveryChoice: onSendDelivery != nil
        )
    }

    @ViewBuilder
    private var trailingControl: some View {
        trailingControlArea(send: send, stop: onStop, delivery: onSendDelivery)
    }

    @ViewBuilder
    private func trailingControlArea(
        send: @escaping () -> Void,
        stop: @escaping () -> Void,
        delivery: ((RemoteDelivery) -> Void)?,
        sendIdentifier: String = "composer.send"
    ) -> some View {
        if isStopping {
            ProgressView()
                .controlSize(.small)
                .frame(width: Self.controlSize, height: Self.controlSize)
                .accessibilityLabel("正在停止")
                .accessibilityIdentifier("composer.stop")
        } else if isSearching {
            ProgressView()
                .controlSize(.small)
                .frame(width: Self.controlSize, height: Self.controlSize)
                .accessibilityLabel("正在联网搜索")
        } else {
            HStack(spacing: 8) {
                if trailingControls.showsStop {
                    circle(
                        fill: .secondary.opacity(0.16),
                        icon: "stop.fill",
                        iconColor: .secondary,
                        label: "停止",
                        identifier: "composer.stop",
                        action: stop
                    )
                }
                if trailingControls.showsDeliveryMenu, let delivery {
                    // 只有在电脑正在工作时，插话/排队才有意义。
                    Menu {
                        Button {
                            delivery(.steer)
                        } label: {
                            Label("插话", systemImage: "arrow.turn.up.right")
                        }
                        Button {
                            delivery(.queue)
                        } label: {
                            Label("排队", systemImage: "text.badge.plus")
                        }
                    } label: {
                        sendCircle
                    }
                    .accessibilityLabel("发送")
                    .accessibilityIdentifier(sendIdentifier)
                } else if trailingControls.showsSend {
                    circle(
                        fill: Color(uiColor: .label),
                        icon: "arrow.up",
                        iconColor: Color(uiColor: .systemBackground),
                        label: "发送",
                        identifier: sendIdentifier,
                        action: send
                    )
                }
            }
        }
    }

    private var sendCircle: some View {
        Circle()
            .fill(Color(uiColor: .label))
            .frame(width: Self.controlSize, height: Self.controlSize)
            .overlay {
                Image(systemName: "arrow.up")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(Color(uiColor: .systemBackground))
            }
    }

    private func controlGlyph(_ systemName: String) -> some View {
        Image(systemName: systemName)
            .font(.system(size: 17, weight: .medium))
            .foregroundStyle(.primary)
            .frame(width: Self.controlSize, height: Self.controlSize)
            .background(FeralTheme.composerControl, in: .circle)
    }

    private func circle(
        fill: Color,
        icon: String,
        iconColor: Color,
        label: String,
        identifier: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Circle()
                .fill(fill)
                .frame(width: Self.controlSize, height: Self.controlSize)
                .overlay {
                    Image(systemName: icon)
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(iconColor)
                }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityIdentifier(identifier)
    }

    // MARK: - 附件

    private var attachmentStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(attachments) { item in
                    attachmentChip(item)
                }
                ForEach(remoteFiles) { item in
                    remoteFileChip(item)
                }
            }
        }
    }

    private func remoteFileChip(_ item: RemoteFileAttachment) -> some View {
        HStack(spacing: 6) {
            switch item.status {
            case .uploading:
                ProgressView()
                    .controlSize(.mini)
            case .failed:
                Image(systemName: "exclamationmark.circle.fill")
                    .foregroundStyle(.red)
            case .ready:
                Image(systemName: "doc.text")
                    .foregroundStyle(.secondary)
            }

            VStack(alignment: .leading, spacing: 1) {
                Text(item.name)
                    .font(.caption)
                    .lineLimit(1)
                if let progress = item.progress {
                    Text("\(Int(progress * 100))%")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                } else if case let .failed(message) = item.status {
                    Text(message)
                        .font(.caption2)
                        .foregroundStyle(.red)
                        .lineLimit(1)
                }
            }

            if case .failed = item.status {
                Button {
                    onRetryRemoteFile(item.id)
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.caption)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("重试上传 \(item.name)")
            }

            Button {
                onRemoveRemoteFile(item.id)
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 16))
                    .foregroundStyle(.white, .black.opacity(0.5))
            }
            .buttonStyle(.plain)
            .padding(3)
            .accessibilityLabel("移除 \(item.name)")
        }
        .padding(.leading, 10)
        .padding(.trailing, 6)
        .padding(.vertical, 6)
        .background(.secondary.opacity(0.1), in: .capsule)
    }

    @ViewBuilder
    private func attachmentChip(_ item: PendingAttachment) -> some View {
        if let image = item.image {
            ZStack(alignment: .topTrailing) {
                Button {
                    onEditAttachment(item.id)
                } label: {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                        .frame(width: 58, height: 58)
                        .clipShape(.rect(cornerRadius: 10))
                        .contentShape(.rect(cornerRadius: 10))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("编辑图片")
                .accessibilityHint("裁剪或旋转图片")
                .accessibilityIdentifier("composer.editImageAttachment")

                removeBadge(item.id)
            }
        } else {
            HStack(spacing: 6) {
                Image(systemName: "doc.text")
                    .foregroundStyle(.secondary)
                Text(item.fileName)
                    .font(.caption)
                    .lineLimit(1)
                removeBadge(item.id)
            }
            .padding(.leading, 10)
            .padding(.trailing, 6)
            .padding(.vertical, 7)
            .background(.secondary.opacity(0.1), in: .capsule)
        }
    }

    private func removeBadge(_ id: UUID) -> some View {
        Button {
            onRemoveAttachment(id)
        } label: {
            Image(systemName: "xmark.circle.fill")
                .font(.system(size: 16))
                .foregroundStyle(.white, .black.opacity(0.5))
        }
        .buttonStyle(.plain)
        .padding(3)
        .accessibilityLabel("移除附件")
    }

    private var canSend: Bool {
        guard !remoteFiles.contains(where: \.blocksSend) else { return false }
        return !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !attachments.isEmpty || !remoteFiles.isEmpty
    }

    private func send() {
        onSend()
        focused = true
    }
}

/// 输入框右侧该显示哪些控件。抽出来锁住「只有 working 才出现插话/排队」。
struct ComposerTrailingControls: Equatable {
    var showsStop = false
    var showsSend = false
    var showsDeliveryMenu = false

    static func resolve(
        isSending: Bool,
        isStopping: Bool = false,
        canSend: Bool,
        hasDeliveryChoice: Bool
    ) -> ComposerTrailingControls {
        var controls = ComposerTrailingControls()
        if isSending || isStopping { controls.showsStop = true }
        guard canSend else { return controls }
        if isSending {
            controls.showsDeliveryMenu = hasDeliveryChoice
        } else {
            controls.showsSend = true
        }
        return controls
    }
}
