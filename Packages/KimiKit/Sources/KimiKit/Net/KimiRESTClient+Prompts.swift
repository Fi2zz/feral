import Foundation

extension KimiRESTClient {
    private static var putPromptRouteTemplateKey: String {
        KimiHTTPClient.routeKey(method: "PUT", path: "/api/v1/sessions/{session_id}/prompts/{prompt_id}")
    }

    private static var queueAbortRouteTemplateKey: String {
        KimiHTTPClient.routeKey(method: "POST", path: "/api/v1/sessions/{session_id}/agents/{agent_id}/queue/{prompt_id}:abort")
    }

    // MARK: - Prompt 提交（PUT 2.10.1+ / legacy POST）

    public func prompt(_ request: KimiPromptSubmission) async throws -> KimiPromptReceipt {
        let scope = Self.splitSessionScope(request.sessionID, fallbackAgentID: request.agentID)
        let rootID = scope.sessionID
        let encSID = Self.encodePathSegment(rootID)

        let bodyAgentID: String?
        if let explicit = Self.nonBlank(request.agentID) {
            bodyAgentID = Self.pureAgentID(explicit)
        } else if request.sessionID.contains("::"), scope.agentID != "main" {
            bodyAgentID = scope.agentID
        } else {
            bodyAgentID = nil
        }

        let input = KimiPromptInput(
            text: request.text,
            images: request.images,
            files: request.files,
            skills: request.skills,
            agentID: bodyAgentID
        )

        let usePut: Bool
        switch request.submissionMode {
        case .post:
            usePut = false
        case .put:
            usePut = !putRouteUnavailableByFallback
        case .none:
            usePut = gates.canUsePutPrompt && !putRouteUnavailableByFallback
        }

        if usePut {
            let encPID = Self.encodePathSegment(request.promptID)
            let putPath = "/api/v1/sessions/\(encSID)/prompts/\(encPID)"
            var body = try Self.makePromptBody(
                request: request,
                input: input,
                delivery: request.delivery,
                legacyIncludePromptID: false
            )
            if let disabledTools = request.disabledTools {
                body["disabled_tools"] = disabledTools
            }
            if let metadata = request.metadata, !metadata.isEmpty {
                body["metadata"] = metadata.mapValues { $0.toAny() }
            }

            do {
                var receipt: KimiPromptReceipt = try await httpClient.envelope(
                    KimiPromptReceipt.self,
                    putPath,
                    method: "PUT",
                    body: Self.jsonData(body)
                )
                if receipt.promptID.isEmpty { receipt.promptID = request.promptID }
                return receipt
            } catch let error as KimiError where error.kind == .endpointUnavailable {
                // 仅「非信封 404/405 且非 relay 离线」判为路由不存在，记负缓存；超时/5xx/冲突绝不降级
                await httpClient.markRouteUnavailable(KimiHTTPClient.routeKey(method: "PUT", path: putPath))
                await httpClient.markRouteUnavailable(Self.putPromptRouteTemplateKey)
                putRouteUnavailableByFallback = true
                guard request.allowRouteFallback else { throw error }
                return try await performLegacyPrompt(
                    rootID: rootID,
                    request: request,
                    input: input
                )
            }
        }

        return try await performLegacyPrompt(rootID: rootID, request: request, input: input)
    }

    private func performLegacyPrompt(
        rootID: String,
        request: KimiPromptSubmission,
        input: KimiPromptInput
    ) async throws -> KimiPromptReceipt {
        let encSID = Self.encodePathSegment(rootID)
        let isSteer = request.delivery == "steer"
        let path = isSteer
            ? "/api/v1/sessions/\(encSID)/steer"
            : "/api/v1/sessions/\(encSID)/prompts"
        var body = try Self.makePromptBody(
            request: request,
            input: input,
            delivery: nil,
            legacyIncludePromptID: true
        )
        if let disabledTools = request.disabledTools {
            body["disabled_tools"] = disabledTools
        }
        if let metadata = request.metadata, !metadata.isEmpty {
            body["metadata"] = metadata.mapValues { $0.toAny() }
        }
        var receipt: KimiPromptReceipt = try await httpClient.envelope(
            KimiPromptReceipt.self,
            path,
            method: "POST",
            body: Self.jsonData(body)
        )
        if receipt.promptID.isEmpty { receipt.promptID = request.promptID }
        return receipt
    }

