import SwiftUI
import UIKit

/// 输入条：圆角矩形，底部一行放「深度思考 / 智能搜索」与「＋ / 发送」。
/// 输入为空时，占位区本身支持按住说话。
struct ChatComposer: View {
    @Binding var text: String
    let isSending: Bool
    let isSearching: Bool
    let conversationEmpty: Bool
    let attachments: [PendingAttachment]
    let imagesAllowed: Bool
    @Binding var deepThinking: Bool
    let deepThinkingAvailable: Bool
    @Binding var smartSearch: Bool
    let voice: VoiceInputController
    let onRemoveAttachment: (UUID) -> Void
    let onPickPhotos: () -> Void
    let onPickFiles: () -> Void
    let onSend: () -> Void
    let onStop: () -> Void

    private static let controlSize: CGFloat = 34
    private static let cornerRadius: CGFloat = 30

    @FocusState private var focused: Bool

    /// 没在打字时用可按住说话的占位区，轻点才切换成真正的 TextField。
    @State private var isEditingText = false

    var body: some View {
        VStack(spacing: 0) {
            composerCard
                .padding(.horizontal, 16)

            if disclaimerVisible {
                disclaimerBar
            }
        }
        .ignoresSafeArea(.container, edges: disclaimerVisible ? .bottom : [])
        .animation(.snappy(duration: 0.18), value: canSend)
        .animation(.snappy(duration: 0.18), value: attachments.count)
    }

    private var disclaimerVisible: Bool {
        !conversationEmpty && !focused
    }

    /// 底部免责声明条：白底、顶部用渐变软化边缘，铺到屏幕最底。
    private var disclaimerBar: some View {
        let background = Color(uiColor: .systemBackground)

        return Text("回答由 AI 生成，仅供参考")
            .font(.caption2)
            .foregroundStyle(.tertiary)
            .frame(maxWidth: .infinity)
            .padding(.top, 6)
            .padding(.bottom, 18)
            .background {
                Rectangle()
                    .fill(.regularMaterial)
                    .overlay { background.opacity(0.55) }
            }
            .overlay(alignment: .top) {
                LinearGradient(
                    stops: [
                        .init(color: background.opacity(0), location: 0),
                        .init(color: background, location: 0.35),
                        .init(color: background, location: 1)
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .frame(height: 14)
                .offset(y: -14)
            }
    }

    private var composerCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            if !attachments.isEmpty {
                attachmentStrip
            }
            textField
            bottomRow
        }
        .padding(16)
        .modifier(ComposerGlass(cornerRadius: Self.cornerRadius))
        .shadow(color: .black.opacity(0.07), radius: 18, y: 6)
        .zIndex(1)
    }

    // MARK: - 文本

    private var textField: some View {
        Group {
            if isVoiceFieldEmpty && !isEditingText {
                voicePlaceholder
                    .padding(.bottom, 18)
                    .contentShape(Rectangle())
                    .modifier(
                        HoldToTalkModifier(
                            delay: .milliseconds(100),
                            onPress: {
                                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                                voice.press()
                            },
                            onDrag: voice.dragChanged,
                            onRelease: voice.release,
                            onTap: { isEditingText = true },
                            onCancel: { voice.cancel() }
                        )
                    )
            } else {
                editingField
                    .padding(.bottom, 18)
                    .onAppear {
                        if isVoiceFieldEmpty { focused = true }
                    }
                    .onChange(of: focused) { _, isFocused in
                        if !isFocused && isVoiceFieldEmpty {
                            isEditingText = false
                        }
                    }
            }
        }
    }

