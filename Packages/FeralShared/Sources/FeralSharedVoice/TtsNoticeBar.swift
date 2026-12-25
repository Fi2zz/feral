import SwiftUI

/// 语音播报的非模态提示：缺 Key 时给一个「去设置」入口，播报失败时只说明原因。
/// 贴在输入条上方，不进模态层，不打断聊天。
public struct TtsNoticeBar: View {
    public let notice: TtsNotice
    /// 没有设置入口的页面（远程电脑）传 nil，只保留关闭。
    public var onOpenSettings: (() -> Void)? = nil
    public let onDismiss: () -> Void

    public init(notice: TtsNotice, onOpenSettings: (() -> Void)? = nil, onDismiss: @escaping () -> Void) {
        self.notice = notice
        self.onOpenSettings = onOpenSettings
        self.onDismiss = onDismiss
    }

    public var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: systemImage)
                .font(.caption2)
                .foregroundStyle(.secondary)

            Text(message)
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)

            if case .missingKey = notice, let onOpenSettings {
                Button("去设置", action: onOpenSettings)
                    .font(.caption.weight(.semibold))
                    .buttonStyle(.plain)
                    .foregroundStyle(.tint)
            }

            Button(action: onDismiss) {
                Image(systemName: "xmark")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .frame(width: 22, height: 22)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("关闭提示")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.regularMaterial, in: .rect(cornerRadius: 12))
        .padding(.horizontal, 16)
    }

    private var message: String {
        switch notice {
        case .missingKey:
            "还没有 DeepSeek 语音 Key"
        case .failed(let reason):
            "语音播报失败：\(reason)"
        }
    }

    private var systemImage: String {
        switch notice {
        case .missingKey:
            "key.slash"
        case .failed:
            "exclamationmark.triangle.fill"
        }
    }
}
