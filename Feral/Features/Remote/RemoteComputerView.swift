import SwiftUI

/// Computer 根页：远程会话列表。顶栏、搜索、电脑级菜单由 HomeView 统一绘制。
struct RemoteComputerRootView: View {
    /// 激活任务的身份：可见性 + 当前 store 的电脑。
    /// 只 key `isActive` 时，切电脑或从零台电脑变成有电脑都不会重新触发连接。
    struct ActivationKey: Hashable {
        let active: Bool
        let serverID: String?
    }

    let store: RemoteMonitorStore?
    let isActive: Bool
    @Binding var showsCatchUp: Bool
    let onOpenSession: (RemoteSession) -> Void
    let onRepair: () -> Void
    let onAddComputer: () -> Void

    var body: some View {
        Group {
            if let store {
                RemoteSessionListView(
                    store: store,
                    onOpenSession: onOpenSession,
                    onRepair: onRepair,
                    showsCatchUp: $showsCatchUp
                )
            } else {
                ContentUnavailableView {
                    Label("还没有电脑", systemImage: "desktopcomputer")
                } description: {
                    Text("在设置里添加一台电脑，支持 OpenCode 或 Kimi Code。")
                } actions: {
                    Button("添加电脑") { onAddComputer() }
                }
            }
        }
        .toolbar(.hidden, for: .navigationBar)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("remote.home")
        .accessibilityHidden(!isActive)
        .background(FeralTheme.chatBackground)
        .task(id: ActivationKey(active: isActive, serverID: store?.server.id)) {
            guard let store else { return }
            if isActive {
                await store.retry()
                await store.loadProjects()
            } else {
                await store.setVisible(false)
            }
        }
    }
}
