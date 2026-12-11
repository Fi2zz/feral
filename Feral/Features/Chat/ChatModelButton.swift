import SwiftUI

/// 模型药丸：显示当前模型，点开模型选择面板。列表根页和 Chat 详情共用。
struct ChatModelButton: View {
    let model: ChatModel
    let isEnabled: Bool
    let agentEnabled: Binding<Bool>
    @Binding var isPresented: Bool
    let onSelect: (ChatModel) -> Void

    var body: some View {
        ModelPillButton(
            title: model.title,
            isEnabled: isEnabled,
            isPresented: $isPresented
        ) {
            ModelPickerPanel(
                provider: ChatProvider.openCodeGo,
                agentEnabled: agentEnabled,
                onSelect: onSelect
            )
        }
    }
}

/// 顶栏模型药丸的通用外壳：外观、无障碍和 popover 行为由本地聊天与远程会话共用。
struct ModelPillButton<Panel: View>: View {
    let title: String
    var isEnabled = true
    @Binding var isPresented: Bool
    @ViewBuilder let panel: () -> Panel

    var body: some View {
        Button {
            isPresented = true
        } label: {
            Text(title)
                .font(.headline.weight(.medium))
                .lineLimit(1)
                .padding(.horizontal, 18)
                .frame(height: 44)
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .glassSurface(in: Capsule(), interactive: true)
        .disabled(!isEnabled)
        .accessibilityLabel("选择模型")
        .accessibilityValue(title)
        .popover(isPresented: $isPresented) {
            panel()
                .presentationCompactAdaptation(.popover)
        }
    }
}
