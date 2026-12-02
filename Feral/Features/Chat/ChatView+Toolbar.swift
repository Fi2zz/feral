import SwiftUI

/// 对话页工具栏：历史会话 / 新会话 / API Key 设置。Swift 的 private 只到文件边界，
/// 移到扩展文件后被访问的成员（store、isShowingHistory、isShowingSettings、startNewConversation）降为 internal。
extension ChatView {
    /// 左侧菜单按钮。外框交给系统工具栏，自己不再描边，避免叠成双框。
    var historyButton: some View {
        Button {
            isShowingHistory = true
        } label: {
            Image(systemName: "line.3.horizontal")
                .font(.system(size: 17, weight: .medium))
        }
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
        }
        .disabled(store == nil)
        .accessibilityLabel("新会话")
    }

    var keyButton: some View {
        Button {
            isShowingSettings = true
        } label: {
            Image(systemName: "key")
                .font(.system(size: 16, weight: .medium))
        }
        .accessibilityLabel("设置")
    }

    /// 右侧两个动作放在同一个 ToolbarItem 里，由系统工具栏合并成一个胶囊。
    var trailingActions: some View {
        HStack(spacing: 0) {
            newConversationButton
            Divider().frame(height: 18)
            keyButton
        }
    }
}
