import FeralSharedCore
import SwiftUI

/// 模型药丸：显示当前模型，点开模型选择面板。列表根页和 Chat 详情共用。
struct ChatModelButton: View {
    let models: [ChatModel]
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
                models: options,
                selectedModelID: model.id,
                selectedEffortID: effectiveEffort.rawValue,
                notice: ChatLlmConfig.isModelOverridden
                    ? "模型被环境变量顶掉，点选不生效"
                    : nil,
                agentEnabled: agentEnabled,
                allowsModelChange: !ChatLlmConfig.isModelOverridden,
                allowsEffortChange: !ChatLlmConfig.isModelOverridden
                    && !ChatLlmConfig.isEffortOverridden,
                onSelectModel: { option in
                    guard let picked = models.first(where: { $0.id == option.id }) else { return }
                    onSelect(picked)
                },
                onSelectEffort: { id in
                    guard let id, let effort = ReasoningEffort(rawValue: id) else { return false }
                    ReasoningEffortStore.save(effort)
                    return true
                }
            )
        }
    }

    private var options: [ModelPickerOption] {
        models.map { model in
            ModelPickerOption(
                id: model.id,
                title: model.title,
                subtitle: model.note,
                efforts: model.reasoningEfforts.map {
                    ModelPickerEffort(
                        id: $0.rawValue,
                        title: ModelPickerEffort.label($0.rawValue)
                    )
                }
            )
        }
    }

    /// 存下来的档位可能来自上一个模型；当前模型不认就显示它的默认档。
    /// 环境变量改过模型或档位时，以实际请求会用的配置为准。
    private var effectiveEffort: ReasoningEffort {
        if ChatLlmConfig.isModelOverridden || ChatLlmConfig.isEffortOverridden {
            return ChatLlmConfig.reasoningEffort
        }
        let stored = ReasoningEffortStore.selected()
        if model.reasoningEfforts.contains(stored) { return stored }
        return model.defaultReasoningEffort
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
