import SwiftUI

/// 会话页顶部的「…」：置顶、重命名、删除当前会话，以及语音播报开关。
extension ChatView {
    var conversationMenuButton: some View {
        ConversationActionMenu(
            isPinned: store.isPinned(store.conversationID),
            speechEnabled: speechEnabled,
            canDelete: !store.conversationIsEmpty,
            onTogglePin: {
                store.togglePinned(store.conversationID)
            },
            onRename: onRenameCurrent,
            onDelete: onDeleteCurrent,
            onToggleSpeech: {
                if !speechEnabled, !DeepSeekKeyStore.isSaved() {
                    speaker.presentMissingKey()
                } else {
                    speechEnabled.toggle()
                }
            }
        ) {
            Image(systemName: "ellipsis")
                .font(.system(size: 18, weight: .medium))
                .frame(width: 44, height: 44)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .glassSurface(in: Circle(), interactive: true)
        .accessibilityLabel("会话操作")
    }
}
