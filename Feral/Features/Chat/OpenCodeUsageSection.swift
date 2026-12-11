import SwiftUI

typealias OpenCodeUsageLoadState = UsageLoadState<OpenCodeUsage>
typealias OpenCodeModelUsageLoadState = UsageLoadState<[OpenCodeModelUsage]>

/// OpenCode Go 用量。用分段控制切换订阅额度和按模型用量。
struct OpenCodeUsageSection: View {
    /// 登录状态变化时由设置页递增，触发重新读取。
    var reloadToken: Int = 0

    private let client = OpenCodeUsageClient()

    @State private var models = OpenCodeModelUsageLoadState()
    @State private var mode: UsageMode = .subscription

    @State private var modelRangeMode: ModelRangeMode = .today
    @State private var customRange: ClosedRange<Date>?

    private enum UsageMode: Hashable {
        case subscription
        case models
    }

    private enum ModelRangeMode: Hashable {
        case today
        case week
        case month
        case all
        case custom
    }

    var body: some View {
        Group {
            Section {
                Picker("用量类型", selection: $mode) {
                    Text("订阅用量").tag(UsageMode.subscription)
                    Text("模型用量").tag(UsageMode.models)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .accessibilityIdentifier("opencode.usage.mode")
            }
            .listRowBackground(Color.clear)

            switch mode {
            case .subscription:
                SubscriptionUsageSection(
                    title: "订阅用量",
                    footer: "OpenCode Go 订阅额度，数据来自服务端。",
                    reloadToken: reloadToken,
                    source: OpenCodeSubscriptionSource()
                )
            case .models:
                modelsSection
            }
        }
        .task(id: reloadToken) {
            models.reset()
            await loadModels()
        }
    }

    private var modelsSection: some View {
        Section {
            modelsContent
        } header: {
            sectionLabel("模型用量", state: models) {
                await loadModels()
            }
        } footer: {
            Text(modelFooterText)
        }
    }

    private func sectionLabel<Value: Equatable>(
        _ title: String,
        state: UsageLoadState<Value>,
        refresh: @escaping () async -> Void
    ) -> some View {
        HStack {
            Text(title)
            Spacer()
            if case .loaded = state.phase {
                UsageRefreshButton(isRefreshing: state.isRefreshing, action: refresh)
            }
        }
    }

    // MARK: - 模型用量

    @ViewBuilder
    private var modelsContent: some View {
        Picker("时间范围", selection: $modelRangeMode) {
            Text("今天").tag(ModelRangeMode.today)
            Text("本周").tag(ModelRangeMode.week)
            Text("本月").tag(ModelRangeMode.month)
            Text("全部").tag(ModelRangeMode.all)
            Text("按日").tag(ModelRangeMode.custom)
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .padding(.bottom, 4)
        .onChange(of: modelRangeMode) { _, _ in
            models.reset()
            Task { await loadModels() }
        }

        if modelRangeMode == .custom {
            HStack(spacing: 6) {
                DatePicker(
                    "开始日期",
                    selection: customStartBinding,
                    in: Date.distantPast...Date(),
                    displayedComponents: .date
                )
                .labelsHidden()
                .datePickerStyle(.compact)
                .environment(\.locale, Locale(identifier: "zh_CN"))

                Text("-")

                DatePicker(
                    "结束日期",
                    selection: customEndBinding,
                    in: customRangeLowerBound...max(customRangeLowerBound, Date()),
                    displayedComponents: .date
                )
                .labelsHidden()
                .datePickerStyle(.compact)
                .environment(\.locale, Locale(identifier: "zh_CN"))

                Spacer()

                Button("刷新") {
                    models.reset()
                    Task { await loadModels() }
                }
                .font(.caption)
            }
            .font(.caption)
        }

        switch models.phase {
        case .loading:
            UsageLoadingRow(title: "正在读取模型用量…")
        case .unavailable:
            VStack(alignment: .leading, spacing: 8) {
                Text(OpenCodeUsageError.notSignedIn.localizedDescription)
                    .foregroundStyle(.secondary)
                UsageRetryButton(isRefreshing: models.isRefreshing) {
                    await loadModels()
                }
            }
        case .failed(let message):
            UsageErrorRow(message: message, isRefreshing: models.isRefreshing) {
                await loadModels()
            }
        case .loaded(let usages):
            if usages.isEmpty {
                Text("这个时间范围没有模型用量。")
                    .foregroundStyle(.secondary)
            } else {
                ForEach(usages) { usage in
                    modelRow(usage)
                }
            }
            if let refreshError = models.refreshError {
                UsageErrorRow(message: refreshError, isRefreshing: models.isRefreshing) {
                    await loadModels()
                }
            }
        }
    }

    private func modelRow(_ usage: OpenCodeModelUsage) -> some View {
        DisclosureGroup {
            Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 6) {
                GridRow {
                    detail("输入", tokenText(usage.inputTokens))
                    detail("输出", tokenText(usage.outputTokens))
                }
                GridRow {
                    detail("缓存读", tokenText(usage.cacheReadTokens))
                    detail("缓存写", tokenText(usage.cacheWriteTokens))
                }
            }
            .font(.caption)
            .padding(.top, 6)
        } label: {
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline) {
                    Text(displayName(for: usage.model))
                        .lineLimit(1)
                    Spacer(minLength: 12)
                    Text(costText(usage))
                        .monospacedDigit()
                        .foregroundStyle(usage.costMicroCents == 0 ? .secondary : .primary)
                }
                Text("\(countText(usage.requests)) 次请求 · \(tokenText(usage.tokens)) tokens")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 2)
    }

