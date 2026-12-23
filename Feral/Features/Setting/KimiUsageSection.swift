import KimiKit
import SwiftUI

struct KimiSubscriptionSource: SubscriptionUsageSource {
    var client: KimiUsageClient = .init()
    var kapServerProvider: (@Sendable () async -> RemoteServer?)? = nil
    var kapUsageLoader: (@Sendable (RemoteServer) async throws -> KimiUsageSnapshot)? = nil

    init(
        client: KimiUsageClient = .init(),
        kapServerProvider: (@Sendable () async -> RemoteServer?)? = nil,
        kapUsageLoader: (@Sendable (RemoteServer) async throws -> KimiUsageSnapshot)? = nil
    ) {
        self.client = client
        self.kapServerProvider = kapServerProvider
        self.kapUsageLoader = kapUsageLoader
    }

    var unavailableMessage: String { "登录 Kimi 后可查看用量。" }

    func loadSubscriptionUsage() async throws -> SubscriptionUsageAvailability {
        let server = await kapServerProvider?()
        if let server {
            let loader = kapUsageLoader ?? { target in
                let bridge = KimiBridgeClient(server: target)
                return try await bridge.fetchKAPUsageSnapshot(server: target)
            }
            if let snapshot = try? await loader(server) {
                let mapped = Self.mappedAvailability(snapshot: snapshot)
                if case .available = mapped { return mapped }
            }
        }
        let region = server.flatMap { KimiRegionSupport.region(forServerURL: $0.url) }
        do {
            let snapshot = try await client.fetchSnapshot(region: region)
            let mapped = Self.mappedAvailability(snapshot: snapshot)
            guard case let .available(value) = mapped, !value.windows.isEmpty else {
                throw KimiUsageError.unsupported
            }
            return mapped
        } catch KimiUsageError.notLoggedIn {
            return .unavailable
        }
    }

    static func mappedAvailability(snapshot: KimiUsageSnapshot) -> SubscriptionUsageAvailability {
        func mapped(
            id: String, title: String, window: KimiUsageWindow?
        ) -> SubscriptionUsageWindow? {
            guard let window else { return nil }
            return SubscriptionUsageWindow(
                id: id,
                title: title,
                usedFraction: window.clampedFraction,
                resetsAt: window.resetsAt
            )
        }
        let windows = [
            mapped(id: "five-hour", title: "5 小时", window: snapshot.fiveHour),
            mapped(id: "weekly", title: "本周", window: snapshot.weekly),
            mapped(id: "monthly", title: "本月", window: snapshot.monthTotal),
            mapped(id: "month-code", title: "月度 Code 额度", window: snapshot.monthCode),
        ].compactMap { $0 }
        var extraLines: [SubscriptionUsageExtraLine] = []
        if let extra = snapshot.extraUsage {
            var details: [String] = []
            if let total = extra.totalText { details.append("总额 \(total)") }
            if let used = extra.monthlyUsedText { details.append("本月已用 \(used)") }
            if let limit = extra.monthlyChargeLimitText { details.append("月度限额 \(limit)") }
            extraLines.append(SubscriptionUsageExtraLine(
                id: "extra-usage",
                title: "加油包余额",
                value: extra.balanceText,
                detail: details.isEmpty ? nil : details.joined(separator: " · ")
            ))
        }
        guard !windows.isEmpty || !extraLines.isEmpty else {
            return .available(SubscriptionUsageSnapshot(windows: []))
        }
        return .available(SubscriptionUsageSnapshot(
            windows: windows,
            extraLines: extraLines,
            sourceDescription: snapshot.sourceDescription
        ))
    }
}

struct KimiUsageSection: View {
    var reloadToken: Int = 0
    var computers: [RemoteServer] = []
    var currentComputerID: String? = nil

    @State private var usageReload = 0
    @State private var quotaHost: KimiQuotaCardHost?
    @State private var showingQuotaCards = false

    init(
        reloadToken: Int = 0,
        computers: [RemoteServer] = [],
        currentComputerID: String? = nil
    ) {
        self.reloadToken = reloadToken
        self.computers = computers
        self.currentComputerID = currentComputerID
    }

    private var kimiServers: [RemoteServer] {
        computers.filter { $0.provider == .kimiCode }
    }

    private var preferredKimiServer: RemoteServer? {
        if let currentComputerID,
           let current = kimiServers.first(where: { $0.id == currentComputerID }) {
            return current
        }
        return kimiServers.first
    }

    var body: some View {
        let kapServer = preferredKimiServer
        Group {
            SubscriptionUsageSection(
                title: "用量",
                footer: "Kimi Code 订阅额度，数据来自服务端。",
                reloadToken: reloadToken &+ usageReload,
                source: KimiSubscriptionSource(
                    kapServerProvider: { kapServer }
                )
            )
            if let quotaHost {
                Section {
                    Button {
                        showingQuotaCards = true
                    } label: {
                        Label("查看额度重置卡", systemImage: "ticket")
                    }
                    .accessibilityIdentifier("kimi.quotaCards.entry")
                } header: {
                    Text("额度重置卡")
                } footer: {
                    Text(KimiQuotaResetCardAvailability.hint(displayName: quotaHost.displayName))
                }
            }
        }
        .task(id: quotaTaskKey) {
            await resolveQuotaHost()
        }
        .sheet(isPresented: $showingQuotaCards) {
            if let quotaHost {
                QuotaResetCardsView(
                    server: quotaHost.server,
                    displayName: quotaHost.displayName,
                    onQuotaRefreshed: { usageReload &+= 1 }
                )
            }
        }
    }

    private var quotaTaskKey: String {
        [
            String(reloadToken),
            String(usageReload),
            currentComputerID ?? "",
            kimiServers.map { "\($0.id):\($0.url)" }.joined(separator: ","),
        ].joined(separator: "|")
    }

    private func resolveQuotaHost() async {
        let servers = kimiServers
        guard !servers.isEmpty else {
            quotaHost = nil
            return
        }
        let host = await KimiQuotaResetCardAvailability.resolve(
            servers: servers,
            onlineDeviceIDs: { server in
                guard server.deviceID != nil, let origin = URL(string: server.url) else {
                    return nil
                }
                let client = KimiDeviceClient(session: .kimi, auth: .shared, relayOrigin: origin)
                guard let list = try? await client.devices() else { return nil }
                return Set(list.devices.filter(\.isOnline).map(\.deviceID))
            },
            gatesProvider: { server in
                let bridge = KimiBridgeClient(server: server)
                guard let meta = await bridge.kimiMeta(server: server) else { return nil }
                return meta.gates
            }
        )
        quotaHost = host
    }
}
