import Foundation

/// 当前电脑的解析：记住的 id 优先，找不到就退回第一台。
enum ComputerSelection {
    static func current(computers: [RemoteServer], id: String?) -> RemoteServer? {
        if let id, let match = computers.first(where: { $0.id == id }) {
            return match
        }
        return computers.first
    }
}
