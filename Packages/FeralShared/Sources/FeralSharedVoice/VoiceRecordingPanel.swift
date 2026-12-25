import SwiftUI

/// 按住说话时的整块面板：白底、点状指示、取消 / 编辑 / 松开发送。
public struct VoiceRecordingPanel: View {
    let phase: VoiceInputController.Phase
    let elapsed: TimeInterval
    let cancelArmed: Bool
    let autoStopped: Bool
    var editArmed: Bool = false
    var onCancel: () -> Void = {}
    var onEdit: () -> Void = {}
    var onSend: () -> Void = {}

    private let blue = Color(red: 0.16, green: 0.42, blue: 0.98)

    public init(phase: VoiceInputController.Phase, elapsed: TimeInterval, cancelArmed: Bool, autoStopped: Bool, editArmed: Bool = false, onCancel: @escaping () -> Void = {}, onEdit: @escaping () -> Void = {}, onSend: @escaping () -> Void = {}) {
        self.phase = phase
        self.elapsed = elapsed
        self.cancelArmed = cancelArmed
        self.autoStopped = autoStopped
        self.editArmed = editArmed
        self.onCancel = onCancel
        self.onEdit = onEdit
        self.onSend = onSend
    }

    public var body: some View {
        VStack(spacing: 26) {
            Spacer(minLength: 40)

            HStack(spacing: 7) {
                ForEach(0..<14, id: \.self) { _ in
                    Circle().fill(blue).frame(width: 5, height: 5)
                }
            }

            Text(caption)
                .font(.title3)
                .foregroundStyle(.secondary)

            Spacer(minLength: 20)

            HStack {
                Button(action: onCancel) {
                    Image(systemName: "xmark")
                        .font(.system(size: 30, weight: .regular))
                        .foregroundStyle(cancelArmed ? .red : .secondary)
                        .frame(width: 64, height: 64)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("取消录音")

                Spacer()

                Button(action: onEdit) {
                    Image(systemName: "pencil")
                        .font(.system(size: 30, weight: .regular))
                        .foregroundStyle(editArmed ? blue : .secondary)
                        .frame(width: 64, height: 64)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("转写后编辑")
            }
            .padding(.horizontal, 48)

            Spacer(minLength: 20)

            Button(action: onSend) {
                Text(phase == .transcribing ? "正在识别…" : "松开发送")
                    .font(.title3)
                    .foregroundStyle(blue)
                    .frame(maxWidth: .infinity)
                    .frame(height: 58)
                    .background(.ultraThinMaterial, in: .capsule)
                    .overlay(Capsule().stroke(.secondary.opacity(0.25), lineWidth: 0.5))
            }
            .buttonStyle(.plain)
            .disabled(phase != .recording)

            Text("内容由 AI 生成")
                .font(.caption2)
                .foregroundStyle(.tertiary)
                .padding(.bottom, 8)
        }
        .padding(22)
        .frame(maxWidth: .infinity)
        .background(Color(uiColor: .systemBackground), in: .rect(cornerRadius: 32))
        .padding(.horizontal, 8)
        .padding(.bottom, 8)
        .shadow(color: .black.opacity(0.12), radius: 30, y: 8)
    }

    private var caption: String {
        if phase == .transcribing {
            return autoStopped ? "已达 2 分钟，正在识别…" : "正在识别…"
        }
        if cancelArmed { return "松开取消" }
        if editArmed { return "松开编辑" }
        return "松开发送"
    }
}

// MARK: - 语音悬浮层

/// 全屏语音状态覆盖层：本地聊天和远程会话挂同一份。
extension View {
    public func voiceModeOverlay(_ voice: VoiceInputController, title: String) -> some View {
        overlay(alignment: .bottom) {
            if voice.phase != .idle {
                VoiceModeOverlay(
                    title: title,
                    phase: voice.phase,
                    elapsed: voice.elapsed,
                    cancelArmed: voice.cancelArmed,
                    autoStopped: voice.autoStopped,
                    editArmed: voice.editArmed,
                    onCancel: { voice.cancel() },
                    onEdit: { voice.finishForEditing() },
                    onSend: { voice.release() }
                )
                .ignoresSafeArea(edges: .bottom)
                .transition(.opacity)
                .zIndex(2)
            }
        }
    }
}

/// 按住说话时的浮层：只保留底部录音面板，不显示模型胶囊或 orb。
public struct VoiceModeOverlay: View {
    let title: String
    let phase: VoiceInputController.Phase
    let elapsed: TimeInterval
    let cancelArmed: Bool
    let autoStopped: Bool
    var editArmed: Bool = false
    var onCancel: () -> Void = {}
    var onEdit: () -> Void = {}
    var onSend: () -> Void = {}

    public init(title: String, phase: VoiceInputController.Phase, elapsed: TimeInterval, cancelArmed: Bool, autoStopped: Bool, editArmed: Bool = false, onCancel: @escaping () -> Void = {}, onEdit: @escaping () -> Void = {}, onSend: @escaping () -> Void = {}) {
        self.title = title
        self.phase = phase
        self.elapsed = elapsed
        self.cancelArmed = cancelArmed
        self.autoStopped = autoStopped
        self.editArmed = editArmed
        self.onCancel = onCancel
        self.onEdit = onEdit
        self.onSend = onSend
    }

    public var body: some View {
        VStack {
            Spacer(minLength: 0)
            VoiceRecordingPanel(
                phase: phase,
                elapsed: elapsed,
                cancelArmed: cancelArmed,
                autoStopped: autoStopped,
                editArmed: editArmed,
                onCancel: onCancel,
                onEdit: onEdit,
                onSend: onSend
            )
        }
        .background(Color.clear)
    }
}