    private nonisolated static func makePromptBody(
        request: KimiPromptSubmission,
        input: KimiPromptInput,
        delivery: String?,
        legacyIncludePromptID: Bool
    ) throws -> [String: Any] {
        guard let raw = request.rawContentBlocksData else {
            return try KimiPromptBuilder.promptBody(
                promptID: request.promptID,
                input: input,
                delivery: delivery,
                includeSkillsAndAgent: true,
                legacyIncludePromptID: legacyIncludePromptID
            )
        }
        guard KimiPromptBuilder.isValidPromptID(request.promptID) else {
            throw KimiError(message: "prompt_id 格式不合法（需为 1–128 位字母、数字、下划线或短横线）")
        }
        if let delivery, !["queue", "steer"].contains(delivery) {
            throw KimiError(message: "delivery 仅支持 queue 或 steer")
        }
        let parsed: Any
        do {
            parsed = try JSONSerialization.jsonObject(with: raw, options: [])
        } catch {
            throw KimiError(
                code: nil,
                message: "outbox 消息 content 快照不是合法 JSON。",
                httpStatus: 0,
                kind: .invalidResponse
            )
        }
        guard let content = parsed as? [[String: Any]] else {
            throw KimiError(
                code: nil,
                message: "outbox 消息 content 快照不是 content 块数组。",
                httpStatus: 0,
                kind: .invalidResponse
            )
        }

        var body: [String: Any] = ["content": content]
        if let delivery { body["delivery"] = delivery }
        if !input.skills.isEmpty {
            body["skills"] = input.skills.map { ref -> [String: Any] in
                var item: [String: Any] = ["name": ref.name]
                if let path = ref.path { item["path"] = path }
                if let args = ref.args { item["args"] = args }
                return item
            }
        }
        if let rawAgent = input.agentID?.trimmingCharacters(in: .whitespacesAndNewlines), !rawAgent.isEmpty {
            let pureAgent: String
            if rawAgent.contains("::") {
                if let range = rawAgent.range(of: "::", options: .backwards) {
                    let tail = String(rawAgent[range.upperBound...])
                    pureAgent = tail.isEmpty ? "main" : tail
                } else {
                    pureAgent = rawAgent
                }
            } else {
                pureAgent = rawAgent
            }
            if !pureAgent.isEmpty { body["agent_id"] = pureAgent }
        }
        if legacyIncludePromptID { body["prompt_id"] = request.promptID }
        return body
    }

    // MARK: - 队列

    /// KAP 该接口固定返回 main 的 active/queued，非子代理队列（忽略 `agentID` 参数，始终请求会话主队列 `/prompts`）。
    public func queueInfo(
        sessionID: String,
        agentID: String = "main"
    ) async throws -> (active: KimiPromptItem?, queued: [KimiPromptItem]) {
        let rootID = Self.splitSessionScope(sessionID, fallbackAgentID: agentID).sessionID
        let payload: QueueListPayload = try await httpClient.envelope(
            QueueListPayload.self,
            "/api/v1/sessions/\(Self.encodePathSegment(rootID))/prompts"
        )
        return (payload.active, payload.queued)
    }

    public func queuedPrompts(
        sessionID: String,
        agentID: String = "main"
    ) async throws -> [KimiPromptItem] {
        try await queueInfo(sessionID: sessionID, agentID: agentID).queued
    }

    public func moveQueueItem(
        sessionID: String,
        agentID: String = "main",
        promptID: String,
        beforePromptID: String? = nil
    ) async throws {
        try requireGate(gates.canUseQueueFrames, minVersion: "2.10.1", feature: "队列重排")
        let scope = Self.splitSessionScope(sessionID, fallbackAgentID: agentID)
        var body: [String: Any] = [:]
        if let before = Self.nonBlank(beforePromptID) {
            body["before_prompt_id"] = before
        }
        let path = "/api/v1/sessions/\(Self.encodePathSegment(scope.sessionID))"
            + "/agents/\(Self.encodePathSegment(scope.agentID))/queue/\(Self.encodePathSegment(promptID)):move"
        try await httpClient.send(path, method: "POST", body: Self.jsonData(body))
    }

    public func steerQueuedPrompts(
        sessionID: String,
        promptIDs: [String],
        ignoreMissing: Bool = true
    ) async throws {
        guard !promptIDs.isEmpty else { return }
        try requireGate(gates.canUseQueueFrames, minVersion: "2.10.1", feature: "队列插话")
        let rootID = Self.splitSessionScope(sessionID).sessionID
        do {
            try await httpClient.send(
                "/api/v1/sessions/\(Self.encodePathSegment(rootID))/prompts:steer",
                method: "POST",
                body: Self.jsonData(["prompt_ids": promptIDs])
            )
        } catch let error as KimiError where ignoreMissing && error.code == 40402 {
            return
        }
    }

