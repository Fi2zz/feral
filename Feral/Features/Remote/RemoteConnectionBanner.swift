import SwiftUI

/// 远程界面的连接状态横幅。
struct RemoteConnectionBanner: View {
    let phase: RemoteMonitorStore.Phase
    var provider: RemoteProvider = .opencode
    let onRetry: () -> Void
    var onRepair: (() -> Void)? = nil

    var body: some View {
        switch phase {
        case .connecting:
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("正在连接电脑…")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
        case .disconnected(let message):
            HStack(spacing: 10) {
                Image(systemName: "wifi.exclamationmark")
                    .foregroundStyle(.orange)
                Text(message)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                Spacer(minLength: 8)
                Button("重试", action: onRetry)
                    .font(.caption.weight(.semibold))
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .background(.orange.opacity(0.1))
        case .unauthorized:
            HStack(spacing: 10) {
                Image(systemName: "key.slash")
                    .foregroundStyle(.red)
                Text(provider == .kimiCode
                     ? "Kimi 登录已失效，请重新登录。"
                     : "这台电脑不再接受当前登录，请重新配对。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer(minLength: 8)
                if let onRepair {
                    Button(provider == .kimiCode ? "重新登录" : "重新配对", action: onRepair)
                        .font(.caption.weight(.semibold))
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .background(.red.opacity(0.08))
        case .idle, .connected:
            EmptyView()
        }
    }
}
