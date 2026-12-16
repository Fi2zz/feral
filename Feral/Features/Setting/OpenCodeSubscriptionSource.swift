import Foundation

struct OpenCodeSubscriptionSource: SubscriptionUsageSource {
    var client: OpenCodeUsageClient = .init()
    var now: @Sendable () -> Date = { Date() }

    var unavailableMessage: String {
        OpenCodeUsageError.notSignedIn.localizedDescription
    }

    func loadSubscriptionUsage() async throws -> SubscriptionUsageAvailability {
        do {
            let usage = try await client.fetch()
            var windows = [
                mapped(id: "rolling", title: "5 小时", window: usage.rolling),
                mapped(id: "weekly", title: "本周", window: usage.weekly),
                mapped(id: "monthly", title: "本月", window: usage.monthly),
            ].compactMap { $0 }
            if let forecast = usage.monthlyForecast(at: now()) {
                windows.append(
                    SubscriptionUsageWindow(
                        id: "monthly-forecast",
                        title: "预计期末",
                        usedFraction: forecast.fraction,
                        resetsAt: forecast.resetsAt,
                        displayPercent: forecast.percent
                    )
                )
            }
            return .available(SubscriptionUsageSnapshot(windows: windows))
        } catch OpenCodeUsageError.notSignedIn {
            return .unavailable
        }
    }

    private func mapped(
        id: String,
        title: String,
        window: OpenCodeUsage.Window?
    ) -> SubscriptionUsageWindow? {
        guard let window else { return nil }
        return SubscriptionUsageWindow(
            id: id,
            title: title,
            usedFraction: window.fraction,
            resetsAt: window.resetsAt,
            status: window.status
        )
    }
}
