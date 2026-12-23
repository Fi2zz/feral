import Foundation
import KimiKit
import Observation

nonisolated protocol KimiDeviceLoading: Sendable {
    func devices() async throws -> KimiDeviceList
}

@MainActor
@Observable
final class KimiDeviceStore {
    enum Phase: Equatable {
        case idle
        case loading
        case loaded
        case failed(String)
    }

    private let client: any KimiDeviceLoading
    private let loadServers: () -> [RemoteServer]
    private let saveServers: ([RemoteServer]) throws -> Void
    private let renameDeviceAction: (String, String) async throws -> Void
    private let deleteDeviceAction: (String) async throws -> Void
    private let deactivateDeviceAction: (String) async throws -> Void
    private let currentDeviceContext: () -> KimiDeviceCurrentContext
    private let activeRelayOriginProvider: () -> URL?
    private(set) var devices: [KimiDevice] = []
    private(set) var phase: Phase = .idle
    private(set) var actionError: String?
    private(set) var busyDeviceID: String?

    var hasOnlineDevice: Bool { devices.contains(where: \.isOnline) }

    init(
        client: any KimiDeviceLoading = KimiDeviceClient(),
        loadServers: @escaping () -> [RemoteServer] = {
            (try? RemoteServerStore().load()) ?? []
        },
        saveServers: @escaping ([RemoteServer]) throws -> Void = {
            try RemoteServerStore().save($0)
        },
        renameDevice: ((String, String) async throws -> Void)? = nil,
        deleteDevice: ((String) async throws -> Void)? = nil,
        deactivateDevice: ((String) async throws -> Void)? = nil,
        currentDeviceContext: (() -> KimiDeviceCurrentContext)? = nil,
        activeRelayOriginProvider: (() -> URL?)? = nil,
        kimiClientProvider: ((RemoteServer) -> any KimiFeatureAPI)? = nil
    ) {
        self.client = client
        self.loadServers = loadServers
        self.saveServers = saveServers

        let serversLoader = loadServers
        let contextProvider: () -> KimiDeviceCurrentContext = currentDeviceContext ?? {
            let key = "feral.remote.currentComputerID"
            let currentID = UserDefaults.standard.string(forKey: key)
            let servers = serversLoader()
            guard let currentID,
                  let server = servers.first(where: { $0.id == currentID }),
                  server.provider == .kimiCode
            else {
                return KimiDeviceCurrentContext()
            }
            return KimiDeviceCurrentContext(
                deviceID: server.deviceID, hasCurrentKimiConnection: true
            )
        }
        self.currentDeviceContext = contextProvider
        let relayProvider: () -> URL? = activeRelayOriginProvider ?? {
            let raw = UserDefaults.standard.string(forKey: KimiAuthStore.regionDefaultsKey)
            let region = raw.flatMap(KimiRegion.init(rawValue:)) ?? .mainland
            return URL(string: region.relayOrigin)
        }
        self.activeRelayOriginProvider = relayProvider
        let makeKimiClient: (RemoteServer) -> any KimiFeatureAPI = kimiClientProvider ?? { server in
            KimiBridgeClient(server: server) as any KimiFeatureAPI
        }

        self.renameDeviceAction = renameDevice ?? { id, alias in
            let context = contextProvider()
            if let server = Self.preferredKimiServer(
                servers: serversLoader(), currentDeviceID: context.deviceID
            ) {
                try await makeKimiClient(server).renameDevice(
                    server: server, id: id, alias: alias
                )
            } else {
                try await KimiDeviceClient().rename(id: id, alias: alias)
            }
        }
        self.deleteDeviceAction = deleteDevice ?? { id in
            let context = contextProvider()
            if let server = Self.preferredKimiServer(
                servers: serversLoader(), currentDeviceID: context.deviceID
            ) {
                try await makeKimiClient(server).deleteDevice(server: server, id: id)
            } else {
                try await KimiDeviceClient().delete(id: id)
            }
        }
        self.deactivateDeviceAction = deactivateDevice ?? { id in
            let context = contextProvider()
            if let server = Self.preferredKimiServer(
                servers: serversLoader(), currentDeviceID: context.deviceID
            ) {
                try await makeKimiClient(server).deactivateDevice(server: server, id: id)
            } else {
                try await KimiDeviceClient().deactivate(id: id)
            }
        }
    }

    func load() async {
        phase = .loading
        actionError = nil
        do {
            devices = try await client.devices().devices
            syncSavedServers()
            phase = .loaded
        } catch {
            phase = .failed(
                (error as? RemoteError)?.message ?? error.localizedDescription
            )
        }
    }

    func reset() {
        devices = []
        phase = .idle
        actionError = nil
        busyDeviceID = nil
    }

    /// 按扫码得到的 device id 刷新设备列表并校验设备属于当前账号且在线。
    func connectableDevice(deviceID: String) async throws -> KimiDevice {
        phase = .loading
        do {
            devices = try await client.devices().devices
            syncSavedServers()
            phase = .loaded
        } catch {
            let message = (error as? RemoteError)?.message ?? error.localizedDescription
            phase = .failed(message)
            throw RemoteError(message)
        }
        guard let device = devices.first(where: { $0.deviceID == deviceID }) else {
            throw RemoteError("这台电脑不在当前 Kimi 账号下。确认手机和电脑登录的是同一个 Kimi 账号。")
        }
        guard device.isOnline else {
            throw RemoteError("这台电脑离线了。确认电脑上的 `kimi rc` 还在运行并保持联网。")
        }
        return device
    }

