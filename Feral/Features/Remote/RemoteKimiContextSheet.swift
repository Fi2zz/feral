import FeralSharedCore
import KimiKit
import SwiftUI
import UIKit

private struct ContextItemSelection: Identifiable {
    let id: String
    let item: KimiContextItemSummary
}

/// 上下文构成透视（Spec §9.9）：summary groups 堆叠条 + 中文角色图例 + 去重明细块 + 详情可复制。
struct ContextBreakdownSheet: View {
    let store: RemoteMonitorStore
    let sessionID: String

    @Environment(\.dismiss) private var dismiss
    @State private var summary: KimiContextSummary?
    @State private var items: [KimiContextItemSummary] = []
    @State private var totalItems = 0
    @State private var isLoading = true
    @State private var errorMessage: String?
    @State private var selection: ContextItemSelection?

    private static let palette: [Color] = [
        .blue, .purple, .teal, .green, .orange, .indigo, .pink, .gray, .red, .yellow,
    ]

    init(store: RemoteMonitorStore, sessionID: String) {
        self.store = store
        self.sessionID = sessionID
    }

    private func color(at index: Int) -> Color {
        Self.palette[index % Self.palette.count]
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if isLoading {
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.small)
                            Text("正在读取上下文构成…")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity, alignment: .center)
                        .padding(.vertical, 30)
                    } else if let errorMessage {
                        VStack(spacing: 10) {
                            Text(errorMessage)
                                .font(.callout)
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.center)
                            Button("重试") {
                                _Concurrency.Task { await load() }
                            }
                            .buttonStyle(.bordered)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 30)
                    } else if let summary {
                        summaryHeader(summary)
                        if !summary.groups.isEmpty {
                            stackedBar(summary.groups)
                            legend(summary.groups)
                        }
                        itemsSection
                    }
                }
                .padding(16)
            }
            .background(FeralTheme.chatBackground)
            .navigationTitle("上下文构成")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    CloseButton { dismiss() }
                }
            }
        }
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        .task {
            await load()
        }
        .sheet(item: $selection) { target in
            ContextItemDetailSheet(
                store: store, sessionID: sessionID, item: target.item
            )
        }
    }

    private func summaryHeader(_ summary: KimiContextSummary) -> some View {
        let used = summary.tokensUsed
        let maxTokens = summary.tokensMax ?? store.contextLimit
        return VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("已用 \(RemoteContextFormatting.compactTokens(used)) tokens")
                    .font(.headline)
                if let percent = RemoteContextFormatting.percent(used: used, limit: maxTokens) {
                    Text("\(percent)%")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(percent >= 95 ? Color.red : (percent >= 80 ? Color.orange : Color.secondary))
                }
                Spacer(minLength: 0)
                if let maxTokens {
                    Text("上限 \(RemoteContextFormatting.compactTokens(maxTokens))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            if let model = summary.model, !model.isEmpty {
                Text(model)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func stackedBar(_ groups: [KimiContextGroup]) -> some View {
        let total = max(1, groups.reduce(0) { $0 + max(0, $1.tokens) })
        return GeometryReader { proxy in
            HStack(spacing: 0) {
                ForEach(Array(groups.enumerated()), id: \.offset) { index, group in
                    let width = proxy.size.width * CGFloat(max(0, group.tokens)) / CGFloat(total)
                    Rectangle()
                        .fill(color(at: index))
                        .frame(width: width)
                }
            }
        }
        .frame(height: 16)
        .clipShape(Capsule())
        .background(Color.secondary.opacity(0.08), in: Capsule())
        .accessibilityLabel("上下文构成占比")
    }

    private func legend(_ groups: [KimiContextGroup]) -> some View {
        let total = max(1, groups.reduce(0) { $0 + max(0, $1.tokens) })
        return VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(groups.enumerated()), id: \.offset) { index, group in
                HStack(spacing: 8) {
                    Circle()
                        .fill(color(at: index))
                        .frame(width: 8, height: 8)
                    Text(RemoteContextFormatting.roleLabel(group.role))
                        .font(.caption)
                    Text("\(group.count) 条")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 4)
                    Text(RemoteContextFormatting.compactTokens(group.tokens))
                        .font(.caption)
                        .monospacedDigit()
                    Text("\(Int((Double(max(0, group.tokens)) / Double(total) * 100).rounded()))%")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .frame(width: 38, alignment: .trailing)
                }
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.secondary.opacity(0.06), in: RoundedRectangle(cornerRadius: 12))
    }

    private var itemsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("明细")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer(minLength: 4)
                Text(totalItems > items.count ? "已去重展示 \(items.count) / \(totalItems) 条" : "共 \(items.count) 条")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            if items.isEmpty {
                Text("没有可展示的上下文块。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(items, id: \.id) { item in
                    Button {
                        selection = ContextItemSelection(id: item.id, item: item)
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 6) {
                                Text(RemoteContextFormatting.roleLabel(item.role))
                                    .font(.caption2.weight(.semibold))
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(.secondary.opacity(0.12), in: Capsule())
                                if let name = item.name, !name.isEmpty {
                                    Text(name)
                                        .font(.caption.weight(.medium))
                                        .lineLimit(1)
                                }
                                Spacer(minLength: 4)
                                Text(RemoteContextFormatting.compactTokens(item.tokens))
                                    .font(.caption2)
                                    .monospacedDigit()
                                    .foregroundStyle(.secondary)
                            }
                            if !item.preview.isEmpty {
                                Text(item.preview)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(2)
                                    .multilineTextAlignment(.leading)
                            }
                        }
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(.secondary.opacity(0.05), in: RoundedRectangle(cornerRadius: 10))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("remote.context.item.\(item.id)")
                }
            }
        }
    }

    @MainActor
    private func load() async {
        isLoading = true
        errorMessage = nil
        guard let kimi = store.diagnosticsAPI.kimiFeature else {
            errorMessage = "当前连接不支持上下文透视。"
            isLoading = false
            return
        }
        do {
            async let summaryTask = kimi.contextSummary(
                server: store.server, sessionID: sessionID, agentID: nil
            )
            async let itemsTask = kimi.contextItemsPage(
                server: store.server, sessionID: sessionID, agentID: nil,
                roles: nil, offset: 0, limit: 50
            )
            let (loadedSummary, page) = try await (summaryTask, itemsTask)
            summary = loadedSummary
            items = RemoteContextFormatting.dedupeItems(page.items)
            totalItems = page.total
        } catch {
            errorMessage = KimiCommandRouter.errorMessage(error)
        }
        isLoading = false
    }
}

