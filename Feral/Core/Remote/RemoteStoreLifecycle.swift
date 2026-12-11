import Foundation

/// 当前电脑切换时维护 `RemoteMonitorStore`：同一台电脑复用，换电脑先断开旧的。
@MainActor
enum RemoteStoreLifecycle {
    static func replace(
        _ current: RemoteMonitorStore?,
        server: RemoteServer?
    ) -> RemoteMonitorStore? {
        replace(current, server: server) { RemoteMonitorStore(server: $0) }
    }

    static func replace(
        _ current: RemoteMonitorStore?,
        server: RemoteServer?,
        make: (RemoteServer) -> RemoteMonitorStore
    ) -> RemoteMonitorStore? {
        if let current, current.server.id == server?.id {
            return current
        }
        current?.disconnect()
        guard let server else { return nil }
        return make(server)
    }
}
