import Foundation

extension KimiRESTClient {
    public func interactions(sessionID: String) async throws -> [KimiInteraction] {
        let rootID = Self.splitSessionScope(sessionID).sessionID
        let page: InteractionListPayload = try await httpClient.envelope(
            InteractionListPayload.self,
            "/api/v1/sessions/\(Self.encodePathSegment(rootID))/interactions"
        )
        return page.items
    }

    /// 回复审批：自动补 `kind: "approval"`（若 body 未给）；URL path 始终用根 sessionID。
    public func replyApproval(
        sessionID: String,
        interactionID: String,
        body: [String: Any]
    ) async throws {
        try await replyInteraction(sessionID: sessionID, interactionID: interactionID, body: body, defaultKind: "approval")
    }

    /// 便捷重载：直接接收 K3 `KimiApprovalAction`（注意 `.approveOnce()` 必须带括号）。
    public func replyApproval(
        sessionID: String,
        interactionID: String,
        action: KimiApprovalAction
    ) async throws {
        try await replyApproval(sessionID: sessionID, interactionID: interactionID, body: action.bodyObject())
    }

    /// 便捷重载：直接接收 K3 `KimiPlanAction`（绝不带 `scope`）。
    public func replyApproval(
        sessionID: String,
        interactionID: String,
        planAction: KimiPlanAction
    ) async throws {
        try await replyApproval(sessionID: sessionID, interactionID: interactionID, body: planAction.bodyObject())
    }

    /// 回复提问：自动补 `kind: "question"`，透传 `answers` 或 `dismissed`（调用方用 `KimiQuestionLogic` 构造 body）。
    public func replyQuestion(
        sessionID: String,
        interactionID: String,
        body: [String: Any]
    ) async throws {
        try await replyInteraction(sessionID: sessionID, interactionID: interactionID, body: body, defaultKind: "question")
    }

    private func replyInteraction(
        sessionID: String,
        interactionID: String,
        body: [String: Any],
        defaultKind: String
    ) async throws {
        let rootID = Self.splitSessionScope(sessionID).sessionID
        var payload = body
        if payload["kind"] == nil { payload["kind"] = defaultKind }
        let path = "/api/v1/sessions/\(Self.encodePathSegment(rootID))"
            + "/interactions/\(Self.encodePathSegment(interactionID))"
        try await httpClient.send(path, method: "POST", body: Self.jsonData(payload))
    }
}

private struct InteractionListPayload: Decodable {
    var items: [KimiInteraction]
    private enum CodingKeys: String, CodingKey { case items }
    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.items = c.decodeLossyArray(KimiInteraction.self, forKey: .items)
    }
}
