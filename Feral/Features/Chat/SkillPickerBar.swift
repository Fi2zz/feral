import SwiftData
import SwiftUI

/// 输入框上方的紧凑技能胶囊条：横滑启用中的技能胶囊（高约 32pt），点一下选中、再点取消。
/// 选中技能后上方浮出一枚带提示和 × 的小 chip；右端「全部」按钮打开技能管理页。
struct SkillPickerBar: View {
    let store: ChatStore
    var maxCapsules: Int = 10
    let onOpenManagement: () -> Void

    @Environment(\.modelContext) private var modelContext
    @Query(sort: \ChatSkill.sortOrder, order: .forward) private var skills: [ChatSkill]

    private var visibleSkills: [ChatSkill] {
        Array(skills.filter { $0.enabled && !$0.title.isEmpty }.prefix(max(maxCapsules, 1)))
    }

    var body: some View {
        VStack(spacing: 4) {
            if let active = store.activeSkill {
                activeSkillChip(active)
            }
            capsuleRow
        }
        .task {
            try? BuiltInSkills.seedIfNeeded(in: modelContext)
        }
    }

    private func activeSkillChip(_ skill: ChatSkill) -> some View {
        HStack(spacing: 6) {
            Text(skill.emoji)
                .font(.caption)
            Text(skill.title.isEmpty ? skill.name : skill.title)
                .font(.caption.weight(.medium))
                .foregroundStyle(.primary)
            Text("· 输入要求或代码后发送")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Button {
                store.selectSkill(nil)
            } label: {
                Image(systemName: "xmark")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 22, height: 22)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("取消技能 \(skill.title)")
            .accessibilityIdentifier("skill.activeChip.clear")
        }
        .padding(.leading, 10)
        .padding(.trailing, 4)
        .padding(.vertical, 3)
        .background(Color.accentColor.opacity(0.12), in: .capsule)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityIdentifier("skill.activeChip")
    }

    private var capsuleRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(visibleSkills, id: \.id) { skill in
                    skillCapsule(skill)
                }
                Button(action: onOpenManagement) {
                    Label("全部", systemImage: "square.grid.2x2")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(.secondary.opacity(0.08), in: .capsule)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("全部技能与管理")
                .accessibilityIdentifier("skill.openManagement")
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 1)
        }
        .frame(height: 34)
        .accessibilityIdentifier("skill.pickerBar")
    }

    private func skillCapsule(_ skill: ChatSkill) -> some View {
        let isSelected = store.activeSkill?.id == skill.id
        return Button {
            store.selectSkill(isSelected ? nil : skill)
        } label: {
            Text("\(skill.emoji) \(skill.title)")
                .font(.caption)
                .fontWeight(isSelected ? .medium : .regular)
                .foregroundStyle(isSelected ? Color.accentColor : Color.primary)
                .lineLimit(1)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(
                    isSelected ? Color.accentColor.opacity(0.18) : Color.secondary.opacity(0.08),
                    in: .capsule
                )
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityHint(isSelected ? "再点一次取消技能" : "选中此技能，下一条消息按此技能处理")
        .accessibilityIdentifier("skill.capsule.\(skill.name)")
    }
}
