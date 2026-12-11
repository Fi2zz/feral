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
                    RemoteSessionView(store: store, session: session)
                }
            }
        }
    }
}
