import FeralSharedCore
import KimiKit
import SwiftUI
import UIKit

/// 助手轮底部「本轮改动 N 个文件 +a −d」卡片：前 3 文件预览、展开全部、工具兜底注明。
struct RemoteTurnFilesSummaryView: View {
    let state: RemoteTurnFilesViewState
    let onLoad: () -> Void
    let onSelect: (KimiTurnFileChange) -> Void

    @State private var isCollapsed = false
    @State private var showAll = false

    var body: some View {
        switch state {
        case .hidden, .empty:
            EmptyView()
        case .needsLoad:
            needsLoadCard
        case .loading:
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("正在加载本轮改动…")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(.secondary.opacity(0.06), in: .rect(cornerRadius: 12))
            .accessibilityIdentifier("remote.turnFiles.loading")
        case let .failed(message):
            failedCard(message)
        case let .summary(summary):
            summaryCard(summary)
        }
    }

    private var needsLoadCard: some View {
        Button(action: onLoad) {
            HStack(spacing: 8) {
                Image(systemName: "doc.on.doc")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text("本轮改动")
                    .font(.caption.weight(.medium))
                Spacer(minLength: 8)
                Text("查看文件改动")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Image(systemName: "chevron.right")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.secondary.opacity(0.06), in: .rect(cornerRadius: 12))
            .overlay {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(.secondary.opacity(0.12), lineWidth: 0.5)
            }
            .contentShape(.rect(cornerRadius: 12))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("查看本轮文件改动")
        .accessibilityIdentifier("remote.turnFiles.load")
    }

    private func failedCard(_ message: String) -> some View {
        HStack(alignment: .center, spacing: 8) {
            Image(systemName: "exclamationmark.triangle")
                .font(.caption)
                .foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 2) {
                Text("本轮文件改动加载失败")
                    .font(.caption.weight(.medium))
                Text(message)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            Spacer(minLength: 8)
            Button("重试", action: onLoad)
                .font(.caption2.weight(.semibold))
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(.secondary.opacity(0.06), in: .rect(cornerRadius: 12))
        .accessibilityIdentifier("remote.turnFiles.failed")
    }

    private func summaryCard(_ summary: KimiTurnDiffSummary) -> some View {
        let changes = summary.changes
        let visible = showAll ? changes : Array(changes.prefix(3))
        return VStack(alignment: .leading, spacing: 0) {
            Button {
                withAnimation(.snappy(duration: 0.18)) {
                    isCollapsed.toggle()
                }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "doc.on.doc")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text("本轮改动 \(changes.count) 个文件")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.primary)
                    Spacer(minLength: 8)
                    Text("+\(summary.totalAdditions)")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.green)
                        .monospacedDigit()
                    Text("−\(summary.totalDeletions)")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.red)
                        .monospacedDigit()
                    Image(systemName: "chevron.down")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.tertiary)
                        .rotationEffect(.degrees(isCollapsed ? -90 : 0))
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(
                "本轮改动 \(changes.count) 个文件 +\(summary.totalAdditions) −\(summary.totalDeletions)"
            )
            .accessibilityIdentifier("remote.turnFiles.header")

