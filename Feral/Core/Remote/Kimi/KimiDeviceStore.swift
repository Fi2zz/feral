import Foundation
import Observation

nonisolated protocol KimiDeviceLoading: Sendable {
    func devices() async throws -> KimiDeviceList
}

extension KimiDeviceClient: KimiDeviceLoading {}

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
        renameDevice: @escaping (String, String) async throws -> Void = { id, alias in
            try await KimiDeviceClient().rename(id: id, alias: alias)
        },
        deleteDevice: @escaping (String) async throws -> Void = { id in
            try await KimiDeviceClient().delete(id: id)
        },
        deactivateDevice: @escaping (String) async throws -> Void = { id in
            try await KimiDeviceClient().deactivate(id: id)
        }
    ) {
        self.client = client
        self.loadServers = loadServers
        self.saveServers = saveServers
        self.renameDeviceAction = renameDevice
        self.deleteDeviceAction = deleteDevice
        self.deactivateDeviceAction = deactivateDevice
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
        guard KimiDeviceAdminPolicy.canRemove(deviceID: deviceID, currentDeviceID: currentDeviceID) else {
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
        guard KimiDeviceAdminPolicy.canRemove(deviceID: deviceID, currentDeviceID: currentDeviceID) else {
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

    /// relay 设备列表是权威来源：改名跟着更新，被移除的设备从钥匙串里清掉。
    private func syncSavedServers() {
        let saved = loadServers()
        guard !saved.isEmpty else { return }
        let aliases = Dictionary(
            devices.map { ($0.deviceID, $0.alias) },
            uniquingKeysWith: { _, last in last }
        )
        var updated: [RemoteServer] = []
        var changed = false
        for var server in saved {
            if server.provider == .kimiCode, let deviceID = server.deviceID {
                guard let alias = aliases[deviceID] else {
                    changed = true
                    continue
                }
                if server.name != alias {
                    server.name = alias
                    changed = true
                }
            }
            updated.append(server)
        }
        if changed { try? saveServers(updated) }
    }
}
