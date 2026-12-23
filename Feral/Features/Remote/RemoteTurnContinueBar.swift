import SwiftUI

/// 会话中断/失败后底部的轻量「继续」入口。
struct TurnContinueBar: View {
    let hint: String
    var isLoading = false
    let onContinue: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !hint.isEmpty {
                Text(hint)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Button(action: onContinue) {
                HStack(spacing: 8) {
                    if isLoading {
                        ProgressView()
                            .controlSize(.small)
                    } else {
                        Image(systemName: "arrow.forward.circle.fill")
                    }
                    Text("继续")
                        .font(.subheadline.weight(.semibold))
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 11)
                .frame(maxWidth: .infinity)
                .contentShape(.rect(cornerRadius: 14))
            }
            .buttonStyle(.plain)
            .background(.orange.opacity(0.12), in: .rect(cornerRadius: 14))
            .disabled(isLoading)
            .accessibilityLabel("继续")
            .accessibilityIdentifier("remote.continue")
        }
        .padding(.horizontal, 4)
        .padding(.vertical, 8)
    }
}
