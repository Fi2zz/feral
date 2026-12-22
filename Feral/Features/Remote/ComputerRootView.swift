import SwiftUI

/// Computer 模式的导航栈：电脑会话列表 → 远程会话详情。
struct ComputerRootView: View {
    let store: RemoteMonitorStore?
    let isActive: Bool
    @Binding var showsCatchUp: Bool
    @Binding var path: [RemoteSession]
    let onRepair: () -> Void
    let onAddComputer: () -> Void

    var body: some View {
        NavigationStack(path: $path) {
            RemoteComputerRootView(
                store: store,
                isActive: isActive,
                showsCatchUp: $showsCatchUp,
                onOpenSession: { path.append($0) },
                onRepair: onRepair,
                onAddComputer: onAddComputer
            )
            .navigationDestination(for: RemoteSession.self) { session in
                if let store {
                    RemoteSessionView(
                        store: store,
                        session: session,
                        onRepair: onRepair,
                        onSessionCreated: { created in
                            path = RemoteSessionPath.replacingCurrent(
                                in: path, currentID: session.id, with: created
                            )
                        }
                    )
                }
            }
        }
        // 激活任务挂在导航栈上：推入会话页时列表根页会消失，
        // 挂在根页上会在返回时重新执行并触发重连。
        .task(id: RemoteComputerRootView.ActivationKey(
            active: isActive,
            serverID: store?.server.id
        )) {
            guard let store else { return }
            if isActive {
                await store.activate()
                await store.loadProjects()
            } else {
                await store.setVisible(false)
            }
        }
    }
}
