import SwiftUI

/// 会话操作菜单：置顶 / 重命名 / 整理上下文 / 语义标题与导出 / 删除 / 语音播报。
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
    /// 整理上下文入口；为 nil 时不显示该项（默认 nil 保证未传该闭包的旧调用点完全不受影响）。
    let onCompactContext: ((String?) -> Void)?
    /// 重新生成标题；为 nil 时不显示该项。
    let onRegenerateTitle: (() -> Void)?
    /// 导出 Markdown 文件；为 nil 时不显示该项。
    let onExportMarkdown: (() -> Void)?
    /// 复制为 Markdown 到剪贴板；为 nil 时不显示该项。
    let onCopyMarkdown: (() -> Void)?
    @ViewBuilder let label: () -> MenuLabel

    @State private var isShowingCompactAlert = false
    @State private var compactInstruction = ""

    init(
        isPinned: Bool,
        speechEnabled: Bool,
        canDelete: Bool = true,
        onTogglePin: @escaping () -> Void,
        onRename: @escaping () -> Void,
        onDelete: @escaping () -> Void,
        onToggleSpeech: @escaping () -> Void,
        onCompactContext: ((String?) -> Void)? = nil,
        onRegenerateTitle: (() -> Void)? = nil,
        onExportMarkdown: (() -> Void)? = nil,
        onCopyMarkdown: (() -> Void)? = nil,
        @ViewBuilder label: @escaping () -> MenuLabel
    ) {
        self.isPinned = isPinned
        self.speechEnabled = speechEnabled
        self.canDelete = canDelete
        self.onTogglePin = onTogglePin
        self.onRename = onRename
        self.onDelete = onDelete
        self.onToggleSpeech = onToggleSpeech
        self.onCompactContext = onCompactContext
        self.onRegenerateTitle = onRegenerateTitle
        self.onExportMarkdown = onExportMarkdown
        self.onCopyMarkdown = onCopyMarkdown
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
            if onCompactContext != nil {
                Button {
                    compactInstruction = ""
                    isShowingCompactAlert = true
                } label: {
                    Label("整理上下文…", systemImage: "arrow.down.right.and.arrow.up.left")
                }
            }
            if onRegenerateTitle != nil {
                Button(action: { onRegenerateTitle?() }) {
                    Label("重新生成标题", systemImage: "arrow.triangle.2.circlepath")
                }
            }
            if onExportMarkdown != nil {
                Button(action: { onExportMarkdown?() }) {
                    Label("导出 Markdown", systemImage: "square.and.arrow.up")
                }
            }
            if onCopyMarkdown != nil {
                Button(action: { onCopyMarkdown?() }) {
                    Label("复制为 Markdown", systemImage: "doc.on.doc")
                }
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
        .alert("整理上下文", isPresented: $isShowingCompactAlert) {
            TextField("侧重（可选，如：重点保留结论与数字）", text: $compactInstruction)
            Button("取消", role: .cancel) {}
            Button("整理") {
                let trimmed = compactInstruction.trimmingCharacters(in: .whitespacesAndNewlines)
                onCompactContext?(trimmed.isEmpty ? nil : trimmed)
            }
        } message: {
            Text("可填写希望摘要侧重的内容，留空则按默认重点整理。早期原文仍保留在本机，不会删除。")
        }
    }
}
