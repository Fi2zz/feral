import Foundation
#if os(macOS)
import CryptoKit
import Darwin

/// 测试专用本地 loopback HTTP / WebSocket 服务器（只绑定 127.0.0.1 临时端口，零外网请求）。
final class LoopbackTCPServer: @unchecked Sendable {
    struct ReceivedRequest: Sendable {
        var method: String
        var target: String
        var path: String
        var headers: [String: String]
        var body: Data

        var queryItems: [URLQueryItem] {
            URLComponents(string: "http://127.0.0.1" + target)?.queryItems ?? []
        }
    }

    struct HTTPReply: Sendable {
        var status: Int = 200
        var reason: String = "OK"
        var headers: [(String, String)] = [("Content-Type", "application/json")]
        var body: Data = Data()

        static func json(_ raw: String, status: Int = 200) -> HTTPReply {
            HTTPReply(status: status, body: Data(raw.utf8))
        }
    }

    final class Connection: @unchecked Sendable {
        private let fd: Int32
        private let writeLock = NSLock()
        private let closedFlag = NSLock()
        private var closedStorage = false

        init(fd: Int32) {
            self.fd = fd
        }

        var isClosed: Bool {
            closedFlag.lock()
            defer { closedFlag.unlock() }
            return closedStorage
        }

        func markClosed() {
            closedFlag.lock()
            closedStorage = true
            closedFlag.unlock()
        }

        @discardableResult
        func write(_ data: Data) -> Bool {
            if isClosed { return false }
            writeLock.lock()
            defer { writeLock.unlock() }
            return data.withUnsafeBytes { rawBuffer -> Bool in
                guard let base = rawBuffer.baseAddress else { return true }
                var offset = 0
                while offset < rawBuffer.count {
                    let written = Darwin.write(fd, base.advanced(by: offset), rawBuffer.count - offset)
                    if written <= 0 {
                        if written < 0, errno == EINTR { continue }
                        return false
                    }
                    offset += written
                }
                return true
            }
        }

        func sendHTTP(_ reply: HTTPReply) {
            var head = "HTTP/1.1 \(reply.status) \(reply.reason)\r\n"
            var hasContentLength = false
            var hasConnection = false
            for (name, value) in reply.headers {
                if name.lowercased() == "content-length" { hasContentLength = true }
                if name.lowercased() == "connection" { hasConnection = true }
                head += "\(name): \(value)\r\n"
            }
            if !hasContentLength { head += "Content-Length: \(reply.body.count)\r\n" }
            if !hasConnection { head += "Connection: close\r\n" }
            head += "\r\n"
            var bytes = Data(head.utf8)
            bytes.append(reply.body)
            _ = write(bytes)
        }

        func acceptWebSocket(key: String) {
            let digest = Insecure.SHA1.hash(data: Data((key + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11").utf8))
            let accept = Data(digest).base64EncodedString()
            let head = "HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: \(accept)\r\n\r\n"
            _ = write(Data(head.utf8))
        }

        /// 返回 (opcode, payload)；遇到对端关闭或 EOF 返回 nil。
        func readWebSocketFrame() -> (opcode: UInt8, payload: Data)? {
            guard let header = readExact(2) else { return nil }
            let b0 = header[0]
            let b1 = header[1]
            let opcode = b0 & 0x0F
            let masked = (b1 & 0x80) != 0
            var length = Int(b1 & 0x7F)
            if length == 126 {
                guard let ext = readExact(2) else { return nil }
                length = Int(UInt16(ext[0]) << 8 | UInt16(ext[1]))
            } else if length == 127 {
                guard let ext = readExact(8) else { return nil }
                var value: UInt64 = 0
                for byte in ext { value = (value << 8) | UInt64(byte) }
                length = Int(value)
            }
            var mask = Data()
            if masked {
                guard let m = readExact(4) else { return nil }
                mask = m
            }
            let payload = length > 0 ? (readExact(length) ?? Data()) : Data()
            guard payload.count == length else { return nil }
            if masked {
                var unmasked = Data(payload)
                for i in 0..<length {
                    unmasked[i] = payload[i] ^ mask[i % 4]
                }
                return (opcode, unmasked)
            }
            return (opcode, payload)
        }

        func sendWebSocketFrame(opcode: UInt8, payload: Data) {
            var frame = Data([0x80 | (opcode & 0x0F)])
            if payload.count < 126 {
                frame.append(UInt8(payload.count))
            } else if payload.count <= Int(UInt16.max) {
                frame.append(126)
                let len = UInt16(payload.count).bigEndian
                withUnsafeBytes(of: len) { frame.append(contentsOf: $0) }
            } else {
                frame.append(127)
                let len = UInt64(payload.count).bigEndian
                withUnsafeBytes(of: len) { frame.append(contentsOf: $0) }
            }
            frame.append(payload)
            _ = write(frame)
        }

        func sendText(_ text: String) {
            sendWebSocketFrame(opcode: 0x1, payload: Data(text.utf8))
        }

        private func readExact(_ count: Int) -> Data? {
            var result = Data()
            result.reserveCapacity(count)
            var chunk = [UInt8](repeating: 0, count: min(max(count, 1), 65536))
            while result.count < count {
                if isClosed { return nil }
                let toRead = min(chunk.count, count - result.count)
                let n = Darwin.read(fd, &chunk, toRead)
                if n < 0, errno == EINTR { continue }
                guard n > 0 else { return nil }
                result.append(contentsOf: chunk[0..<n])
            }
            return result
        }
    }

    private final class State: @unchecked Sendable {
        let lock = NSLock()
        var listenFD: Int32 = -1
        var clientFDs: Set<Int32> = []
        var stopped = false
    }

    private let state = State()
    private let thread: Thread
    let port: UInt16

    var httpBase: String { "http://127.0.0.1:\(port)" }
    var wsBase: String { "ws://127.0.0.1:\(port)" }

    /// handler 在独立连接线程执行；HTTP 请求默认在 handler 返回后关闭连接，WS 升级由 handler 自行循环。
    init(handler: @escaping @Sendable (ReceivedRequest, Connection) -> Void) throws {
        let s = socket(AF_INET, SOCK_STREAM, 0)
        guard s >= 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
        var yes: Int32 = 1
        setsockopt(s, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
        setsockopt(s, SOL_SOCKET, SO_NOSIGPIPE, &yes, socklen_t(MemoryLayout<Int32>.size))

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = 0
        addr.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))

        let bound = withUnsafePointer(to: &addr) { ptr -> Int32 in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(s, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bound == 0, listen(s, 32) == 0 else {
            let code = errno
            close(s)
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(code))
        }
        var boundAddr = sockaddr_in()
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        withUnsafeMutablePointer(to: &boundAddr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                _ = getsockname(s, $0, &length)
            }
        }
        self.port = UInt16(bigEndian: boundAddr.sin_port)
        self.thread = Thread { [state] in
            LoopbackTCPServer.acceptLoop(listenFD: s, state: state, handler: handler)
        }
        state.listenFD = s
        self.thread.start()
    }

    private static func acceptLoop(
        listenFD: Int32,
        state: State,
        handler: @escaping @Sendable (ReceivedRequest, Connection) -> Void
    ) {
        while true {
            let client = accept(listenFD, nil, nil)
            if client < 0 {
                if errno == EINTR { continue }
                return
            }
            var yes: Int32 = 1
            setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &yes, socklen_t(MemoryLayout<Int32>.size))
            var timeout = timeval(tv_sec: 5, tv_usec: 0)
            setsockopt(client, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))

            state.lock.lock()
            if state.stopped {
                state.lock.unlock()
                close(client)
                return
            }
            state.clientFDs.insert(client)
            state.lock.unlock()

            Thread.detachNewThread {
                let connection = Connection(fd: client)
                defer {
                    connection.markClosed()
                    close(client)
                    state.lock.lock()
                    state.clientFDs.remove(client)
                    state.lock.unlock()
                }
                if let request = readRequest(fd: client) {
                    handler(request, connection)
                }
            }
        }
    }

