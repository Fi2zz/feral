import FeralSharedUI
import FeralSharedCore
import MarkdownUI
import SwiftUI
import UIKit

/// 小胶囊徽标：用户消息 badges / 通知 / 定时任务共用。
struct MessageBadgeChip: View {
    let text: String
    var tint: Color = .secondary

    var body: some View {
        Text(text)
            .font(.caption2.weight(.medium))
            .lineLimit(1)
            .foregroundStyle(tint)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(tint.opacity(0.12), in: Capsule())
    }
}

/// `kindHint == "fork_boundary"`：居中细分隔线 + 小灰字。
struct ForkBoundaryRow: View {
    let text: String

    var body: some View {
        HStack(spacing: 8) {
            Rectangle()
                .fill(Color.secondary.opacity(0.22))
                .frame(height: 1)
            Text(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? "旁路对话起点" : text)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .fixedSize()
            Rectangle()
                .fill(Color.secondary.opacity(0.22))
                .frame(height: 1)
        }
        .accessibilityElement(children: .combine)
    }
}

/// `kindHint == "goal_continuation"`：不画空气泡，只显示小灰胶囊「目标自动续跑」。
struct GoalContinuationChip: View {
    var body: some View {
        HStack {
            Spacer(minLength: 0)
            Label("目标自动续跑", systemImage: "arrow.clockwise.circle")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .background(.secondary.opacity(0.1), in: Capsule())
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("目标自动续跑")
    }
}

/// `kindHint == "compaction"`：成功/失败卡片 + 可展开压缩摘要。
struct CompactionCardView: View {
    let message: RemoteMessage
    @State private var showSummary = false

    private var isFailed: Bool {
        if message.severity?.lowercased() == "error" { return true }
        if message.badges.contains("压缩失败") { return true }
        if case .failed = message.status { return true }
        return false
    }

    private var summary: String? {
        guard let raw = message.summaryMarkdown else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : raw
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: isFailed
                    ? "exclamationmark.triangle.fill" : "arrow.triangle.2.circlepath")
                    .font(.caption)
                    .foregroundStyle(isFailed ? Color.red : Color.secondary)
                Text(message.text)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(isFailed ? Color.red : Color.primary)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                Spacer(minLength: 0)
            }
            if summary != nil {
                Button("查看压缩摘要") {
                    showSummary = true
                }
                .font(.caption.weight(.semibold))
                .accessibilityIdentifier("remote.compaction.summary")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(
            isFailed ? Color.red.opacity(0.08) : Color.secondary.opacity(0.08),
            in: RoundedRectangle(cornerRadius: 12)
        )
        .overlay {
            RoundedRectangle(cornerRadius: 12)
                .strokeBorder(
                    isFailed ? Color.red.opacity(0.25) : Color.secondary.opacity(0.12),
                    lineWidth: 0.5
                )
        }
        .sheet(isPresented: $showSummary) {
            CompactionSummarySheet(markdown: summary ?? "")
        }
    }
}

/// 压缩摘要全文 + 复制。
struct CompactionSummarySheet: View {
    let markdown: String
    @Environment(\.dismiss) private var dismiss

    init(markdown: String) {
        self.markdown = markdown
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                Markdown(MarkdownContent(MarkdownImagePreprocessor.process(markdown)))
                    .markdownTheme(FeralMarkdownTheme.theme)
                    .markdownImageProvider(TapToLoadImageProvider())
                    .markdownInlineImageProvider(PlaceholderInlineImageProvider())
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(16)
            }
            .background(FeralTheme.chatBackground)
            .navigationTitle("压缩摘要")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    MessageCopyButton(
                        text: markdown, accessibilityID: "remote.compaction.copy"
                    )
                }
                ToolbarItem(placement: .topBarTrailing) {
                    CloseButton { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }
}

/// `kindHint == "notification"`：按 severity 配色、标题正文、输出预览与可展开更多信息。
struct NotificationCardView: View {
    let message: RemoteMessage
    @State private var expanded = false

    private var severityColor: Color {
        switch message.severity?.lowercased() {
        case "error": return .red
        case "warning": return .orange
        case "info": return .blue
        default: return .secondary
        }
    }

    private var iconName: String {
        switch message.severity?.lowercased() {
        case "error": return "exclamationmark.octagon.fill"
        case "warning": return "exclamationmark.triangle.fill"
        default: return "bell.fill"
        }
    }

    private var title: String {
        let explicit = message.progressTitle?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !explicit.isEmpty { return explicit }
        let firstLine = message.text
            .components(separatedBy: "\n")
            .first?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return firstLine.isEmpty ? "通知" : firstLine
    }

    private var bodyText: String {
        let trimmed = message.text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let explicit = message.progressTitle?.trimmingCharacters(in: .whitespacesAndNewlines),
           !explicit.isEmpty {
            return trimmed == explicit ? "" : message.text
        }
        let lines = message.text.components(separatedBy: "\n")
        if lines.count > 1,
           lines.first?.trimmingCharacters(in: .whitespacesAndNewlines) == title {
            return lines.dropFirst().joined(separator: "\n")
        }
        return message.text
    }