    public func abortQueueItem(
        sessionID: String,
        agentID: String = "main",
        promptID: String
    ) async throws {
        let scope = Self.splitSessionScope(sessionID, fallbackAgentID: agentID)
        let encSID = Self.encodePathSegment(scope.sessionID)
        let encAID = Self.encodePathSegment(scope.agentID)
        let encPID = Self.encodePathSegment(promptID)

        if gates.canUseQueueFrames, !(await httpClient.isRouteUnavailable(Self.queueAbortRouteTemplateKey)) {
            let queuePath = "/api/v1/sessions/\(encSID)/agents/\(encAID)/queue/\(encPID):abort"
            do {
                try await httpClient.send(queuePath, method: "POST", body: Self.emptyBodyData)
                return
            } catch let error as KimiError {
                if error.code == 40402 { return }
                guard error.kind == .endpointUnavailable else { throw error }
                await httpClient.markRouteUnavailable(Self.queueAbortRouteTemplateKey)
            }
        }

        do {
            try await httpClient.send(
                "/api/v1/sessions/\(encSID)/prompts/\(encPID):abort",
                method: "POST",
                body: Self.emptyBodyData
            )
        } catch let error as KimiError where error.code == 40402 {
            return
        }
    }

    public func abortPrompt(
        sessionID: String,
        promptID: String,
        ignoreMissing: Bool = true
    ) async throws {
        let rootID = Self.splitSessionScope(sessionID).sessionID
        do {
            try await httpClient.send(
                "/api/v1/sessions/\(Self.encodePathSegment(rootID))/prompts/\(Self.encodePathSegment(promptID)):abort",
                method: "POST",
                body: Self.emptyBodyData
            )
        } catch let error as KimiError where ignoreMissing && error.code == 40402 {
            return
        }
    }

    // MARK: - 会话动作

    @discardableResult
    public func cancelSession(
        sessionID: String,
        agentID: String? = nil,
        includeBackground: Bool = false
    ) async throws -> Bool {
        let scope = Self.splitSessionScope(sessionID, fallbackAgentID: agentID)
        var body: [String: Any] = [:]
        // splitSessionScope 对无 scope 的 "s1" 返回 agentID="main"；只有非 main 才写 agent_id
        if scope.agentID != "main", !scope.agentID.isEmpty {
            body["agent_id"] = scope.agentID
        }
        if includeBackground { body["include_background"] = true }

        let payload: CancelPayload = try await httpClient.envelope(
            CancelPayload.self,
            "/api/v1/sessions/\(Self.encodePathSegment(scope.sessionID)):cancel",
            method: "POST",
            body: Self.jsonData(body)
        )
        return payload.cancelled
    }

    public func continueSession(sessionID: String) async throws {
        try requireGate(gates.canUseContinue, minVersion: "2.8.0", feature: "会话续跑 :continue")
        let rootID = Self.splitSessionScope(sessionID).sessionID
        let _: KimiEmptyResponse = try await httpClient.envelope(
            KimiEmptyResponse.self,
            "/api/v1/sessions/\(Self.encodePathSegment(rootID)):continue",
            method: "POST",
            body: Self.emptyBodyData
        )
    }

    public func compactSession(
        sessionID: String,
        instruction: String? = nil,
        promptID: String? = nil
    ) async throws -> (acceptedAs: String?, promptID: String) {
        let rootID = Self.splitSessionScope(sessionID).sessionID
        let effectivePID: String
        if let promptID, KimiPromptBuilder.isValidPromptID(promptID) {
            effectivePID = promptID
        } else {
            effectivePID = UUID().uuidString.replacingOccurrences(of: "-", with: "")
        }

        var body: [String: Any] = ["prompt_id": effectivePID]
        if let instruction = Self.nonBlank(instruction) {
            body["instruction"] = instruction
        }

        let payload: CompactPayload = try await httpClient.envelope(
            CompactPayload.self,
            "/api/v1/sessions/\(Self.encodePathSegment(rootID)):compact",
            method: "POST",
            body: Self.jsonData(body)
        )
        let responsePID = Self.nonBlank(payload.promptID) ?? effectivePID
        return (payload.acceptedAs, responsePID)
    }

    public func undo(
        sessionID: String,
        turnID: String,
        agentID: String? = nil
    ) async throws -> [String] {
        let scope = Self.splitSessionScope(sessionID, fallbackAgentID: agentID)
        var body: [String: Any] = ["turn_id": turnID]
        if scope.agentID != "main", !scope.agentID.isEmpty {
            body["agent_id"] = scope.agentID
        }
        let payload: UndoPayload = try await httpClient.envelope(
            UndoPayload.self,
            "/api/v1/sessions/\(Self.encodePathSegment(scope.sessionID)):undo",
            method: "POST",
            body: Self.jsonData(body)
        )
        return payload.removedTurnIDs
    }

