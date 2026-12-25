import FeralSharedCore
import SwiftUI
import UIKit

/// 正文下方的复制按钮：把整段文本（Markdown 源码）放进剪贴板。
///
/// 聊天流和远程电脑流共用。只留图标、不带底色，含义交给无障碍标签；
/// 正文为空时保留但置灰，避免底部按钮行左右跳动。
struct MessageCopyButton: View {
    let text: String
    /// 无障碍标识；本地消息用 `message.copy.<id>`，远程用 `remote.copy.<id>`。
    let accessibilityID: String

    @State private var didCopy = false

    var body: some View {
        Button {
            UIPasteboard.general.string = text
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            didCopy = true
            _Concurrency.Task {
                try? await _Concurrency.Task.sleep(for: .seconds(1.2))
                didCopy = false
            }
        } label: {
            MessageActionIcon(systemName: didCopy ? "checkmark" : "doc.on.doc")
                .padding(8)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .disabled(!canCopy)
        .opacity(canCopy ? 1 : 0.4)
        .accessibilityIdentifier(accessibilityID)
        .accessibilityLabel(didCopy ? "已复制" : "复制内容")
    }

    private var canCopy: Bool {
        !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}