            if !isCollapsed {
                Divider().opacity(0.5)
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(visible) { change in
                        Button {
                            onSelect(change)
                        } label: {
                            fileRow(change)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(
                            "查看 \(fileDisplayName(change.path)) 的差异"
                        )
                    }
                    if changes.count > 3 {
                        Button {
                            withAnimation(.snappy(duration: 0.18)) {
                                showAll.toggle()
                            }
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: showAll ? "chevron.up" : "chevron.down")
                                    .font(.caption2.weight(.semibold))
                                Text(showAll ? "收起" : "查看全部 \(changes.count) 个")
                                    .font(.caption2.weight(.semibold))
                                Spacer(minLength: 0)
                            }
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("remote.turnFiles.showAll")
                    }
                    if summary.usedToolFallback {
                        Text("基于编辑工具记录（不含 Shell 修改）")
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                            .padding(.horizontal, 12)
                            .padding(.top, 2)
                            .padding(.bottom, 8)
                            .accessibilityIdentifier("remote.turnFiles.fallbackNote")
                    } else {
                        Color.clear.frame(height: 4)
                    }
                }
            }
        }
        .background(.secondary.opacity(0.06), in: .rect(cornerRadius: 12))
        .overlay {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(.secondary.opacity(0.12), lineWidth: 0.5)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func fileRow(_ change: KimiTurnFileChange) -> some View {
        HStack(spacing: 8) {
            Text(statusLetter(change.status))
                .font(.caption2.weight(.bold))
                .foregroundStyle(statusColor(change.status))
                .frame(width: 14)
            VStack(alignment: .leading, spacing: 1) {
                Text(fileDisplayName(change.path))
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Text(change.path)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 8)
            if change.isBinary {
                Text("二进制")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            } else {
                HStack(spacing: 4) {
                    if change.additions > 0 {
                        Text("+\(change.additions)")
                            .foregroundStyle(.green)
                    }
                    if change.deletions > 0 {
                        Text("−\(change.deletions)")
                            .foregroundStyle(.red)
                    }
                }
                .font(.caption2.weight(.medium))
                .monospacedDigit()
            }
            Image(systemName: "chevron.right")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.tertiary)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .contentShape(Rectangle())
    }

    private func fileDisplayName(_ path: String) -> String {
        let name = (path as NSString).lastPathComponent
        return name.isEmpty ? path : name
    }

    private func statusLetter(_ status: String) -> String {
        switch status.lowercased() {
        case "added", "add", "created": return "A"
        case "deleted", "delete", "removed": return "D"
        default: return "M"
        }
    }

    private func statusColor(_ status: String) -> Color {
        switch status.lowercased() {
        case "added", "add", "created": return .green
        case "deleted", "delete", "removed": return .red
        default: return .orange
        }
    }
}

/// 单文件轮次改动全屏 diff：复用 `RemoteDiffView`，支持复制 Patch 与分享 `.patch`。
struct TurnFileDiffSheet: View {
    let change: KimiTurnFileChange
    let load: () async throws -> (lines: [KimiDiffLine], patch: String)

    @Environment(\.dismiss) private var dismiss
    @State private var lines: [KimiDiffLine] = []
    @State private var patch = ""
    @State private var isLoading = true
    @State private var errorMessage: String?
    @State private var sharePayload: RemoteSharePayload?