    private var preview: String? {
        guard let raw = message.previewText?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty
        else { return nil }
        return message.previewText
    }

    private var summaryMarkdown: String? {
        guard let raw = message.summaryMarkdown?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty
        else { return nil }
        return message.summaryMarkdown
    }

    private var canExpand: Bool {
        summaryMarkdown != nil
            || message.text.count > 300
            || message.text.components(separatedBy: "\n").count > 8
    }

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            RoundedRectangle(cornerRadius: 2)
                .fill(severityColor)
                .frame(width: 4)
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: iconName)
                        .font(.caption)
                        .foregroundStyle(severityColor)
                    Text(title)
                        .font(.subheadline.weight(.semibold))
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                }
                if !bodyText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Text(bodyText)
                        .font(.callout)
                        .lineLimit(expanded ? nil : 8)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                }
                if !message.badges.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(message.badges, id: \.self) { badge in
                                MessageBadgeChip(text: badge, tint: severityColor)
                            }
                        }
                    }
                }
                if let preview {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("输出预览")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        ScrollView(.vertical) {
                            Text(preview)
                                .font(.system(.caption, design: .monospaced))
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .frame(maxHeight: 100)
                        .padding(8)
                        .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
                    }
                }
                if expanded, let summaryMarkdown {
                    Text(summaryMarkdown)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                }
                if canExpand {
                    Button(expanded ? "收起" : "展开更多") {
                        withAnimation(.snappy(duration: 0.18)) { expanded.toggle() }
                    }
                    .font(.caption.weight(.semibold))
                    .accessibilityIdentifier("remote.notification.expand")
                }
            }
            .padding(12)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(severityColor.opacity(0.06), in: RoundedRectangle(cornerRadius: 12))
        .overlay {
            RoundedRectangle(cornerRadius: 12)
                .strokeBorder(severityColor.opacity(0.18), lineWidth: 0.5)
        }
        .clipShape(RoundedRectangle(cornerRadius: 12))
    }
}

/// `kindHint == "cron"`：定时任务触发卡（不冒充用户发言）。
struct CronTriggerCardView: View {
    let message: RemoteMessage

    private var extraBadges: [String] {
        message.badges.filter { $0 != "定时任务" }
    }

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "clock")
                .font(.callout)
                .foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Text("定时任务")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.orange)
                    ForEach(extraBadges, id: \.self) { badge in
                        MessageBadgeChip(text: badge, tint: .orange)
                    }
                }
                if !message.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Text(message.text)
                        .font(.callout)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.orange.opacity(0.06), in: RoundedRectangle(cornerRadius: 12))
        .overlay {
            RoundedRectangle(cornerRadius: 12)
                .strokeBorder(Color.orange.opacity(0.18), lineWidth: 0.5)
        }
    }
}

/// `kindHint == "error"` 或失败 system 行：红色错误横幅卡，可选中复制。
struct ErrorBannerCard: View {
    let message: RemoteMessage

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.circle.fill")
                .font(.callout)
                .foregroundStyle(.red)
            VStack(alignment: .leading, spacing: 6) {
                Text(message.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    ? "本轮执行失败" : message.text)
                    .font(.callout.weight(.medium))
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                if !message.badges.isEmpty {
                    HStack(spacing: 6) {
                        ForEach(message.badges, id: \.self) { badge in
                            MessageBadgeChip(text: badge, tint: .red)
                        }
                    }
                }
            }
            Spacer(minLength: 0)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.red.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
        .overlay {
            RoundedRectangle(cornerRadius: 12)
                .strokeBorder(Color.red.opacity(0.2), lineWidth: 0.5)
        }
    }
}

/// `kindHint == "notify_user"`：进展汇报卡（喇叭 + 标题 + Markdown 正文 + 复制）。
struct NotifyUserCard: View {
    let message: RemoteMessage

    private var title: String? {
        let trimmed = message.progressTitle?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? nil : trimmed
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "megaphone.fill")
                    .font(.callout)
                    .foregroundStyle(Color.accentColor)
                if let title {
                    Text(title)
                        .font(.subheadline.weight(.semibold))
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                MessageCopyButton(
                    text: message.text,
                    accessibilityID: "remote.notify.copy.\(message.id)"
                )
            }
            if !message.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Markdown(MarkdownContent(MarkdownImagePreprocessor.process(message.text)))
                    .markdownTheme(FeralMarkdownTheme.theme)
                    .textSelection(.enabled)
            }
            if !message.badges.isEmpty {
                HStack(spacing: 6) {
                    ForEach(message.badges, id: \.self) { badge in
                        MessageBadgeChip(text: badge, tint: Color.accentColor)
                    }
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.accentColor.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
        .overlay {
            RoundedRectangle(cornerRadius: 12)
                .strokeBorder(Color.accentColor.opacity(0.18), lineWidth: 0.5)
        }
        .accessibilityElement(children: .contain)
    }
}
