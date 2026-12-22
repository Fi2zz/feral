import Foundation

actor KimiLive {
    private let server: RemoteServer
    private let auth: KimiAuthStore
    private let transport: any KimiTransport
    private let clientID: String
    private let responseTimeout: Duration

    private var continuation: AsyncThrowingStream<RemoteEvent, Error>.Continuation?
    private var receiveTask: Task<Void, Never>?
    private var router = KimiFrameRouter()
    private var focused: String?
    private var tasks: [String: KimiTaskDTO] = [:]
    private var outputs: [String: String] = [:]
    private var opened = false
    private var started = false
    private var openRequested = false
    private var lastFrameAt: Date?
    private var subscriptionAcknowledged = false
    private var lastError: String?
    private var subscribedAgentIDs: Set<String> = ["main"]
    private var skippedAgentIDs: Set<String> = []
    private var subscribeBatches: [String: SubscribeBatch] = [:]
    private var pending: [String: CheckedContinuation<Int, Error>] = [:]

    private struct SubscribeBatch {
        var mainOnly: Bool
        var addedAgents: Set<String>
    }

    init(
        server: RemoteServer,
        auth: KimiAuthStore = .shared,
        transport: any KimiTransport = URLSessionWebSocketTransport(),
        clientID: String = KimiDeviceIdentity.current,
        responseTimeout: Duration = .seconds(5)
    ) {
        self.server = server
        self.auth = auth
        self.transport = transport
        self.clientID = clientID
        self.responseTimeout = responseTimeout
    }

    nonisolated func events() -> AsyncThrowingStream<RemoteEvent, Error> {
        AsyncThrowingStream { continuation in
            continuation.onTermination = { _ in
                Task { await self.stop() }
            }
            Task { await self.start(continuation) }
        }
    }

    func focus(sessionID: String?) async {
        guard focused != sessionID else { return }
        let previous = focused
        focused = sessionID
        subscriptionAcknowledged = false
        router.focus(sessionID)
        tasks = [:]
        outputs = [:]
        subscribedAgentIDs = ["main"]
        skippedAgentIDs = []
        subscribeBatches = [:]

        if opened, let previous {
            try? await sendJSON([
                "type": "unsubscribe",
                "request_id": UUID().uuidString,
                "session_id": previous,
            ])
        }
        if sessionID != nil {
            await sendSubscribe(mainOnly: true, addedAgents: [])
        }
    }

    private func start(_ continuation: AsyncThrowingStream<RemoteEvent, Error>.Continuation) async {
        if started { await stop() }
        started = true
        self.continuation = continuation
        openRequested = true
        do {
            let url = try webSocketURL()
            try await openSocket(url: url)
            opened = true
            continuation.yield(.connected)
            if focused != nil {
                subscribedAgentIDs = ["main"]
                skippedAgentIDs = []
                await sendSubscribe(mainOnly: true, addedAgents: [])
            }
            receiveTask = Task { [weak self] in
                await self?.receiveLoop()
            }
        } catch {
            finish((error as? RemoteError) ?? RemoteError(error.localizedDescription))
        }
    }

    private func openSocket(url: URL) async throws {
        let token = try await tokenForConnection()
        do {
            try await transport.open(
                url: url, headers: ["Authorization": "Bearer \(token)"]
            )
        } catch {
            guard !server.isKimiDirect else {
                // 直连 token 是静态值，握手失败不重刷 OAuth；让上层走断线重连。
                throw RemoteError("Kimi 直连事件流连接失败。")
            }
            // 握手 401 在 URLSession 里拿不到状态码；刷新一次再试。
            let refreshed = try await auth.bearerToken(forceRefresh: true)
            try await transport.open(
                url: url, headers: ["Authorization": "Bearer \(refreshed)"]
            )
        }
    }

    private func tokenForConnection() async throws -> String {
        if server.isKimiDirect {
            guard !server.token.isEmpty else {
                throw RemoteError("隧道 token 无效或已轮换。", statusCode: 401)
            }
            return server.token
        }
        do {
            return try await auth.bearerToken()
        } catch {
            throw RemoteError("Kimi 登录已失效，请重新登录。", statusCode: 401)
        }
    }

    private func receiveLoop() async {
        do {
            for try await text in transport.frames() {
                if Task.isCancelled { return }
                await handle(text)
            }
            finish(RemoteError("Kimi 事件流已断开。"))
        } catch {
            finish((error as? RemoteError) ?? RemoteError(error.localizedDescription))
        }
    }

    private func handle(_ text: String) async {
        lastFrameAt = Date()
        guard let data = text.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let type = object["type"] as? String
        else { return }

        if type == "ping" {
            var pong: [String: Any] = ["type": "pong"]
            if let nonce = object["nonce"] { pong["nonce"] = nonce }
            try? await sendJSON(pong)
            return
        }
        if type == "response" {
            guard let requestID = object["request_id"] as? String else { return }
            let code = object["code"] as? Int ?? 0
            if let batch = subscribeBatches.removeValue(forKey: requestID) {
                handleSubscribeResponse(batch, code: code)
                return
            }
            resolvePending(requestID, code: code)
            return
        }
        if (type == "task.list" || type == "task" || type == "task.output"),
           KimiSubagentKey.mainAgentID(object["agent_id"] as? String) {
            updateTasks(type: type, object: object)
        }

        for event in router.handle(text) {
            continuation?.yield(event)
        }
        await subscribeDiscoveredAgents()
    }

    private func handleSubscribeResponse(_ batch: SubscribeBatch, code: Int) {
        if code == 0 {
            subscriptionAcknowledged = true
            return
        }
        if batch.mainOnly {
            subscriptionAcknowledged = false
            finish(RemoteError("Kimi 订阅失败（code \(code)）。"))
            return
        }
        subscribedAgentIDs.subtract(batch.addedAgents)
        skippedAgentIDs.formUnion(batch.addedAgents)
    }

    private func subscribeDiscoveredAgents() async {
        guard opened else { return }
        let discovered = router.drainDiscoveredAgentIDs()
        let fresh = discovered.subtracting(subscribedAgentIDs).subtracting(skippedAgentIDs)
        guard !fresh.isEmpty else { return }
        subscribedAgentIDs.formUnion(fresh)
        await sendSubscribe(mainOnly: false, addedAgents: fresh)
    }

    private func sendSubscribe(mainOnly: Bool, addedAgents: Set<String>) async {
        guard opened, let sessionID = focused else { return }
        let requestID = UUID().uuidString
        subscribeBatches[requestID] = SubscribeBatch(mainOnly: mainOnly, addedAgents: addedAgents)
        try? await sendJSON([
            "type": "subscribe",
            "request_id": requestID,
            "session_id": sessionID,
            "agent_ids": subscribedAgentIDs.sorted(),
        ])
    }

    func shells() -> [RemoteShell] {
        tasks.values.compactMap { $0.shell() }.filter { $0.status == "running" }
    }

    func jobs() -> [RemoteJob] {
        tasks.values
            .filter { $0.kind != "shell" && $0.status == "running" }
            .map { RemoteJob(
                id: $0.taskID,
                kind: $0.kind ?? "task",
                sessionID: focused ?? "",
                status: $0.status ?? ""
            ) }
    }

    func output(taskID: String) -> String {
        outputs[taskID] ?? ""
    }

    func stopTask(_ taskID: String) async throws {
        guard let focused else { return }
        let requestID = UUID().uuidString
        let code = try await request(
            requestID,
            sending: [
                "type": "task.stop",
                "request_id": requestID,
                "session_id": focused,
                "agent_id": "main",
                "task_id": taskID,
            ]
        )
        guard code == 0 else {
            throw RemoteError("停止任务失败（code \(code)）。")
        }
    }

    /// 发送一条带 request_id 的控制帧，等到对应的 `response` 才返回。
    private func request(_ requestID: String, sending message: [String: Any]) async throws -> Int {
        let timeoutDuration = responseTimeout
        let timeout = Task { [weak self] in
            try? await Task.sleep(for: timeoutDuration)
            await self?.failPending(requestID, error: RemoteError("操作超时，请重试。"))
        }
        defer { timeout.cancel() }
        return try await withCheckedThrowingContinuation { continuation in
            pending[requestID] = continuation
            Task {
                do {
                    try await self.sendJSON(message)
                } catch {
                    await self.failPending(requestID, error: error)
                }
            }
        }
    }

    private func resolvePending(_ requestID: String, code: Int) {
        guard let continuation = pending.removeValue(forKey: requestID) else { return }
        continuation.resume(returning: code)
    }

    private func failPending(_ requestID: String, error: any Error) {
        guard let continuation = pending.removeValue(forKey: requestID) else { return }
        continuation.resume(throwing: error)
    }

    private func failAllPending(_ error: any Error) {
        let continuations = pending.values
        pending = [:]
        for continuation in continuations {
            continuation.resume(throwing: error)
        }
    }

    private func updateTasks(type: String, object: [String: Any]) {
        switch type {
        case "task.list":
            tasks = [:]
            for raw in (object["tasks"] as? [[String: Any]]) ?? [] {
                if let task = decode(KimiTaskDTO.self, from: raw) {
                    tasks[task.taskID] = task
                }
            }
        case "task":
            let raw = object["task"] as? [String: Any] ?? object
            if let task = decode(KimiTaskDTO.self, from: raw) {
                tasks[task.taskID] = task
            }
        case "task.output":
            guard let taskID = object["task_id"] as? String,
                  let text = object["text"] as? String
            else { return }
            if (object["offset"] as? Int) == 0 { outputs[taskID] = "" }
            outputs[taskID, default: ""] += text
        default:
            break
        }
    }

    private func decode<T: Decodable>(_ type: T.Type, from object: Any) -> T? {
        guard let data = try? JSONSerialization.data(withJSONObject: object) else { return nil }
        return try? JSONDecoder().decode(T.self, from: data)
    }

    func statusSnapshot() -> KimiLiveStatus {
        KimiLiveStatus(
            openRequested: openRequested,
            lastFrameAt: lastFrameAt,
            subscriptionPending: !subscribeBatches.isEmpty,
            subscriptionAcknowledged: subscriptionAcknowledged,
            lastError: lastError
        )
    }

    func stop() async {
        receiveTask?.cancel()
        receiveTask = nil
        continuation?.finish()
        continuation = nil
        opened = false
        started = false
        openRequested = false
        subscriptionAcknowledged = false
        subscribeBatches = [:]
        tasks = [:]
        outputs = [:]
        failAllPending(RemoteError("Kimi 连接已关闭。"))
        await transport.close()
    }

    private func finish(_ error: any Error) {
        lastError = error.localizedDescription
        continuation?.finish(throwing: error)
        continuation = nil
        receiveTask = nil
        opened = false
        started = false
        openRequested = false
        subscriptionAcknowledged = false
        subscribeBatches = [:]
        tasks = [:]
        outputs = [:]
        failAllPending(error)
        Task { await transport.close() }
    }

    private func sendJSON(_ object: [String: Any]) async throws {
        let data = try JSONSerialization.data(withJSONObject: object)
        guard let text = String(data: data, encoding: .utf8) else { return }
        try await transport.send(text)
    }

    private func webSocketURL() throws -> URL {
        if server.isKimiDirect {
            return try directWebSocketURL()
        }
        guard let deviceID = server.deviceID, !deviceID.isEmpty else {
            throw RemoteError("这台 Kimi 设备缺少 device id，请重新添加。")
        }
        guard let base = URL(string: server.url),
              KimiRelay.isOfficial(base),
              var components = URLComponents(string: server.url)
        else {
            throw RemoteError("Kimi relay 地址无效。")
        }
        components.scheme = "wss"
        components.path = "/devices/\(deviceID)/api/v1/ws"
        components.queryItems = [URLQueryItem(name: "client_id", value: clientID)]
        guard let url = components.url else {
            throw RemoteError("Kimi relay 地址无效。")
        }
        return url
    }

    private func directWebSocketURL() throws -> URL {
        guard let origin = RemoteServer.normalizedOrigin(server.url),
              var components = URLComponents(string: origin)
        else {
            throw RemoteError("Kimi 直连地址无效。")
        }
        components.scheme = components.scheme == "https" ? "wss" : "ws"
        components.path = "/api/v1/ws"
        components.queryItems = [URLQueryItem(name: "client_id", value: clientID)]
        guard let url = components.url else {
            throw RemoteError("Kimi 直连地址无效。")
        }
        return url
    }
}