    private var isUnsupportedInline: Bool {
        change.isBinary || change.isOversize
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    header
                    actionRow
                    if change.isBinary {
                        unavailableNotice("二进制文件已修改，无法显示文本差异")
                    } else if change.isOversize {
                        unavailableNotice("文件过大（超过 4 MB），无法内联显示差异")
                    } else if isLoading {
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.small)
                            Text("正在生成差异…")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 36)
                        .accessibilityIdentifier("remote.turnFileDiff.loading")
                    } else if let errorMessage {
                        VStack(spacing: 10) {
                            Text(errorMessage)
                                .font(.callout)
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.center)
                            Button("重试") {
                                _Concurrency.Task { await loadDiff() }
                            }
                            .buttonStyle(.bordered)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 36)
                        .accessibilityIdentifier("remote.turnFileDiff.error")
                    } else if lines.isEmpty {
                        Text("没有可显示的文本差异。")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 36)
                    } else {
                        RemoteDiffView(lines: lines)
                            .accessibilityIdentifier("remote.turnFileDiff.diff")
                    }
                }
                .padding(16)
            }
            .background(FeralTheme.chatBackground)
            .navigationTitle("文件改动")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    CloseButton { dismiss() }
                }
            }
        }
        .task(id: change.path) {
            await loadDiff()
        }
        .sheet(item: $sharePayload) { payload in
            RemoteShareSheet(items: payload.fileURL.map { [$0] } ?? [])
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Text(displayName)
                    .font(.headline)
                    .lineLimit(1)
                Text(statusLabel)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(statusColor)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(statusColor.opacity(0.12), in: Capsule())
            }
            Text(change.path)
                .font(.caption)
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
            if !isUnsupportedInline {
                HStack(spacing: 8) {
                    Text("+\(change.additions)")
                        .foregroundStyle(.green)
                    Text("−\(change.deletions)")
                        .foregroundStyle(.red)
                }
                .font(.caption.weight(.semibold))
                .monospacedDigit()
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var actionRow: some View {
        HStack(spacing: 12) {
            Button {
                copyPatch()
            } label: {
                Label("复制 Patch", systemImage: "doc.on.doc")
            }
            .disabled(isUnsupportedInline || isLoading || errorMessage != nil || lines.isEmpty)

            Spacer(minLength: 8)

            Button {
                sharePatch()
            } label: {
                Label("分享 .patch", systemImage: "square.and.arrow.up")
            }
            .disabled(isUnsupportedInline || isLoading || errorMessage != nil || lines.isEmpty)
        }
        .font(.caption.weight(.semibold))
        .buttonStyle(.bordered)
        .controlSize(.small)
        .accessibilityIdentifier("remote.turnFileDiff.actions")
    }

    private func unavailableNotice(_ text: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
            Text(text)
                .font(.callout)
                .foregroundStyle(.secondary)
            Spacer(minLength: 0)
        }
        .padding(12)
        .background(.secondary.opacity(0.08), in: .rect(cornerRadius: 10))
        .accessibilityIdentifier("remote.turnFileDiff.unavailable")
    }

    private var displayName: String {
        let name = (change.path as NSString).lastPathComponent
        return name.isEmpty ? change.path : name
    }

    private var statusLabel: String {
        switch change.status.lowercased() {
        case "added", "add", "created": return "新增"
        case "deleted", "delete", "removed": return "删除"
        default: return "修改"
        }
    }

    private var statusColor: Color {
        switch change.status.lowercased() {
        case "added", "add", "created": return .green
        case "deleted", "delete", "removed": return .red
        default: return .orange
        }
    }

    private func loadDiff() async {
        guard !isUnsupportedInline else {
            isLoading = false
            return
        }
        isLoading = true
        errorMessage = nil
        do {
            let result = try await load()
            lines = result.lines
            patch = result.patch.isEmpty
                ? Self.buildPatch(path: change.path, lines: result.lines)
                : result.patch
        } catch is CancellationError {
            return
        } catch {
            if let kimi = error as? KimiError {
                errorMessage = kimi.message
            } else if let remote = error as? RemoteError {
                errorMessage = remote.message
            } else {
                errorMessage = error.localizedDescription
            }
        }
        isLoading = false
    }

    private var effectivePatch: String {
        patch.isEmpty ? Self.buildPatch(path: change.path, lines: lines) : patch
    }

    private func copyPatch() {
        let text = effectivePatch
        guard !text.isEmpty else { return }
        UIPasteboard.general.string = text
        UINotificationFeedbackGenerator().notificationOccurred(.success)
    }

    private func sharePatch() {
        let text = effectivePatch
        guard !text.isEmpty else { return }
        let rawName = (change.path as NSString).lastPathComponent
        let safe = (rawName.isEmpty ? "changes" : rawName)
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: ":", with: "_")
        let base = (safe as NSString).deletingPathExtension
        let file = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(base.isEmpty ? "changes" : base).patch")
        do {
            try Data(text.utf8).write(to: file, options: .atomic)
            sharePayload = RemoteSharePayload(fileURL: file)
        } catch {
            errorMessage = "无法生成 Patch 文件：\(error.localizedDescription)"
        }
    }

    private static func buildPatch(path: String, lines: [KimiDiffLine]) -> String {
        let header = "--- a/\(path)\n+++ b/\(path)"
        guard !lines.isEmpty else { return header + "\n" }
        return header + "\n" + lines.map(\.displayText).joined(separator: "\n") + "\n"
    }
}