    /// 空输入时的占位区：看起来和输入框的 placeholder 一样，但它是普通 Text，
    /// 按住手势不会被 TextField 吞掉；轻点再聚焦真正的输入框。
    private var voicePlaceholder: some View {
        Text("发消息或按住说话")
            .font(.body)
            .foregroundStyle(Color(uiColor: .placeholderText))
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 4)
            .accessibilityLabel("按住说话")
            .accessibilityHint("轻点两下开始打字；在操作菜单里可以开始或结束语音输入。")
            .accessibilityAddTraits(.isButton)
            .accessibilityAction(.default) { isEditingText = true }
            .accessibilityAction(named: "开始语音输入") { voice.press() }
            .accessibilityAction(named: "结束语音输入") { voice.release() }
    }

    private var editingField: some View {
        TextField("发消息", text: $text, axis: .vertical)
            .font(.body)
            .lineLimit(1...6)
            .textFieldStyle(.plain)
            .focused($focused)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 4)
            .submitLabel(.send)
            .onSubmit { send() }
            // 多行输入框的 return 默认插换行；这里只拦「刚敲下的这一个换行」，改成立即发送。
            .onChange(of: text) { oldValue, newValue in
                guard newValue.count == oldValue.count + 1, newValue.hasSuffix("\n") else { return }
                text = String(newValue.dropLast())
                send()
            }
            .background(EmptyReturnKeyDisabler().frame(width: 0, height: 0))
    }

    private var isVoiceFieldEmpty: Bool {
        text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && attachments.isEmpty
    }

    // MARK: - 底部一行

    private var bottomRow: some View {
        HStack(spacing: 8) {
            chip(
                title: "深度思考",
                icon: "brain.head.profile",
                active: deepThinking,
                enabled: deepThinkingAvailable,
                action: { deepThinking.toggle() }
            )
            chip(
                title: "智能搜索",
                icon: "globe",
                active: smartSearch,
                enabled: true,
                action: { smartSearch.toggle() }
            )
            Spacer(minLength: 4)
            plusButton
            trailingControl
        }
    }

    private func chip(
        title: String,
        icon: String,
        active: Bool,
        enabled: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Label(title, systemImage: icon)
                .font(.subheadline)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .foregroundStyle(active ? Color.accentColor : Color.accentColor.opacity(0.6))
                .background(
                    active ? Color.accentColor.opacity(0.14) : Color.accentColor.opacity(0.07),
                    in: .capsule
                )
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.4)
    }

    // MARK: - ＋

    private var plusButton: some View {
        Menu {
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
        } label: {
            Image(systemName: "plus")
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(Color.primary)
                .frame(width: Self.controlSize, height: Self.controlSize)
                .overlay {
                    Circle().strokeBorder(Color.primary.opacity(0.75), lineWidth: 1.5)
                }
        }
        .accessibilityLabel("添加附件")
    }

    // MARK: - 发送 / 停止 / 语音

    @ViewBuilder
    private var trailingControl: some View {
        if isSearching {
            ProgressView()
                .controlSize(.small)
                .frame(width: Self.controlSize, height: Self.controlSize)
                .accessibilityLabel("正在联网搜索")
        } else if isSending {
            circle(fill: .secondary.opacity(0.16), icon: "stop.fill", iconColor: .secondary, action: onStop)
        } else if canSend {
            circle(fill: .accentColor, icon: "arrow.up", iconColor: .white, action: send)
                .transition(.scale.combined(with: .opacity))
        } else {
            EmptyView()
        }
    }

    private func circle(
        fill: Color,
        icon: String,
        iconColor: Color,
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
    }

    // MARK: - 附件

    private var attachmentStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(attachments) { item in
                    attachmentChip(item)
                }
            }
        }
    }

    @ViewBuilder
    private func attachmentChip(_ item: PendingAttachment) -> some View {
        if let image = item.image {
            Image(uiImage: image)
                .resizable()
                .scaledToFill()
                .frame(width: 58, height: 58)
                .clipShape(.rect(cornerRadius: 10))
                .overlay(alignment: .topTrailing) { removeBadge(item.id) }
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
        !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !attachments.isEmpty
    }

    private func send() {
        onSend()
        focused = true
    }
}

/// 毛玻璃加系统底色覆盖层，让后方正文只能透出模糊色块。
private struct ComposerGlass: ViewModifier {
    let cornerRadius: CGFloat

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius)

        content
            .background {
                shape.fill(.regularMaterial)
                    .overlay {
                        shape.fill(Color(uiColor: .systemBackground).opacity(0.55))
                    }
            }
            .overlay {
                shape.strokeBorder(.separator.opacity(0.35), lineWidth: 0.5)
            }
    }
}
