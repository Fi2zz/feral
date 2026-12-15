import Foundation

nonisolated enum RemoteSessionPath {
    /// 原地替换当前会话；找不到时追加，保证新建的会话不丢。
    static func replacingCurrent(
        in path: [RemoteSession],
        currentID: String,
        with session: RemoteSession
    ) -> [RemoteSession] {
        guard let index = path.lastIndex(where: { $0.id == currentID }) else {
            return path + [session]
        }
        var updated = path
        updated[index] = session
        return updated
    }
}
