import SwiftData
import SwiftUI

/// 技能管理页：查看内置与自建技能、启停、新建/编辑模板，内置可恢复默认，自建可左滑删除。
/// 内置技能不提供删除，只提供停用 `enabled = false`，防误删。
struct SkillManagementView: View {
    /// 传入 ChatStore 时，删除/停用当前选中的技能会顺手清掉 `activeSkill`；预览或独立打开可传 nil。
    let store: ChatStore?

    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss
    @Query(sort: \ChatSkill.sortOrder, order: .forward) private var skills: [ChatSkill]

    @State private var editingTarget: SkillEditorTarget?

    private struct SkillEditorTarget: Identifiable {
        let id = UUID()
        let skill: ChatSkill?
    }

    private var sortedSkills: [ChatSkill] {
        skills.sorted { lhs, rhs in
            if lhs.sortOrder != rhs.sortOrder { return lhs.sortOrder < rhs.sortOrder }
            return lhs.title.localizedStandardCompare(rhs.title) == .orderedAscending
        }
    }

    init(store: ChatStore? = nil) {
        self.store = store
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(sortedSkills, id: \.id) { skill in
                        skillRow(skill)
                    }
                } header: {
                    Text("技能胶囊")
                } footer: {
                    Text("选中技能后，在输入框正常打字并发送，输入内容会作为参数展开进技能模板；单次使用一次即清。模板占位符：$ARGUMENTS（完整输入）、$0/$1（引号分词位置参数）、$参数名（命名参数）。")
                }
            }
            .navigationTitle("技能")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        editingTarget = SkillEditorTarget(skill: nil)
                    } label: {
                        Label("新建技能", systemImage: "plus")
                    }
                    .accessibilityIdentifier("skill.create")
                }
            }
            .sheet(item: $editingTarget) { target in
                SkillEditorSheet(skill: target.skill, existingSkills: sortedSkills)
            }
            .task {
                try? BuiltInSkills.seedIfNeeded(in: modelContext)
            }
        }
    }

    private func skillRow(_ skill: ChatSkill) -> some View {
        HStack(spacing: 10) {
            Button {
                editingTarget = SkillEditorTarget(skill: skill)
            } label: {
                HStack(alignment: .top, spacing: 10) {
                    Text(skill.emoji)
                        .font(.title3)
                        .frame(width: 28, height: 28)
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            Text(skill.title.isEmpty ? skill.name : skill.title)
                                .font(.body.weight(.medium))
                                .foregroundStyle(.primary)
                            if skill.isBuiltIn {
                                Text("内置")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(.secondary.opacity(0.12), in: .capsule)
                            }
                        }
                        if !skill.summary.isEmpty {
                            Text(skill.summary)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("skill.row.\(skill.name)")

            Toggle("启用 \(skill.title)", isOn: enabledBinding(for: skill))
                .labelsHidden()
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: !skill.isBuiltIn) {
            if !skill.isBuiltIn {
                Button(role: .destructive) {
                    deleteCustom(skill)
                } label: {
                    Label("删除", systemImage: "trash")
                }
                .accessibilityIdentifier("skill.delete.\(skill.name)")
            } else {
                Button {
                    setEnabled(!skill.enabled, for: skill)
                } label: {
                    Label(skill.enabled ? "停用" : "启用", systemImage: skill.enabled ? "pause.circle" : "play.circle")
                }
            }
        }
    }

    private func enabledBinding(for skill: ChatSkill) -> Binding<Bool> {
        Binding(
            get: { skill.enabled },
            set: { newValue in setEnabled(newValue, for: skill) }
        )
    }

    private func setEnabled(_ enabled: Bool, for skill: ChatSkill) {
        skill.enabled = enabled
        if !enabled, let store, store.activeSkill?.id == skill.id {
            store.activeSkill = nil
        }
        try? modelContext.save()
    }

    private func deleteCustom(_ skill: ChatSkill) {
        guard !skill.isBuiltIn else { return }
        if let store, store.activeSkill?.id == skill.id {
            store.activeSkill = nil
        }
        modelContext.delete(skill)
        try? modelContext.save()
    }
}

/// 新建 / 编辑技能表单。
private struct SkillEditorSheet: View {
    let skill: ChatSkill?
    let existingSkills: [ChatSkill]

    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss

    @State private var nameText: String
    @State private var emojiText: String
    @State private var titleText: String
    @State private var summaryText: String
    @State private var bodyText: String
    @State private var argumentNamesText: String

    private var isNew: Bool { skill == nil }
    private var isBuiltIn: Bool { skill?.isBuiltIn ?? false }

    private var defaultSeed: BuiltInSkills.Seed? {
        guard let skill else { return nil }
        return BuiltInSkills.seed(named: skill.name)
    }

    private var canSave: Bool {
        !titleText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !bodyText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    init(skill: ChatSkill?, existingSkills: [ChatSkill]) {
        self.skill = skill
        self.existingSkills = existingSkills
        _nameText = State(initialValue: skill?.name ?? "")
        _emojiText = State(initialValue: skill?.emoji ?? "✨")
        _titleText = State(initialValue: skill?.title ?? "")
        _summaryText = State(initialValue: skill?.summary ?? "")
        _bodyText = State(initialValue: skill?.bodyTemplate ?? "")
        _argumentNamesText = State(initialValue: (skill?.argumentNames ?? []).joined(separator: ", "))
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("基本信息") {
                    HStack {
                        Text("图标 Emoji")
                        Spacer()
                        TextField("✨", text: $emojiText)
                            .multilineTextAlignment(.trailing)
                            .frame(maxWidth: 80)
                    }
                    HStack {
                        Text("胶囊标题")
                        TextField("如：文案润色", text: $titleText)
                            .multilineTextAlignment(.trailing)
                    }
                    HStack {
                        Text("英文标识 name")
                        TextField("如 my-summary", text: $nameText)
                            .multilineTextAlignment(.trailing)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .disabled(isBuiltIn)
                            .foregroundStyle(isBuiltIn ? .secondary : .primary)
                    }
                    TextField("一句话简介", text: $summaryText)
                }

                Section {
                    TextEditor(text: $bodyText)
                        .font(.system(.body, design: .monospaced))
                        .frame(minHeight: 240)
                } header: {
                    Text("模板正文")
                } footer: {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("可用占位符：")
                        Text("• $ARGUMENTS：用户本轮输入的完整原文")
                        Text("• $0、$1… 或 $ARGUMENTS[0]：按空白分词的位置参数（支持单双引号包裹多词），越界为空串")
                        Text("• $参数名：下方填写的命名参数，同样按分词下标取值")
                        Text("• 参数值会自动做 XML 转义；若模板没有任何占位符，用户输入会自动以「\\n\\nARGUMENTS: …」追加到末尾。")
                    }
                }

                Section("命名参数") {
                    TextField("逗号分隔，如 lang, style（可留空）", text: $argumentNamesText)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                }

                if let defaultSeed, isBuiltIn {
                    Section {
                        Button("恢复内置默认模板与标题") {
                            restoreDefault(defaultSeed)
                        }
                    } footer: {
                        Text("会把标题、图标、简介、模板和参数名恢复为官方改编默认版本（不影响启停开关）。")
                    }
                }
            }
            .navigationTitle(isNew ? "新建技能" : (isBuiltIn ? "编辑内置技能" : "编辑技能"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存", action: save)
                        .disabled(!canSave)
                }
            }
        }
    }

    private func parsedArgumentNames() -> [String] {
        argumentNamesText
            .replacingOccurrences(of: "，", with: ",")
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    private func uniqueSkillName(preferred raw: String, excludingID: UUID? = nil) -> String {
        var base = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if base.isEmpty {
            base = "custom-" + UUID().uuidString.prefix(8).lowercased()
        }
        let taken = Set(existingSkills.filter { $0.id != excludingID }.map(\.name))
        if !taken.contains(base) { return base }
        var suffix = 2
        while taken.contains("\(base)-\(suffix)") { suffix += 1 }
        return "\(base)-\(suffix)"
    }

    private func restoreDefault(_ seed: BuiltInSkills.Seed) {
        guard let skill else { return }
        skill.emoji = seed.emoji
        skill.title = seed.title
        skill.summary = seed.summary
        skill.bodyTemplate = seed.bodyTemplate
        skill.argumentNames = seed.argumentNames
        skill.sortOrder = seed.sortOrder
        try? modelContext.save()

        emojiText = seed.emoji
        titleText = seed.title
        summaryText = seed.summary
        bodyText = seed.bodyTemplate
        argumentNamesText = seed.argumentNames.joined(separator: ", ")
    }

    private func save() {
        let cleanTitle = titleText.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanBody = bodyText
        let cleanEmoji = emojiText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? "✨"
            : emojiText.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanSummary = summaryText.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanName = uniqueSkillName(preferred: nameText, excludingID: skill?.id)
        let argNames = parsedArgumentNames()

        if let skill {
            if !skill.isBuiltIn { skill.name = cleanName }
            skill.emoji = cleanEmoji
            skill.title = cleanTitle
            skill.summary = cleanSummary
            skill.bodyTemplate = cleanBody
            skill.argumentNames = argNames
        } else {
            let nextSortOrder = (existingSkills.map(\.sortOrder).max() ?? 0) + 1
            let created = ChatSkill(
                name: cleanName,
                emoji: cleanEmoji,
                title: cleanTitle,
                summary: cleanSummary,
                bodyTemplate: cleanBody,
                argumentNames: argNames,
                isBuiltIn: false,
                enabled: true,
                sortOrder: nextSortOrder
            )
            modelContext.insert(created)
        }
        try? modelContext.save()
        dismiss()
    }
}