    private func detail(_ title: String, _ value: String) -> some View {
        HStack(spacing: 4) {
            Text(title)
                .foregroundStyle(.secondary)
            Text(value)
                .monospacedDigit()
        }
    }

    private var modelFooterText: String {
        switch modelRangeMode {
        case .today:
            return "今天的模型用量，按花费排序。"
        case .week:
            return "本周的模型用量，按花费排序。"
        case .month:
            return "本月的模型用量，按花费排序。"
        case .all:
            return "全部模型用量，按花费排序。"
        case .custom:
            if let customRange {
                return "\(customRangeText(customRange)) 的模型用量，按花费排序。"
            }
            return "按日期查看模型用量。"
        }
    }

    private var modelQuery: OpenCodeModelUsageQuery {
        let calendar = Self.modelCalendar
        let now = Date()
        switch modelRangeMode {
        case .today:
            return OpenCodeModelUsageQuery(since: calendar.startOfDay(for: now))
        case .week:
            let weekday = calendar.component(.weekday, from: now)
            let daysSinceMonday = (weekday + 5) % 7
            let start = calendar.date(
                byAdding: .day,
                value: -daysSinceMonday,
                to: calendar.startOfDay(for: now)
            ) ?? now
            return OpenCodeModelUsageQuery(from: start, to: now)
        case .month:
            let start = calendar.date(
                from: calendar.dateComponents([.year, .month], from: now)
            ) ?? now
            return OpenCodeModelUsageQuery(from: start, to: now)
        case .all:
            return OpenCodeModelUsageQuery(all: true)
        case .custom:
            let range = customRange ?? defaultCustomRange
            return OpenCodeModelUsageQuery(from: range.lowerBound, to: range.upperBound)
        }
    }

    private var defaultCustomRange: ClosedRange<Date> {
        let day = Self.modelCalendar.startOfDay(for: Date())
        return day...day
    }

    private var customRangeLowerBound: Date {
        (customRange ?? defaultCustomRange).lowerBound
    }

    private var customStartBinding: Binding<Date> {
        Binding(
            get: { (customRange ?? defaultCustomRange).lowerBound },
            set: { newStart in
                let calendar = Self.modelCalendar
                let start = calendar.startOfDay(for: newStart)
                let currentEnd = (customRange ?? defaultCustomRange).upperBound
                customRange = start...max(start, currentEnd)
                models.reset()
                Task { await loadModels() }
            }
        )
    }

    private var customEndBinding: Binding<Date> {
        Binding(
            get: { (customRange ?? defaultCustomRange).upperBound },
            set: { newEnd in
                let calendar = Self.modelCalendar
                let end = calendar.startOfDay(for: newEnd)
                let currentStart = (customRange ?? defaultCustomRange).lowerBound
                customRange = min(currentStart, end)...end
                models.reset()
                Task { await loadModels() }
            }
        )
    }

    private static var modelCalendar: Calendar {
        var calendar = Calendar.current
        calendar.firstWeekday = 2
        return calendar
    }

    private func customRangeText(_ range: ClosedRange<Date>) -> String {
        let start = DateFormat.yearMonthDayText(range.lowerBound)
        let end = DateFormat.yearMonthDayText(range.upperBound)
        return "\(start) - \(end)"
    }

    private func displayName(for modelID: String) -> String {
        ChatProvider.openCodeGo.models.first { $0.id == modelID }?.title ?? modelID
    }

    private func costText(_ usage: OpenCodeModelUsage) -> String {
        if usage.costMicroCents == 0 {
            return "免费"
        }
        let dollars = usage.costUSD
        if dollars < 0.01 {
            return "<$0.01"
        }
        return String(format: "$%.2f", locale: Locale(identifier: "en_US_POSIX"), dollars)
    }

    private func tokenText(_ count: Int) -> String {
        if count <= 0 {
            return "—"
        }
        if count >= 1_000_000_000 {
            return String(format: "%.1fB", locale: Locale(identifier: "en_US_POSIX"), Double(count) / 1_000_000_000)
        }
        if count >= 1_000_000 {
            return String(format: "%.1fM", locale: Locale(identifier: "en_US_POSIX"), Double(count) / 1_000_000)
        }
        if count >= 1_000 {
            return String(format: "%.1fK", locale: Locale(identifier: "en_US_POSIX"), Double(count) / 1_000)
        }
        return "\(count)"
    }

    private func countText(_ count: Int) -> String {
        count.formatted()
    }

    // MARK: - 模型用量加载

    private func loadModels() async {
        guard let refreshID = models.beginRefresh(replacing: true) else { return }
        defer { models.endRefresh(refreshID) }

        do {
            let usages = try await client.fetchModels(query: modelQuery)
            guard models.isCurrent(refreshID) else { return }
            models.succeed(usages)
        } catch OpenCodeUsageError.notSignedIn {
            guard models.isCurrent(refreshID) else { return }
            models.markUnavailable()
        } catch {
            guard models.isCurrent(refreshID) else { return }
            models.fail(error.localizedDescription)
        }
    }
}
