import FeralSharedCore
import SwiftUI

/// 通用订阅额度区。provider 只需提供 snapshot，加载、刷新、失败保留旧数据都在这里。
struct SubscriptionUsageSection: View {
    let title: String
    let footer: String
    var reloadToken: Int = 0
    let source: any SubscriptionUsageSource

    @State private var state = UsageLoadState<SubscriptionUsageSnapshot>()

    var body: some View {
        SettingSection(title: title, footer: footer, state: state, refresh: load) {
            content
        }
        .task(id: reloadToken) {
            state.reset()
            await load()
        }
    }

    @ViewBuilder
    private var content: some View {
        switch state.phase {
        case .loading:
            UsageLoadingRow(title: "正在读取用量…")
        case .unavailable:
            VStack(alignment: .leading, spacing: 8) {
                Text(source.unavailableMessage)
                    .foregroundStyle(.secondary)
                UsageRetryButton(isRefreshing: state.isRefreshing) {
                    await load()
                }
            }
        case .failed(let message):
            UsageErrorRow(message: message, isRefreshing: state.isRefreshing) {
                await load()
            }
        case .loaded(let snapshot):
            if snapshot.windows.isEmpty {
                Text("服务端没有返回可显示的额度。")
                    .foregroundStyle(.secondary)
            } else {
                ForEach(snapshot.windows) { window in
                    usageRow(window)
                }
            }
            if !snapshot.extraLines.isEmpty {
                ForEach(snapshot.extraLines) { line in
                    VStack(alignment: .leading, spacing: 2) {
                        HStack {
                            Text(line.title)
                            Spacer()
                            Text(line.value)
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                        }
                        if let detail = line.detail, !detail.isEmpty {
                            Text(detail)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(.vertical, 2)
                }
            }
            if let sourceDescription = snapshot.sourceDescription, !sourceDescription.isEmpty {
                Text(sourceDescription)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if let refreshError = state.refreshError {
                UsageErrorRow(message: refreshError, isRefreshing: state.isRefreshing) {
                    await load()
                }
            }
        }
    }

    private func usageRow(_ window: SubscriptionUsageWindow) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(window.title)
                Spacer()
                Text("\(window.percent)%")
                    .monospacedDigit()
                    .foregroundStyle(tint(for: window))
            }
            ProgressView(value: window.usedFraction)
                .tint(tint(for: window))
            HStack(spacing: 6) {
                if let resetsAt = window.resetsAt {
                    Text("\(DateFormat.shortDateTimeText(resetsAt)) 重置")
                }
                if let status = window.status, status != "ok" {
                    Text(status)
                        .foregroundStyle(.orange)
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        .padding(.vertical, 2)
    }

    private func tint(for window: SubscriptionUsageWindow) -> Color {
        if let status = window.status, status != "ok" { return .orange }
        switch window.usedFraction {
        case ..<0.70: return .green
        case ..<0.90: return .orange
        default: return .red
        }
    }

    private func load() async {
        guard let refreshID = state.beginRefresh() else { return }
        defer { state.endRefresh(refreshID) }

        do {
            let availability = try await source.loadSubscriptionUsage()
            guard state.isCurrent(refreshID) else { return }
            switch availability {
            case .available(let snapshot):
                state.succeed(snapshot)
            case .unavailable:
                state.markUnavailable()
            }
        } catch {
            guard state.isCurrent(refreshID) else { return }
            state.fail(error.localizedDescription)
        }
    }
}
