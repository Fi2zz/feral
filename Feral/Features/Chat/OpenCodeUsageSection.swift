import SwiftUI

/// 设置页「用量」区的加载状态。抽出来是为了让失败保留旧数据、未登录清空等行为可单测。
struct OpenCodeLoadState<Value: Equatable>: Equatable {
    enum Phase: Equatable {
        case loading
        case loaded(Value)
        case unavailable
        case failed(String)
    }

    private(set) var phase: Phase = .loading
    private(set) var isRefreshing = false
    private(set) var refreshError: String?
    private var refreshID: UUID?

    mutating func reset() {
        phase = .loading
        refreshError = nil
        isRefreshing = false
        refreshID = nil
    }

    mutating func beginRefresh(replacing: Bool = false) -> UUID? {
        guard replacing || !isRefreshing else { return nil }
        let id = UUID()
        refreshID = id
        isRefreshing = true
        return id
    }

    func isCurrent(_ id: UUID) -> Bool {
        refreshID == id
    }

    mutating func endRefresh(_ id: UUID) {
        guard refreshID == id else { return }
        refreshID = nil
        isRefreshing = false
    }

    mutating func succeed(_ value: Value) {
        phase = .loaded(value)
        refreshError = nil
    }

    mutating func fail(_ message: String) {
        switch phase {
        case .loaded:
            refreshError = message
        default:
            phase = .failed(message)
        }
    }

    mutating func markUnavailable() {
        phase = .unavailable
        refreshError = nil
    }
}

typealias OpenCodeUsageLoadState = OpenCodeLoadState<OpenCodeUsage>
typealias OpenCodeModelUsageLoadState = OpenCodeLoadState<[OpenCodeModelUsage]>

/// OpenCode Go 用量。上下两个可折叠区：订阅额度和按模型用量。
struct OpenCodeUsageSection: View {
    /// 登录状态变化时由设置页递增，触发重新读取。
    var reloadToken: Int = 0

    private let client = OpenCodeUsageClient()

    @State private var subscription = OpenCodeUsageLoadState()
    @State private var models = OpenCodeModelUsageLoadState()

    @State private var modelRangeMode: ModelRangeMode = .today
    @State private var customRange: ClosedRange<Date>?

    private enum ModelRangeMode: Hashable {
        case today
        case week
        case month
        case all
        case custom
    }

    var body: some View {
        Group {
            subscriptionSection
            modelsSection
        }
        .task(id: reloadToken) {
            subscription.reset()
            models.reset()
            await refreshAll()
        }
    }

    private var subscriptionSection: some View {
        Section {
            subscriptionContent
        } header: {
            sectionLabel("订阅用量", state: subscription) {
                await loadSubscription()
            }
        } footer: {
            Text("OpenCode Go 订阅额度，数据来自服务端。")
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
        state: OpenCodeLoadState<Value>,
        refresh: @escaping () async -> Void
    ) -> some View {
        HStack {
            Text(title)
            Spacer()
            if case .loaded = state.phase {
                refreshButton(isRefreshing: state.isRefreshing, action: refresh)
            }
        }
    }

    // MARK: - 订阅额度

    @ViewBuilder
    private var subscriptionContent: some View {
        switch subscription.phase {
        case .loading:
            loadingRow("正在读取用量…")
        case .unavailable:
            VStack(alignment: .leading, spacing: 8) {
                Text(OpenCodeUsageError.notSignedIn.localizedDescription)
                    .foregroundStyle(.secondary)
                retryButton(isRefreshing: subscription.isRefreshing) {
                    await loadSubscription()
                }
            }
        case .failed(let message):
            errorRow(message, isRefreshing: subscription.isRefreshing) {
                await loadSubscription()
            }
        case .loaded(let usage):
            let rows = rows(for: usage)
            if rows.isEmpty {
                Text("服务端没有返回可显示的额度。")
                    .foregroundStyle(.secondary)
            } else {
                ForEach(rows) { row in
                    usageRow(title: row.title, window: row.window)
                }
            }
            if let refreshError = subscription.refreshError {
                errorRow(refreshError, isRefreshing: subscription.isRefreshing) {
                    await loadSubscription()
                }
            }
        }
    }

    private struct Row: Identifiable {
        let title: String
        let window: OpenCodeUsage.Window
        var id: String { title }
    }

    private func rows(for usage: OpenCodeUsage) -> [Row] {
        let candidates: [(String, OpenCodeUsage.Window?)] = [
            ("5 小时", usage.rolling),
            ("本周", usage.weekly),
            ("本月", usage.monthly),
        ]
        return candidates.compactMap { title, window in
            window.map { Row(title: title, window: $0) }
        }
    }

    private func usageRow(title: String, window: OpenCodeUsage.Window) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(title)
                Spacer()
                Text("\(Int(window.clampedPercent.rounded()))%")
                    .monospacedDigit()
                    .foregroundStyle(tint(for: window))
            }
            ProgressView(value: window.fraction)
                .tint(tint(for: window))
            HStack(spacing: 6) {
                if let resetsAt = window.resetsAt {
                    Text("\(DateFormat.shortDateTimeText(resetsAt)) 重置")
                }
                if window.status != "ok" {
                    Text(window.status)
                        .foregroundStyle(.orange)
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        .padding(.vertical, 2)
    }

    private func tint(for window: OpenCodeUsage.Window) -> Color {
        if window.status != "ok" { return .orange }
        switch window.clampedPercent {
        case ..<70: return .green
        case ..<90: return .orange
        default: return .red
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
            loadingRow("正在读取模型用量…")
        case .unavailable:
            VStack(alignment: .leading, spacing: 8) {
                Text(OpenCodeUsageError.notSignedIn.localizedDescription)
                    .foregroundStyle(.secondary)
                retryButton(isRefreshing: models.isRefreshing) {
                    await loadModels()
                }
            }
        case .failed(let message):
            errorRow(message, isRefreshing: models.isRefreshing) {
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
                errorRow(refreshError, isRefreshing: models.isRefreshing) {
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

    // MARK: - 通用

    private func loadingRow(_ title: String) -> some View {
        HStack(spacing: 8) {
            ProgressView()
            Text(title)
                .foregroundStyle(.secondary)
        }
    }

    private func errorRow(
        _ message: String,
        isRefreshing: Bool,
        retry: @escaping () async -> Void
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(message)
                .font(.footnote)
                .foregroundStyle(.red)
            retryButton(isRefreshing: isRefreshing, action: retry)
        }
    }

    private func refreshButton(
        isRefreshing: Bool,
        action: @escaping () async -> Void
    ) -> some View {
        Button(isRefreshing ? "刷新中…" : "刷新") {
            Task { await action() }
        }
        .font(.caption)
        .buttonStyle(.borderless)
        .disabled(isRefreshing)
    }

    private func retryButton(
        isRefreshing: Bool,
        action: @escaping () async -> Void
    ) -> some View {
        Button(isRefreshing ? "重试中…" : "重试") {
            Task { await action() }
        }
        .disabled(isRefreshing)
    }

    private func refreshAll() async {
        async let subscriptionLoad: Void = loadSubscription()
        async let modelsLoad: Void = loadModels()
        _ = await (subscriptionLoad, modelsLoad)
    }

    private func loadSubscription() async {
        guard let refreshID = subscription.beginRefresh() else { return }
        defer { subscription.endRefresh(refreshID) }

        do {
            subscription.succeed(try await client.fetch())
        } catch OpenCodeUsageError.notSignedIn {
            subscription.markUnavailable()
        } catch {
            subscription.fail(error.localizedDescription)
        }
    }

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
