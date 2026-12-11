import SwiftUI

struct KimiSubscriptionSource: SubscriptionUsageSource {
    var membershipClient: KimiMembershipUsageClient = .init()
    var client: KimiUsageClient = .init()

    var unavailableMessage: String { "登录 Kimi 后可查看用量。" }

    func loadSubscriptionUsage() async throws -> SubscriptionUsageAvailability {
        do {
            if let snapshot = try await membershipSnapshot() {
                return .available(snapshot)
            }
        } catch KimiUsageError.notLoggedIn {
            return .unavailable
        }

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

    /// 会员接口是月额度的来源；失败时返回 nil，让调用方回退到 coding 接口。
    private func membershipSnapshot() async throws -> SubscriptionUsageSnapshot? {
        do {
            let usage = try await membershipClient.fetch()
            let windows = [
                mapped(id: "five-hour", title: "5 小时", window: usage.fiveHour),
                mapped(id: "weekly", title: "本周", window: usage.weekly),
                mapped(id: "monthly", title: "本月", window: usage.monthly),
            ].compactMap { $0 }
            return windows.isEmpty ? nil : SubscriptionUsageSnapshot(windows: windows)
        } catch KimiUsageError.notLoggedIn {
            throw KimiUsageError.notLoggedIn
        } catch {
            #if DEBUG
            print("[KimiUsage] membership API failed, falling back to coding: \(error.localizedDescription)")
            #endif
            return nil
        }
    }

    private func mapped(
        id: String,
        title: String,
        window: KimiMembershipUsage.Window?
    ) -> SubscriptionUsageWindow? {
        guard let window else { return nil }
        return SubscriptionUsageWindow(
            id: id,
            title: title,
            usedFraction: window.clampedFraction,
            resetsAt: window.resetsAt
        )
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

    var body: some View {
        SubscriptionUsageSection(
            title: "Kimi Code 用量",
            footer: "Kimi Code 订阅额度，数据来自服务端。",
            reloadToken: reloadToken,
            source: KimiSubscriptionSource()
        )
    }
}