    public func btw(sessionID: String) async throws -> String {
        let rootID = Self.splitSessionScope(sessionID).sessionID
        let payload: BtwPayload = try await httpClient.envelope(
            BtwPayload.self,
            "/api/v1/sessions/\(Self.encodePathSegment(rootID)):btw",
            method: "POST",
            body: Self.emptyBodyData
        )
        return payload.agentID
    }

    public func closeAgent(sessionID: String, agentID: String) async throws {
        try requireGate(gates.canUseAgentClose, minVersion: "2.8.0", feature: "关闭子代理")
        let scope = Self.splitSessionScope(sessionID, fallbackAgentID: agentID)
        let path = "/api/v1/sessions/\(Self.encodePathSegment(scope.sessionID))"
            + "/agents/\(Self.encodePathSegment(scope.agentID)):close"
        do {
            let _: KimiEmptyResponse = try await httpClient.envelope(
                KimiEmptyResponse.self,
                path,
                method: "POST",
                body: Self.emptyBodyData
            )
        } catch let error as KimiError where error.code == 40939 || error.code == 40401 {
            // 40939 AGENT_NOT_CLOSABLE / 40401 不存在（已关闭）视为幂等成功
            return
        }
    }

    public func takeoverSession(sessionID: String) async throws {
        let rootID = Self.splitSessionScope(sessionID).sessionID
        let _: KimiEmptyResponse = try await httpClient.envelope(
            KimiEmptyResponse.self,
            "/api/v1/sessions/\(Self.encodePathSegment(rootID)):takeover",
            method: "POST",
            body: Self.emptyBodyData
        )
    }

    public func waitSession(
        sessionID: String,
        timeoutMs: Int = 12000
    ) async throws -> KimiWaitResult {
        let canWait = gates.canUseSessionWait || (gates.serverVersion?.atLeast(2, 7) ?? false)
        try requireGate(canWait, minVersion: "2.7.0", feature: "会话等待 :wait")
        let clampedTimeout = min(15_000, max(10_000, timeoutMs))
        let rootID = Self.splitSessionScope(sessionID).sessionID
        return try await httpClient.envelope(
            KimiWaitResult.self,
            "/api/v1/sessions/\(Self.encodePathSegment(rootID)):wait",
            method: "POST",
            body: Self.jsonData(["timeout_ms": clampedTimeout]),
            timeout: TimeInterval(clampedTimeout) / 1000.0 + 10
        )
    }

    public func predictPrompt(
        sessionID: String,
        predictionID: String,
        expectedTurnID: Int
    ) async throws -> String? {
        // flag 未开启直接返回 nil，不发 HTTP
        guard gates.canPredictPrompt else { return nil }
        let rootID = Self.splitSessionScope(sessionID).sessionID
        let payload: PredictionPayload = try await httpClient.envelope(
            PredictionPayload.self,
            "/api/v1/sessions/\(Self.encodePathSegment(rootID)):predict-prompt",
            method: "POST",
            body: Self.jsonData([
                "prediction_id": predictionID,
                "expected_turn_id": max(0, expectedTurnID),
            ]),
            timeout: 25
        )
        return payload.prediction
    }

    public func cancelPromptPrediction(
        sessionID: String,
        predictionID: String,
        reason: String? = nil
    ) async throws {
        let rootID = Self.splitSessionScope(sessionID).sessionID
        var body: [String: Any] = ["prediction_id": predictionID]
        if let reason = Self.nonBlank(reason) { body["reason"] = reason }
        let _: KimiEmptyResponse = try await httpClient.envelope(
            KimiEmptyResponse.self,
            "/api/v1/sessions/\(Self.encodePathSegment(rootID)):cancel-prompt-prediction",
            method: "POST",
            body: Self.jsonData(body),
            timeout: 10
        )
    }

    // MARK: - Context 与 warnings

    public func contextSummary(
        sessionID: String,
        agentID: String? = nil
    ) async throws -> KimiContextSummary {
        try requireGate(gates.canUseContextSummary, minVersion: "2.8.0", feature: "上下文摘要")
        let scope = Self.splitSessionScope(sessionID, fallbackAgentID: agentID)
        var queryItems: [URLQueryItem] = []
        if agentID != nil || scope.agentID != "main" {
            queryItems.append(URLQueryItem(name: "agent_id", value: scope.agentID))
        }
        return try await httpClient.envelope(
            KimiContextSummary.self,
            "/api/v1/sessions/\(Self.encodePathSegment(scope.sessionID))/context/summary",
            query: queryItems
        )
    }

