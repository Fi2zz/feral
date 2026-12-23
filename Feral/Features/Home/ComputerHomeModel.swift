import Foundation
import Observation

/// Home 电脑模式的持久状态：电脑列表、当前选择、连接 store、状态快照和导航栈。
/// 切换 / 移除电脑时自动清空导航栈，调用方只关心列表本身。
@MainActor
@Observable
final class ComputerHomeModel {
    private static let currentComputerKey = "feral.remote.currentComputerID"

    private let serverStore: RemoteServerStore
    private let defaults: UserDefaults
    private(set) var computers: [RemoteServer] = []
    private(set) var currentComputerID: String?
    private(set) var store: RemoteMonitorStore?
    let statusStore: RemoteComputerStatusStore

    var path: [RemoteSession] = []

    init(
        serverStore: RemoteServerStore = RemoteServerStore(),
        defaults: UserDefaults = .standard,
        statusStore: RemoteComputerStatusStore? = nil
    ) {
        self.serverStore = serverStore
        self.defaults = defaults
        self.statusStore = statusStore ?? RemoteComputerStatusStore()
        self.currentComputerID = defaults.string(forKey: Self.currentComputerKey)
    }

    var currentComputer: RemoteServer? {
        ComputerSelection.current(computers: computers, id: currentComputerID)
    }

    /// 启动时读取列表并建立当前电脑的连接。
    func start() {
        load()
        prepareStore()
    }

    func select(_ server: RemoteServer) {
        load()
        if !computers.contains(where: { $0.id == server.id }) {
            // Keychain 刚写入或读取失败时仍保证选中项可见，避免 currentComputer 回退到旧首项。
            computers.append(server)
        }
        currentComputerID = server.id
        persistCurrentComputer()
        path = []
        prepareStore()
        refreshStatuses()
    }

    func add(_ server: RemoteServer) {
        load()
        select(server)
        refreshStatuses()
    }

    func remove(_ server: RemoteServer) {
        do {
            _ = try serverStore.remove(id: server.id)
        } catch {
            // 配对信息没删掉就留着缓存，免得电脑还在列表里、缓存却没了。
            return
        }
        RemoteCache(serverID: server.id).clear()
        load()
        path = []
        prepareStore()
        refreshStatuses()
    }

    /// 重新读取 Keychain 中的电脑列表并同步当前 store（设备管理改名/移除/停用/切换后调用）。
    func reloadComputers() {
        load()
        if !computers.contains(where: { $0.id == currentComputerID ?? "" }) {
            currentComputerID = computers.first?.id
            persistCurrentComputer()
        }
        prepareStore()
        refreshStatuses()
    }

    func refreshStatuses() {
        _Concurrency.Task {
            await statusStore.refresh(servers: computers)
        }
    }

    private func load() {
        do {
            computers = try serverStore.load()
            reconcileCurrentComputer()
        } catch {
            // 保留上一次的列表与选择；一次钥匙串读取失败不等于没有电脑。
        }
    }

    private func reconcileCurrentComputer() {
        if let currentComputerID, computers.contains(where: { $0.id == currentComputerID }) {
            return
        }
        currentComputerID = computers.first?.id
        persistCurrentComputer()
    }

    private func persistCurrentComputer() {
        if let currentComputerID {
            defaults.set(currentComputerID, forKey: Self.currentComputerKey)
        } else {
            defaults.removeObject(forKey: Self.currentComputerKey)
        }
    }

    private func prepareStore() {
        store = RemoteStoreLifecycle.replace(store, server: currentComputer)
    }
}
