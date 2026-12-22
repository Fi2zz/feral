import SwiftUI

/// 模型选择面板的展示条目。宿主把各自的模型类型映射成它，面板不直接读模型目录。
struct ModelPickerOption: Identifiable, Hashable {
    let id: String
    let title: String
    let subtitle: String
    let efforts: [ModelPickerEffort]
}

/// 一个思考强度档位；`id == nil` 表示模型默认。
struct ModelPickerEffort: Hashable {
    let id: String?
    let title: String
}

extension ModelPickerEffort {
    private static let order = [
        "none", "minimal", "low", "medium", "high", "xhigh", "max", "ultra",
    ]

    /// 服务器只给 id，顺序在这里统一；未知档位按原顺序排在已知档位之后。
    static func sorted(_ ids: [String]) -> [String] {
        ids.enumerated().sorted { lhs, rhs in
            let left = order.firstIndex(of: lhs.element) ?? order.count + lhs.offset
            let right = order.firstIndex(of: rhs.element) ?? order.count + rhs.offset
            return left < right
        }.map(\.element)
    }

    static func label(_ id: String) -> String {
        switch id {
        case "none": "关闭"
        case "minimal": "最低"
        case "low": "低"
        case "medium": "中"
        case "high": "高"
        case "xhigh": "极高"
        case "max": "最高"
        case "ultra": "极限"
        default: id
        }
    }

    /// 存下来的档位不被当前模型支持时，优先退回「默认」，再退回第一项。
    static func resolvedID(_ id: String?, in efforts: [ModelPickerEffort]) -> String? {
        if let id, efforts.contains(where: { $0.id == id }) { return id }
        if efforts.contains(where: { $0.id == nil }) { return nil }
        return efforts.first?.id
    }
}

/// 本地聊天与远程会话共用的模型选择面板。
/// 模型列表、选中项和切换动作都由调用方传入，面板只负责展示和收起。
struct ModelPickerPanel: View {
    let models: [ModelPickerOption]
    let selectedModelID: String?
    let selectedEffortID: String?
    let emptyMessage: String
    let notice: String?
    let agentEnabled: Binding<Bool>?
    let swarmEnabled: Binding<Bool>?
    let allowsModelChange: Bool
    let allowsEffortChange: Bool
    let onSelectModel: (ModelPickerOption) -> Void
    /// 返回 false 表示调用方拒绝了这次切换（例如会话正在运行），面板会收起。
    let onSelectEffort: (String?) -> Bool

    @Environment(\.dismiss) private var dismiss
    @State private var effortID: String?

    init(
        models: [ModelPickerOption],
        selectedModelID: String?,
        selectedEffortID: String?,
        emptyMessage: String = "没有可选模型。",
        notice: String? = nil,
        agentEnabled: Binding<Bool>? = nil,
        swarmEnabled: Binding<Bool>? = nil,
        allowsModelChange: Bool = true,
        allowsEffortChange: Bool = true,
        onSelectModel: @escaping (ModelPickerOption) -> Void,
        onSelectEffort: @escaping (String?) -> Bool
    ) {
        self.models = models
        self.selectedModelID = selectedModelID
        self.selectedEffortID = selectedEffortID
        self.emptyMessage = emptyMessage
        self.notice = notice
        self.agentEnabled = agentEnabled
        self.swarmEnabled = swarmEnabled
        self.allowsModelChange = allowsModelChange
        self.allowsEffortChange = allowsEffortChange
        self.onSelectModel = onSelectModel
        self.onSelectEffort = onSelectEffort
        _effortID = State(initialValue: selectedEffortID)
    }

    var body: some View {
        VStack(spacing: 0) {
            if let notice {
                Label(notice, systemImage: "wrench.and.screwdriver")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 18)
                    .padding(.vertical, 10)
                    .background(.orange.opacity(0.08))
            }
            if models.isEmpty {
                Text(emptyMessage)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 24)
                    .padding(.vertical, 20)
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(Array(models.enumerated()), id: \.element.id) { index, model in
                            modelRow(model)
                            if index < models.count - 1 {
                                Divider()
                                    .padding(.leading, 18)
                            }
                        }
                    }
                }
                .frame(maxHeight: 360)
                Divider()
                effortRow
                if let agentEnabled {
                    Divider()
                    agentRow(agentEnabled)
                }
                if let swarmEnabled {
                    Divider()
                    swarmRow(swarmEnabled)
                }
            }
        }
        .frame(width: 340)
        .padding(.vertical, 10)
        .onAppear { effortID = selectedEffortID }
    }

    private var currentModel: ModelPickerOption? {
        models.first { $0.id == selectedModelID }
    }

    private var efforts: [ModelPickerEffort] {
        currentModel?.efforts ?? []
    }

    private var displayedEffortID: String? {
        ModelPickerEffort.resolvedID(effortID, in: efforts)
    }

    private var effortTitle: String {
        guard !efforts.isEmpty else { return "不适用" }
        if !allowsEffortChange, let effortID {
            return ModelPickerEffort.label(effortID)
        }
        return efforts.first { $0.id == displayedEffortID }?.title ?? "不适用"
    }

    private var effortBinding: Binding<String?> {
        Binding(
            get: { displayedEffortID },
            set: { picked in
                guard onSelectEffort(picked) else {
                    dismiss()
                    return
                }
                effortID = picked
            }
        )
    }

    private func modelRow(_ model: ModelPickerOption) -> some View {
        Button {
            guard allowsModelChange else { return }
            onSelectModel(model)
            dismiss()
        } label: {
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(model.title)
                        .font(.subheadline.weight(.semibold))
                    Text(model.subtitle)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer(minLength: 8)
                if model.id == selectedModelID {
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
        .accessibilityLabel(model.title)
        .disabled(!allowsModelChange)
    }

    private var effortRow: some View {
        HStack {
            Text("思考强度")
            Spacer(minLength: 8)
            if allowsEffortChange && !efforts.isEmpty {
                Picker("思考强度", selection: effortBinding) {
                    ForEach(efforts, id: \.self) { effort in
                        Text(effort.title).tag(effort.id)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .tint(.secondary)
            } else {
                Text(effortTitle)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 14)
    }

    private func swarmRow(_ enabled: Binding<Bool>) -> some View {
        Toggle("Swarm 模式", isOn: enabled)
            .font(.subheadline)
            .padding(.horizontal, 18)
            .padding(.vertical, 14)
            .accessibilityIdentifier("remote.swarmToggle")
    }

    private func agentRow(_ enabled: Binding<Bool>) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Toggle("子代理（实验）", isOn: enabled)
                .font(.subheadline)
            Text("最多 3 个子代理，会更耗 token")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 14)
    }
}