    // MARK: - 设备管理

    @discardableResult
    func renameDevice(deviceID: String, alias: String) async -> Bool {
        guard busyDeviceID == nil else { return false }
        let clean: String
        switch KimiDeviceAdminPolicy.validatedAlias(alias) {
        case let .success(value):
            clean = value
        case let .failure(error):
            actionError = error.message
            return false
        }
        busyDeviceID = deviceID
        actionError = nil
        defer { busyDeviceID = nil }
        do {
            try await renameDeviceAction(deviceID, clean)
            if let index = devices.firstIndex(where: { $0.deviceID == deviceID }) {
                devices[index].alias = clean
            }
            syncSavedServers()
            return true
        } catch {
            actionError = Self.message(error)
            return false
        }
    }

    @discardableResult
    func removeDevice(deviceID: String, currentDeviceID: String?) async -> Bool {
        guard canAdminTarget(deviceID: deviceID, explicitCurrentDeviceID: currentDeviceID) else {
            actionError = KimiDeviceAdminPolicy.currentDeviceProtectedMessage
            return false
        }
        guard busyDeviceID == nil else { return false }
        busyDeviceID = deviceID
        actionError = nil
        defer { busyDeviceID = nil }
        do {
            try await deleteDeviceAction(deviceID)
            devices.removeAll { $0.deviceID == deviceID }
            removeSavedServer(deviceID: deviceID)
            syncSavedServers()
            await load()
            return true
        } catch {
            actionError = Self.message(error)
            return false
        }
    }

    @discardableResult
    func deactivateDevice(deviceID: String, currentDeviceID: String?) async -> Bool {
        guard canAdminTarget(deviceID: deviceID, explicitCurrentDeviceID: currentDeviceID) else {
            actionError = KimiDeviceAdminPolicy.currentDeviceProtectedMessage
            return false
        }
        guard busyDeviceID == nil else { return false }
        busyDeviceID = deviceID
        actionError = nil
        defer { busyDeviceID = nil }
        do {
            try await deactivateDeviceAction(deviceID)
            await load()
            return true
        } catch {
            actionError = Self.message(error)
            return false
        }
    }

    func clearActionError() {
        actionError = nil
    }

    private static func message(_ error: any Error) -> String {
        (error as? RemoteError)?.message
            ?? (error as? KimiError)?.message
            ?? error.localizedDescription
    }

    // MARK: - 当前设备保护 / KAP 路由

    private func canAdminTarget(deviceID: String, explicitCurrentDeviceID: String?) -> Bool {
        let explicit = explicitCurrentDeviceID?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !explicit.isEmpty {
            return KimiDeviceAdminPolicy.canRemove(
                deviceID: deviceID, currentDeviceID: explicit, hasCurrentKimiConnection: true
            )
        }
        let context = currentDeviceContext()
        let resolved = context.deviceID?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return KimiDeviceAdminPolicy.canRemove(
            deviceID: deviceID,
            currentDeviceID: resolved.isEmpty ? nil : resolved,
            hasCurrentKimiConnection: context.hasCurrentKimiConnection
        )
    }

    private nonisolated static func preferredKimiServer(
        servers: [RemoteServer], currentDeviceID: String?
    ) -> RemoteServer? {
        let kimiServers = servers.filter { $0.provider == .kimiCode }
        guard !kimiServers.isEmpty else { return nil }
        let current = currentDeviceID?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !current.isEmpty,
           let match = kimiServers.first(where: { $0.deviceID == current }) {
            return match
        }
        return kimiServers.first(where: { $0.deviceID != nil }) ?? kimiServers.first
    }

    private func removeSavedServer(deviceID: String) {
        let saved = loadServers()
        let updated = saved.filter { server in
            !(server.provider == .kimiCode && server.deviceID == deviceID)
        }
        guard updated.count != saved.count else { return }
        try? saveServers(updated)
    }

    /// relay 设备列表是权威来源：改名跟着更新；仅清理同区非当前且明确已不存在的设备，
    /// 跨区 server 与当前连接 Kimi server 一律保留，避免切换 Global/Mainland 或列表不完整时误删。
    private func syncSavedServers() {
        let saved = loadServers()
        guard !saved.isEmpty else { return }
        let aliases = Dictionary(
            devices.map { ($0.deviceID, $0.alias) },
            uniquingKeysWith: { _, last in last }
        )
        let context = currentDeviceContext()
        let activeHost = activeRelayOriginProvider()?.host?.lowercased()
        var updated: [RemoteServer] = []
        var changed = false
        for var server in saved {
            if server.provider == .kimiCode, let deviceID = server.deviceID {
                if let alias = aliases[deviceID] {
                    if server.name != alias {
                        server.name = alias
                        changed = true
                    }
                } else {
                    let preserveCurrent = context.hasCurrentKimiConnection
                        && (context.deviceID == nil || context.deviceID == deviceID)
                    let sameRegion = activeHost != nil
                        && URL(string: server.url)?.host?.lowercased() == activeHost
                    if !preserveCurrent && sameRegion {
                        changed = true
                        continue
                    }
                }
            }
            updated.append(server)
        }
        if changed { try? saveServers(updated) }
    }
}
