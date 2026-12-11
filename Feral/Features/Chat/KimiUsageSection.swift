import SwiftUI

struct KimiSubscriptionSource: SubscriptionUsageSource {
    var client: KimiUsageClient = .init()

    var unavailableMessage: String { "登录 Kimi 后可查看用量。" }

    func loadSubscriptionUsage() async throws -> SubscriptionUsageAvailability {
        do {
            let usage = try await client.fetch()
            let windows = [
                mapped(id: "five-hour", title: "5 小时", window: usage.fiveHour),
                mapped(id: "weekly", title: "本周", window: usage.weekly),
                mapped(id: "monthly", title: "本月", window: usage.monthTotal),
            ].compactMap { $0 }
            guard !windows.isEmpty else {
                throw KimiUsageError.unsupported
            }
            return .available(SubscriptionUsageSnapshot(windows: windows))
        } catch KimiUsageError.notLoggedIn {
            return .unavailable
        }
    }

    private func mapped(
        id: String,
        title: String,
        window: KimiCodeUsage.Window?
    ) -> SubscriptionUsageWindow? {
        guard let window else { return nil }
        return SubscriptionUsageWindow(
            id: id,
            title: title,
            usedFraction: window.clampedFraction,
            resetsAt: window.resetsAt
        )
    }
}

struct KimiUsageSection: View {
    var reloadToken: Int = 0

    @State private var isLoggedIn = false

    var body: some View {
        Group {
            if isLoggedIn {
                SubscriptionUsageSection(
                    title: "Kimi Code 用量",
                    footer: "Kimi Code 订阅额度，数据来自服务端。",
                    reloadToken: reloadToken,
                    source: KimiSubscriptionSource()
                )
            }
        }
        .task(id: reloadToken) {
            isLoggedIn = await KimiAuthStore.shared.isLoggedIn
        }
    }
}
