import SwiftUI

/// 会话操作菜单：置顶 / 重命名 / 删除 / 语音播报。
///
/// 做成一个带 label 的组件，工具栏和侧边历史列表都能直接用；
/// 菜单内容交给系统 `Menu` 渲染，样式（Liquid Glass、红色删除）跟系统保持一致。
struct ConversationActionMenu<MenuLabel: View>: View {
    let isPinned: Bool
    let speechEnabled: Bool
    let canDelete: Bool
    let onTogglePin: () -> Void
    let onRename: () -> Void
    let onDelete: () -> Void
    let onToggleSpeech: () -> Void
    @ViewBuilder let label: () -> MenuLabel

    init(
        isPinned: Bool,
        speechEnabled: Bool,
        canDelete: Bool = true,
        onTogglePin: @escaping () -> Void,
        onRename: @escaping () -> Void,
        onDelete: @escaping () -> Void,
        onToggleSpeech: @escaping () -> Void,
        @ViewBuilder label: @escaping () -> MenuLabel
    ) {
        self.isPinned = isPinned
        self.speechEnabled = speechEnabled
        self.canDelete = canDelete
        self.onTogglePin = onTogglePin
        self.onRename = onRename
        self.onDelete = onDelete
        self.onToggleSpeech = onToggleSpeech
        self.label = label
    }

    var body: some View {
        Menu {
            Button(action: onTogglePin) {
                Label(
                    isPinned ? "取消置顶" : "置顶",
                    systemImage: isPinned ? "pin.slash" : "pin"
                )
            }
            Button(action: onRename) {
                Label("重命名", systemImage: "pencil")
            }
            Button(role: .destructive, action: onDelete) {
                Label("删除", systemImage: "trash")
            }
            .disabled(!canDelete)

            Divider()

            Button(action: onToggleSpeech) {
                Label(
                    "语音播报 · \(speechEnabled ? "开" : "关")",
                    systemImage: speechEnabled ? "speaker.wave.2" : "speaker.slash"
                )
            }
        } label: {
            label()
        }
    }
}
