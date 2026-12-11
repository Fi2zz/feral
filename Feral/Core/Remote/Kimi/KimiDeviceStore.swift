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
    private(set) var devices: [KimiDevice] = []
    private(set) var phase: Phase = .idle

    var hasOnlineDevice: Bool { devices.contains(where: \.isOnline) }

    init(
        client: any KimiDeviceLoading = KimiDeviceClient(),
        loadServers: @escaping () -> [RemoteServer] = {
            (try? RemoteServerStore().load()) ?? []
        },
        saveServers: @escaping ([RemoteServer]) throws -> Void = {
            try RemoteServerStore().save($0)
        }
    ) {
        self.client = client
        self.loadServers = loadServers
        self.saveServers = saveServers
    }

    func load() async {
        phase = .loading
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