    public func contextItems(
        sessionID: String,
        agentID: String? = nil,
        roles: [String]? = nil,
        offset: Int = 0,
        limit: Int = 50
    ) async throws -> KimiContextItemsPage {
        try requireGate(gates.canUseContextSummary, minVersion: "2.8.0", feature: "上下文明细")
        let scope = Self.splitSessionScope(sessionID, fallbackAgentID: agentID)
        var queryItems: [URLQueryItem] = []
        if agentID != nil || scope.agentID != "main" {
            queryItems.append(URLQueryItem(name: "agent_id", value: scope.agentID))
        }
        if let roles {
            for role in roles where !role.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                queryItems.append(URLQueryItem(name: "role", value: role))
            }
        }
        queryItems.append(URLQueryItem(name: "offset", value: String(max(0, offset))))
        queryItems.append(URLQueryItem(name: "limit", value: String(min(500, max(1, limit)))))

        return try await httpClient.envelope(
            KimiContextItemsPage.self,
            "/api/v1/sessions/\(Self.encodePathSegment(scope.sessionID))/context/items",
            query: queryItems
        )
    }

    public func contextItemDetail(
        sessionID: String,
        itemID: String,
        agentID: String? = nil
    ) async throws -> KimiContextItemDetail {
        try requireGate(gates.canUseContextSummary, minVersion: "2.8.0", feature: "上下文条目详情")
        let scope = Self.splitSessionScope(sessionID, fallbackAgentID: agentID)
        var queryItems: [URLQueryItem] = []
        if agentID != nil || scope.agentID != "main" {
            queryItems.append(URLQueryItem(name: "agent_id", value: scope.agentID))
        }
        let path = "/api/v1/sessions/\(Self.encodePathSegment(scope.sessionID))"
            + "/context/items/\(Self.encodePathSegment(itemID))"
        return try await httpClient.envelope(KimiContextItemDetail.self, path, query: queryItems)
    }

    public func warnings(sessionID: String) async throws -> [KimiSessionWarning] {
        let rootID = Self.splitSessionScope(sessionID).sessionID
        let payload: WarningsPayload = try await httpClient.envelope(
            WarningsPayload.self,
            "/api/v1/sessions/\(Self.encodePathSegment(rootID))/warnings"
        )
        return payload.warnings
    }
}

private struct QueueListPayload: Decodable {
    var active: KimiPromptItem?
    var queued: [KimiPromptItem]
    private enum CodingKeys: String, CodingKey {
        case active, queued
    }
    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.active = (try? c.decodeIfPresent(KimiPromptItem.self, forKey: .active)) ?? nil
        self.queued = c.decodeLossyArray(KimiPromptItem.self, forKey: .queued)
    }
}

private struct CancelPayload: Decodable {
    var cancelled: Bool
    private enum CodingKeys: String, CodingKey { case cancelled }
    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.cancelled = c.decodeLenientBool(forKey: .cancelled) ?? false
    }
}

private struct CompactPayload: Decodable {
    var acceptedAs: String?
    var promptID: String?
    private enum CodingKeys: String, CodingKey {
        case acceptedAs = "accepted_as"
        case promptID = "prompt_id"
    }
    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.acceptedAs = c.decodeStrictString(forKey: .acceptedAs)
        self.promptID = c.decodeStrictString(forKey: .promptID)
    }
}

private struct UndoPayload: Decodable {
    var removedTurnIDs: [String]
    private enum CodingKeys: String, CodingKey { case removedTurnIDs = "removed_turn_ids" }
    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.removedTurnIDs = c.decodeLenientStringArray(forKey: .removedTurnIDs) ?? []
    }
}

private struct BtwPayload: Decodable {
    var agentID: String
    private enum CodingKeys: String, CodingKey { case agentID = "agent_id" }
    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.agentID = c.decodeStrictString(forKey: .agentID) ?? ""
    }
}

private struct PredictionPayload: Decodable {
    var prediction: String?
    private enum CodingKeys: String, CodingKey { case prediction }
    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.prediction = c.decodeStrictString(forKey: .prediction)
    }
}

private struct WarningsPayload: Decodable {
    var warnings: [KimiSessionWarning]
    private enum CodingKeys: String, CodingKey { case warnings }
    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.warnings = c.decodeLossyArray(KimiSessionWarning.self, forKey: .warnings)
    }
}
