import SwiftUI

/// 对话页工具栏：历史会话 / 新会话 / API Key 设置。Swift 的 private 只到文件边界，
/// 移到扩展文件后被访问的成员（store、isShowingHistory、isShowingSettings、startNewConversation）降为 internal。
extension ChatView {
    /// 左侧圆形菜单按钮，样式对齐参考图。
    var historyButton: some View {
        Button {
            isShowingHistory = true
        } label: {
            Image(systemName: "line.3.horizontal")
                .font(.system(size: 17, weight: .medium))
                .foregroundStyle(.primary)
                .frame(width: 40, height: 40)
                .overlay {
                    Circle().strokeBorder(Color.secondary.opacity(0.25), lineWidth: 1)
                }
                .contentShape(.circle)
        }
        .buttonStyle(.plain)
        .disabled(store == nil)
        .accessibilityLabel("历史会话")
    }

    /// 开新会话：干净的一屏，旧的进历史列表。
    var newConversationButton: some View {
        Button {
            startNewConversation()
        } label: {
            Image(systemName: "square.and.pencil")
                .font(.system(size: 16, weight: .medium))
                .frame(width: 44, height: 40)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .disabled(store == nil)
        .accessibilityLabel("新会话")
    }

    var keyButton: some View {
        Button {
            isShowingSettings = true
        } label: {
            Image(systemName: "key")
                .font(.system(size: 16, weight: .medium))
                .frame(width: 44, height: 40)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("设置")
    }

    /// 右侧胶囊：新会话 + 设置，一起包在一个描边胶囊里。
    var trailingActions: some View {
        HStack(spacing: 0) {
            newConversationButton
            Divider().frame(height: 18)
            keyButton
        }
        .overlay {
            Capsule().strokeBorder(Color.secondary.opacity(0.25), lineWidth: 1)
        }
    }
}