/// 上下文单块详情：拉取 parts 文本，限高内滚、可选中复制。
struct ContextItemDetailSheet: View {
    let store: RemoteMonitorStore
    let sessionID: String
    let item: KimiContextItemSummary

    @Environment(\.dismiss) private var dismiss
    @State private var text: String?
    @State private var isLoading = true
    @State private var errorMessage: String?

    init(
        store: RemoteMonitorStore,
        sessionID: String,
        item: KimiContextItemSummary
    ) {
        self.store = store
        self.sessionID = sessionID
        self.item = item
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 6) {
                        Text(RemoteContextFormatting.roleLabel(item.role))
                            .font(.caption.weight(.semibold))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(.secondary.opacity(0.12), in: Capsule())
                        if let name = item.name, !name.isEmpty {
                            Text(name)
                                .font(.caption)
                                .lineLimit(1)
                        }
                        Spacer(minLength: 4)
                        Text(RemoteContextFormatting.compactTokens(item.tokens))
                            .font(.caption2)
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                    if let text {
                        RemoteToolTextBlock(
                            title: "内容",
                            text: text,
                            monospaced: false,
                            maxHeight: 360,
                            accessibilityPrefix: "remote.context.detail.\(item.id)"
                        )
                    } else if let errorMessage {
                        VStack(spacing: 10) {
                            Text(errorMessage)
                                .font(.callout)
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.center)
                            Button("重试") {
                                _Concurrency.Task { await load() }
                            }
                            .buttonStyle(.bordered)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 24)
                    } else {
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.small)
                            Text("正在读取内容…")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity, alignment: .center)
                        .padding(.vertical, 24)
                    }
                }
                .padding(16)
            }
            .background(FeralTheme.chatBackground)
            .navigationTitle("上下文块")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    CloseButton { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .task {
            await load()
        }
    }

    @MainActor
    private func load() async {
        guard let kimi = store.diagnosticsAPI.kimiFeature else {
            errorMessage = "当前连接不支持上下文透视。"
            isLoading = false
            return
        }
        isLoading = true
        errorMessage = nil
        do {
            text = try await kimi.contextItemDetailText(
                server: store.server, sessionID: sessionID,
                itemID: item.id, agentID: nil
            )
        } catch {
            errorMessage = KimiCommandRouter.errorMessage(error)
        }
        isLoading = false
    }
}
