import Foundation

public protocol KimiTransport: Sendable {
    func open(url: URL, headers: [String: String]) async throws
    func frames() -> AsyncThrowingStream<String, Error>
    func send(_ text: String) async throws
    func close() async
}

public enum KimiWSError: Error, Equatable, Sendable, LocalizedError {
    case handshakeFailed(status: Int, message: String)
    case notOpen
    case receiveFailed(String)

    public var errorDescription: String? {
        switch self {
        case let .handshakeFailed(status, message):
            if status > 0 {
                return message.isEmpty ? "Kimi WebSocket 握手失败（HTTP \(status)）。" : "Kimi WebSocket 握手失败（HTTP \(status)）：\(message)"
            }
            return message.isEmpty ? "Kimi WebSocket 握手失败。" : "Kimi WebSocket 握手失败：\(message)"
        case .notOpen:
            return "Kimi WebSocket 还没有连接。"
        case let .receiveFailed(message):
            return message.isEmpty ? "Kimi WebSocket 接收数据失败。" : "Kimi WebSocket 接收失败：\(message)"
        }
    }
}

public typealias KimiWSTransport = KimiTransport
