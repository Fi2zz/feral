import FeralSharedCore
import KimiKit
import SwiftUI

/// Kimi 模型选择面板：模型列表 + 任意 `support_efforts` 思考档（不经固定枚举映射）。
struct KimiModelPickerPanel: View {
    let models: [RemoteModelInfo]
    let selectedModelID: String?
    let selectedThinking: String?
    let onSelectModel: (RemoteModelInfo) -> Void
    let onSelectThinking: (String) -> Void

    private var currentModel: RemoteModelInfo? {
        models.first { $0.id == selectedModelID } ?? models.first
    }

    var body: some View {
        VStack(spacing: 0) {
            if models.isEmpty {
                Text("没有读到可选模型。")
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
                .frame(maxHeight: 320)

                Divider()
                thinkingSection
            }
        }
        .frame(width: 340)
        .padding(.vertical, 10)
    }

    private func modelRow(_ model: RemoteModelInfo) -> some View {
        Button {
            onSelectModel(model)
        } label: {
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(model.name)
                        .font(.subheadline.weight(.semibold))
                    Text(model.id)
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
        .accessibilityLabel(model.name)
    }

    @ViewBuilder
    private var thinkingSection: some View {
        if let model = currentModel, !model.variants.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("思考程度")
                    Spacer(minLength: 8)
                    Text(KimiCommandRouter.thinkingTitle(selectedThinking ?? model.defaultEffort))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(model.variants, id: \.self) { option in
                            let active = option == (selectedThinking ?? model.defaultEffort)
                            Button {
                                onSelectThinking(option)
                            } label: {
                                Text(KimiCommandRouter.thinkingTitle(option))
                                    .font(.caption.weight(.medium))
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 6)
                                    .background(
                                        active
                                            ? Color.accentColor.opacity(0.18)
                                            : Color.secondary.opacity(0.1),
                                        in: Capsule()
                                    )
                                    .overlay {
                                        Capsule()
                                            .stroke(
                                                active ? Color.accentColor : Color.clear,
                                                lineWidth: 1
                                            )
                                    }
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(KimiCommandRouter.thinkingTitle(option))
                            .accessibilityAddTraits(active ? .isSelected : [])
                        }
                    }
                }
                Text(KimiCommandRouter.cacheInvalidationNotice)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 12)
        }
    }
}

/// 思考档选择 sheet（支持任意 support_efforts 字符串）。
struct KimiThinkingSheet: View {
    let options: [String]
    let selected: String?
    let onSelect: (String) -> Void

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                if options.isEmpty {
                    Text("当前模型不支持调节思考程度。")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                } else {
                    Section {
                        ForEach(options, id: \.self) { option in
                            Button {
                                onSelect(option)
                                dismiss()
                            } label: {
                                HStack {
                                    Text(KimiCommandRouter.thinkingTitle(option))
                                    Spacer(minLength: 8)
                                    if option == selected {
                                        Image(systemName: "checkmark")
                                            .foregroundStyle(.tint)
                                    }
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    } footer: {
                        Text(KimiCommandRouter.cacheInvalidationNotice)
                    }
                }
            }
            .navigationTitle("思考程度")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    CloseButton { dismiss() }
                }
            }
        }
        .presentationDetents([.medium])
        .presentationDragIndicator(.visible)
    }
}

/// 权限模式三档选择（auto 的强确认由外层 `confirmationDialog` 处理）。
struct KimiPermissionSheet: View {
    let current: String?
    let onSelect: (String) -> Void

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(KimiPermissionModeOption.all) { option in
                        Button {
                            onSelect(option.id)
                        } label: {
                            HStack(alignment: .top, spacing: 10) {
                                VStack(alignment: .leading, spacing: 4) {
                                    HStack(spacing: 6) {
                                        Text(option.title)
                                            .font(.body.weight(.medium))
                                        if option.requiresStrongConfirmation {
                                            Text("需强确认")
                                                .font(.caption2.weight(.semibold))
                                                .foregroundStyle(.red)
                                                .padding(.horizontal, 6)
                                                .padding(.vertical, 2)
                                                .background(.red.opacity(0.12), in: Capsule())
                                        }
                                    }
                                    Text(option.subtitle)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                                Spacer(minLength: 8)
                                if (current ?? "manual") == option.id {
                                    Image(systemName: "checkmark")
                                        .foregroundStyle(.tint)
                                }
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("remote.permission.\(option.id)")
                    }
                } footer: {
                    Text("切换后以电脑端实际生效为准；受管策略可能限制或回落权限模式。")
                }
            }
            .navigationTitle("权限模式")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    CloseButton { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }
}

/// 「命令与技能」列表：内置命令 + 技能两组。
struct KimiCommandsSheet: View {
    let sections: [KimiCommandMenuSection]
    let onSelectBuiltin: (KimiCommandMenuItem) -> Void
    let onSelectSkill: (KimiSkill) -> Void

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                ForEach(sections, id: \.title) { section in
                    Section(section.title) {
                        if section.items.isEmpty {
                            Text(section.title == "技能" ? "暂无可用技能" : "暂无命令")
                                .font(.callout)
                                .foregroundStyle(.secondary)
                        } else {
                            ForEach(section.items) { item in
                                Button {
                                    switch item.category {
                                    case .builtin:
                                        onSelectBuiltin(item)
                                    case .skill:
                                        if let skill = item.skill { onSelectSkill(skill) }
                                    }
                                } label: {
                                    HStack(alignment: .top, spacing: 10) {
                                        VStack(alignment: .leading, spacing: 3) {
                                            Text(item.title)
                                                .font(.subheadline.weight(.semibold))
                                            Text(item.subtitle)
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                                .lineLimit(2)
                                        }
                                        Spacer(minLength: 8)
                                        if let source = item.sourceLabel {
                                            Text(source)
                                                .font(.caption2)
                                                .foregroundStyle(.secondary)
                                                .padding(.horizontal, 6)
                                                .padding(.vertical, 2)
                                                .background(.secondary.opacity(0.12), in: Capsule())
                                        }
                                    }
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
            }
            .navigationTitle("命令与技能")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    CloseButton { dismiss() }
                }
            }
        }
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
    }
}

/// 手动压缩上下文 sheet：可选「保留重点说明」。
struct KimiCompactSheet: View {
    @Binding var instruction: String
    let onConfirm: () -> Void

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("保留重点说明（可选）", text: $instruction, axis: .vertical)
                        .lineLimit(3...8)
                } footer: {
                    Text("留空即普通压缩；压缩完成后会用摘要替换较早的对话上下文。")
                }
            }
            .navigationTitle("压缩上下文")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    CloseButton { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("立即压缩") {
                        onConfirm()
                        dismiss()
                    }
                    .fontWeight(.semibold)
                    .accessibilityIdentifier("remote.compact.confirm")
                }
            }
        }
        .presentationDetents([.medium])
        .presentationDragIndicator(.visible)
    }
}
