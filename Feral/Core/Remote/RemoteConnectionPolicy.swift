import Foundation

/// 远程连接只在 Computer 模式可见且 App 在前台时建立。
enum RemoteConnectionPolicy {
    static func isVisible(mode: HomeMode, sceneActive: Bool) -> Bool {
        mode == .computer && sceneActive
    }
}
