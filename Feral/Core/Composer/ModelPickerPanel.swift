import SwiftUI

/// 聊天页顶部的模型选择面板。点一个模型立即切换；
/// 思考等级只对认 `reasoning_effort` 的模型开放，下一条消息生效。
struct ModelPickerPanel: View {
    let provider: ChatProvider
    @Binding var agentEnabled: Bool
    let onSelect: (ChatModel) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var model: ChatModel
    @State private var effort: ReasoningEffort

    init(
        provider: ChatProvider,
        agentEnabled: Binding<Bool>,
        onSelect: @escaping (ChatModel) -> Void
    ) {
        self.provider = provider
        _agentEnabled = agentEnabled
        self.onSelect = onSelect
        _model = State(initialValue: ChatModelStore.selected(provider: provider))
        _effort = State(initialValue: ReasoningEffortStore.selected())
    }

    var body: some View {
        VStack(spacing: 0) {
            if ChatLlmConfig.isModelOverridden {
                overrideBanner
            }
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(Array(provider.models.enumerated()), id: \.element.id) { index, candidate in
                        modelRow(candidate)
                        if index < provider.models.count - 1 {
                            Divider()
                                .padding(.leading, 18)
                        }
                    }
                }
            }
            .frame(maxHeight: 360)
            Divider()
            effortRow
            Divider()
            agentRow
        }
        .frame(width: 340)
        .padding(.vertical, 10)
    }

    private func modelRow(_ candidate: ChatModel) -> some View {
        Button {
            guard !ChatLlmConfig.isModelOverridden else { return }
            model = candidate
            ChatModelStore.save(candidate, provider: provider)
            onSelect(candidate)
            dismiss()
        } label: {
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(candidate.title)
                        .font(.subheadline.weight(.semibold))
                    Text(candidate.note)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                if candidate == model {
                    Image(systemName: "checkmark")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.tint)
                }
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 14)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(candidate.title)
        .disabled(ChatLlmConfig.isModelOverridden)
    }

    private var effortRow: some View {
        HStack {
            Text("思考等级")
            Spacer()
            if model.acceptsReasoningEffort, !ChatLlmConfig.isEffortOverridden {
                Picker("思考等级", selection: effortBinding) {
                    ForEach(model.reasoningEfforts, id: \.self) { candidate in
                        Text(effortTitle(candidate)).tag(candidate)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .tint(.secondary)
            } else {
                Text(effortText)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 16)
    }

    private var agentRow: some View {
        VStack(alignment: .leading, spacing: 4) {
            Toggle("子代理（实验）", isOn: $agentEnabled)
                .font(.subheadline)
            Text("最多 3 个子代理，会更耗 token")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 14)
    }

    private var overrideBanner: some View {
        Label("模型被环境变量顶掉，点选不生效", systemImage: "wrench.and.screwdriver")
            .font(.caption)
            .foregroundStyle(.orange)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 18)
            .padding(.vertical, 10)
            .background(.orange.opacity(0.08))
    }

    private var effortText: String {
        guard model.acceptsReasoningEffort else { return "不适用" }
        return effortTitle(effectiveEffort)
    }

    /// 存下来的档位可能来自上一个模型；当前模型不认就显示它的默认档。
    private var effectiveEffort: ReasoningEffort {
        if ChatLlmConfig.isEffortOverridden {
            return ChatLlmConfig.reasoningEffort
        }
        if model.reasoningEfforts.contains(effort) {
            return effort
        }
        return model.defaultReasoningEffort
    }

    private var effortBinding: Binding<ReasoningEffort> {
        Binding(
            get: { effectiveEffort },
            set: { picked in
                effort = picked
                ReasoningEffortStore.save(picked)
            }
        )
    }

    private func effortTitle(_ effort: ReasoningEffort) -> String {
        switch effort {
        case .low: "快速"
        case .high: "标准"
        case .max: "深度"
        }
    }
}
