import Foundation
import Observation

/// 抽屉 / 设置里的电脑状态快照：打开抽屉或设置时探测，不常驻轮询。
@MainActor
@Observable
final class RemoteComputerStatusStore {
    struct Status: Equatable {
        var isOnline: Bool
        var runningCount: Int
        var sessions: [RemoteSession]
        var runningSessions: [RemoteSession]
        var sessionError: String?
        var checkedAt: Date
    }

    private(set) var statuses: [String: Status] = [:]
    private let api: (any RemoteAPI)?
    private var generation = 0

    init(api: (any RemoteAPI)? = nil) {
        self.api = api
    }

    func refresh(servers: [RemoteServer]) async {
        generation += 1
        let current = generation
        var next: [String: Status] = [:]
        let override = api

        await withTaskGroup(of: (String, Status).self) { group in
            for server in servers {
                group.addTask {
                    let api = override ?? RemoteAPIFactory.make(for: server)
                    for address in server.candidateURLs {
                        guard (try? await api.info(server: server, url: address)) != nil else {
                            continue
                        }
                        let chosen = server.choosing(address)
                        let ids = (try? await api.activeSessionIDs(server: chosen)) ?? []
                        let loaded = try? await api.sessions(server: chosen)
                        let sessions = loaded ?? []
                        let running = sessions
                            .filter { ids.contains($0.id) }
                            .sorted { $0.updatedAt > $1.updatedAt }
                        return (server.id, Status(
                            isOnline: true,
                            runningCount: ids.count,
                            sessions: sessions,
                            runningSessions: running,
                            sessionError: loaded == nil ? "读取会话失败" : nil,
                            checkedAt: Date()
                        ))
                    }
                    return (server.id, Status(
                        isOnline: false,
                        runningCount: 0,
                        sessions: [],
                        runningSessions: [],
                        sessionError: nil,
                        checkedAt: Date()
                    ))
                }
            }
            for await (id, status) in group {
                next[id] = status
            }
        }

        guard current == generation else { return }
        statuses = next
    }
}