    private static func readRequest(fd: Int32) -> ReceivedRequest? {
        var buffer = Data()
        var chunk = [UInt8](repeating: 0, count: 8192)
        let delimiter = Data("\r\n\r\n".utf8)
        while buffer.range(of: delimiter) == nil {
            if buffer.count > 256 * 1024 { return nil }
            let n = Darwin.read(fd, &chunk, chunk.count)
            if n < 0, errno == EINTR { continue }
            guard n > 0 else { return nil }
            buffer.append(contentsOf: chunk[0..<n])
        }
        guard let headRange = buffer.range(of: delimiter) else { return nil }
        let headData = buffer.subdata(in: 0..<headRange.lowerBound)
        var remaining = buffer.subdata(in: headRange.upperBound..<buffer.count)
        guard let headText = String(data: headData, encoding: .utf8) else { return nil }
        let lines = headText.components(separatedBy: "\r\n")
        guard let requestLine = lines.first else { return nil }
        let parts = requestLine.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: false)
        guard parts.count >= 2 else { return nil }
        let method = String(parts[0])
        let target = String(parts[1])
        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let name = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            if let existing = headers[name] {
                headers[name] = existing + ", " + value
            } else {
                headers[name] = value
            }
        }

        let contentLength = headers["content-length"].flatMap(Int.init) ?? 0
        while remaining.count < contentLength {
            let n = Darwin.read(fd, &chunk, chunk.count)
            if n < 0, errno == EINTR { continue }
            guard n > 0 else { break }
            remaining.append(contentsOf: chunk[0..<n])
        }
        if remaining.count > contentLength, contentLength >= 0 {
            remaining = remaining.subdata(in: 0..<contentLength)
        }

        let path = target.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? target
        return ReceivedRequest(method: method, target: target, path: path, headers: headers, body: remaining)
    }

    func stop() {
        state.lock.lock()
        if state.stopped {
            state.lock.unlock()
            return
        }
        state.stopped = true
        let listenFD = state.listenFD
        state.listenFD = -1
        let clients = Array(state.clientFDs)
        state.clientFDs.removeAll()
        state.lock.unlock()

        for fd in clients {
            shutdown(fd, SHUT_RDWR)
            close(fd)
        }
        if listenFD >= 0 {
            // macOS 对监听 socket 的 shutdown 返回 ENOTCONN 且跨线程 close 不一定唤醒阻塞中的 accept；
            // 先 dummy connect 唤醒 accept（acceptLoop 见到 state.stopped 会直接退出不再碰 listenFD），再 close。
            let wakeFD = socket(AF_INET, SOCK_STREAM, 0)
            if wakeFD >= 0 {
                var addr = sockaddr_in()
                addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
                addr.sin_family = sa_family_t(AF_INET)
                addr.sin_port = self.port.bigEndian
                addr.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))
                withUnsafePointer(to: &addr) { ptr in
                    ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                        _ = connect(wakeFD, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                    }
                }
                close(wakeFD)
            }
            close(listenFD)
        }
    }

    deinit {
        stop()
    }
}
#endif
