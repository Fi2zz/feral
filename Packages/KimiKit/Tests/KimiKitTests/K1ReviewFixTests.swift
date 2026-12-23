import Foundation
import Testing
@testable import KimiKit

@Suite("K1 Review 增量修复")
struct K1ReviewFixTests {
    // MARK: - 1. map 保留 JSONValue 字典/数组 data

    @Test("map 传 [String: JSONValue] / [JSONValue] 保留 dataJSON 与 undoUnavailableReason")
    func mapPreservesJSONValueData() throws {
        let err = KimiError.map(
            httpStatus: 409,
            envelopeCode: 40911,
            msg: "cannot undo",
            data: ["reason": JSONValue.string("compaction_boundary")],
            detailsJSON: nil,
            isEnvelope: true,
            endpointHint: nil
        )
        #expect(err.kind == .undoUnavailable)
        #expect(err.dataJSON != nil)
        #expect(err.undoUnavailableReason == "compaction_boundary")

        let arrayErr = KimiError.map(
            httpStatus: 400,
            envelopeCode: 40001,
            msg: "bad",
            data: [JSONValue.string("a"), JSONValue.number(2)],
            detailsJSON: nil,
            isEnvelope: true,
            endpointHint: nil
        )
        #expect(arrayErr.data != nil)
        #expect(arrayErr.data?.arrayValue?.count == 2)

        // 原有 Foundation 字典仍兼容
        let foundationDict = KimiError.map(
            httpStatus: 200,
            envelopeCode: 40911,
            msg: nil,
            data: ["reason": "empty"],
            detailsJSON: nil,
            isEnvelope: true,
            endpointHint: nil
        )
        #expect(foundationDict.undoUnavailableReason == "empty")
    }

    // MARK: - 2. relay 离线与 endpointUnavailable 边界

    @Test("HTTP 404 字符串 error 字段 device tunnel is offline 判 relayOffline")
    func relayOfflineStringErrorField() throws {
        let offline = KimiError.fromHTTP(
            httpStatus: 404,
            body: Data(#"{"error":"device tunnel is offline"}"#.utf8),
            endpoint: nil
        )
        #expect(offline.kind == .relayOffline)
        #expect(offline.kind != .endpointUnavailable)
        #expect(offline.message.lowercased().contains("offline"))
    }

    @Test("KAP 业务数字 code 即使 message 含 offline 也不判 relayOffline 且保留 code")
    func kapBusinessCodeWithOfflineMessageNotRelayOffline() {
        for httpStatus in [200, 404] {
            for code in [40409, 40420] {
                let err = KimiError.fromHTTP(
                    httpStatus: httpStatus,
                    body: Data(#"{"code":\#(code),"msg":"path offline"}"#.utf8),
                    endpoint: nil
                )
                #expect(err.kind != .relayOffline)
                #expect(err.kind != .endpointUnavailable)
                #expect(err.code == code)
                #expect(err.kind == .other)
            }
        }

        let specificWithCode = KimiError.fromHTTP(
            httpStatus: 200,
            body: Data(#"{"code":40420,"msg":"device tunnel is offline"}"#.utf8),
            endpoint: nil
        )
        #expect(specificWithCode.kind != .relayOffline)
        #expect(specificWithCode.code == 40420)

        let mapWithCode = KimiError.map(
            httpStatus: 404,
            envelopeCode: 40409,
            msg: "path offline",
            data: nil,
            detailsJSON: nil,
            isEnvelope: true,
            endpointHint: nil
        )
        #expect(mapWithCode.kind != .relayOffline)
        #expect(mapWithCode.code == 40409)
    }

    @Test("endpointUnavailable 仅匹配 Fastify 默认 404 / 空体 / 裸文本 Not Found / 405")
    func endpointUnavailableStrictBoundaries() {
        let fastifyMinimal = KimiError.fromHTTP(
            httpStatus: 404,
            body: Data(#"{"statusCode":404,"error":"Not Found"}"#.utf8),
            endpoint: nil
        )
        #expect(fastifyMinimal.kind == .endpointUnavailable)

        let fastifyFull = KimiError.fromHTTP(
            httpStatus: 404,
            body: Data(#"{"statusCode":404,"error":"Not Found","message":"Route PUT:/x not found"}"#.utf8),
            endpoint: nil
        )
        #expect(fastifyFull.kind == .endpointUnavailable)

        for http in [200, 404] {
            let kap = KimiError.fromHTTP(
                httpStatus: http,
                body: Data(#"{"code":40401,"msg":"session not found"}"#.utf8),
                endpoint: nil
            )
            #expect(kap.kind != .endpointUnavailable)
            #expect(kap.kind == .sessionNotFound)
        }

        let arbitraryJSON = KimiError.fromHTTP(
            httpStatus: 404,
            body: Data(#"{"reason":"missing thing"}"#.utf8),
            endpoint: nil
        )
        #expect(arbitraryJSON.kind != .endpointUnavailable)
        #expect(arbitraryJSON.kind != .relayOffline)

        #expect(KimiError.fromHTTP(httpStatus: 404, body: Data(), endpoint: nil).kind == .endpointUnavailable)
        #expect(KimiError.fromHTTP(httpStatus: 404, body: Data("  \n ".utf8), endpoint: nil).kind == .endpointUnavailable)
        #expect(KimiError.fromHTTP(httpStatus: 404, body: Data("Not Found".utf8), endpoint: nil).kind == .endpointUnavailable)
        #expect(KimiError.fromHTTP(httpStatus: 405, body: Data("Method Not Allowed".utf8), endpoint: nil).kind == .endpointUnavailable)
        #expect(KimiError.fromHTTP(
            httpStatus: 405,
            body: Data(#"{"statusCode":405,"error":"Method Not Allowed"}"#.utf8),
            endpoint: nil
        ).kind == .endpointUnavailable)
    }

    // MARK: - 4. HTTP 401 与 40110 登录失效边界

    @Test("HTTP 401 与 40110 / 40101 / 40111 登录失效边界")
    func http401Boundaries() {
        let provisioning401 = KimiError.fromHTTP(
            httpStatus: 401,
            body: Data(#"{"code":40110,"msg":"provider not configured"}"#.utf8),
            endpoint: nil
        )
        #expect(provisioning401.kind != .authExpired)
        #expect(provisioning401.kind == .modelAuthError)
        #expect(provisioning401.code == 40110)

        let envelope40110 = KimiError.fromEnvelope(
            httpStatus: 401, code: 40110, msg: "provider not configured", details: nil, data: nil, endpoint: nil
        )
        #expect(envelope40110.kind != .authExpired)
        #expect(envelope40110.kind == .modelAuthError)

        let sessionExpired = KimiError.fromHTTP(
            httpStatus: 401,
            body: Data(#"{"code":40101,"msg":"expired"}"#.utf8),
            endpoint: nil
        )
        #expect(sessionExpired.kind == .authExpired)

        let modelAuth = KimiError.fromHTTP(
            httpStatus: 401,
            body: Data(#"{"code":40111,"msg":"model token invalid"}"#.utf8),
            endpoint: nil
        )
        #expect(modelAuth.kind == .modelAuthError)

        // 无 code 401 兜底 authExpired；其它未映射业务 code 401 不兜底 authExpired
        #expect(KimiError.fromHTTP(httpStatus: 401, body: Data("Unauthorized".utf8), endpoint: nil).kind == .authExpired)
        #expect(KimiError.fromEnvelope(httpStatus: 401, code: nil, msg: nil, details: nil, data: nil, endpoint: nil).kind == .authExpired)
        let otherBiz401 = KimiError.fromHTTP(
            httpStatus: 401,
            body: Data(#"{"code":40301,"msg":"forbidden biz"}"#.utf8),
            endpoint: nil
        )
        #expect(otherBiz401.kind != .authExpired)
    }

    // MARK: - 5. goalConflict 码范围

    @Test("goalConflict 仅含 40913...40918 与 40920，不含 40919")
    func goalConflictRange() {
        func kind(_ code: Int) -> KimiError.Kind {
            KimiError.fromEnvelope(httpStatus: 200, code: code, msg: nil, details: nil, data: nil, endpoint: nil).kind
        }
        for code in 40913...40918 {
            #expect(kind(code) == .goalConflict)
        }
        #expect(kind(40920) == .goalConflict)
        #expect(kind(40919) != .goalConflict)
        #expect(kind(40919) == .other)
    }

    // MARK: - 6. 502/503 三入口一致性

    @Test("502/503 裸错误在 fromHTTP / fromEnvelope / map 一致归 tunnelTimeoutOrBusy")
    func gateway502503Consistency() {
        for httpStatus in [502, 503] {
            let viaEnvelopeMsg = KimiError.fromEnvelope(
                httpStatus: httpStatus, code: nil, msg: "Bad Gateway", details: nil, data: nil, endpoint: nil
            )
            #expect(viaEnvelopeMsg.kind == .tunnelTimeoutOrBusy)
            #expect(viaEnvelopeMsg.isRetryableNetwork)

            let viaHTTPPlain = KimiError.fromHTTP(
                httpStatus: httpStatus, body: Data("Bad Gateway".utf8), endpoint: nil
            )
            #expect(viaHTTPPlain.kind == .tunnelTimeoutOrBusy)

            let viaHTTPMsgOnly = KimiError.fromHTTP(
                httpStatus: httpStatus, body: Data(#"{"msg":"upstream timeout"}"#.utf8), endpoint: nil
            )
            #expect(viaHTTPMsgOnly.kind == .tunnelTimeoutOrBusy)

            let viaMap = KimiError.map(
                httpStatus: httpStatus, envelopeCode: nil, msg: "Bad Gateway",
                data: nil, detailsJSON: nil, isEnvelope: false, endpointHint: nil
            )
            #expect(viaMap.kind == .tunnelTimeoutOrBusy)

            let withCode = KimiError.fromEnvelope(
                httpStatus: httpStatus, code: 50001, msg: "kap error", details: nil, data: nil, endpoint: nil
            )
            #expect(withCode.kind != .tunnelTimeoutOrBusy)
            #expect(!withCode.isRetryableNetwork)
        }
    }

    // MARK: - 7. 逐元素容错字典/数组解码

    @Test("experimental_flags 逐元素容错：非 Bool 跳过不丢整组")
    func metaFlagsLossyDictionary() throws {
        let meta = try JSONDecoder().decode(
            KimiMeta.self,
            from: Data(#"{"experimental_flags":{"prompt_prediction":true,"weird":"yes","tower":false}}"#.utf8)
        )
        #expect(meta.experimentalFlags == ["prompt_prediction": true, "tower": false])

        let nonObject = try JSONDecoder().decode(
            KimiMeta.self, from: Data(#"{"experimental_flags":"bad"}"#.utf8)
        )
        #expect(nonObject.experimentalFlags == nil)
    }

    @Test("capabilities / support_efforts / prompt_ids 逐元素容错跳过非 String")
    func stringArraysLossyElements() throws {
        let model = try JSONDecoder().decode(
            KimiModel.self,
            from: Data(#"{"provider":"k","model":"m","capabilities":["thinking",123,"tool_use"],"support_efforts":["low",null,"high",true]}"#.utf8)
        )
        #expect(model.capabilities == ["thinking", "tool_use"])
        #expect(model.supportEfforts == ["low", "high"])

        let turn = try JSONDecoder().decode(
            KimiTurn.self,
            from: Data(#"{"turn_id":"t1","prompt_ids":["p1",42,"p2"]}"#.utf8)
        )
        #expect(turn.promptIds == ["p1", "p2"])

        let item = try JSONDecoder().decode(
            KimiItem.self,
            from: Data(#"{"type":"user","prompt_ids":["a",{}, "b"]}"#.utf8)
        )
        #expect(item.promptIds == ["a", "b"])

        let nonArray = try JSONDecoder().decode(
            KimiModel.self, from: Data(#"{"capabilities":"thinking"}"#.utf8)
        )
        #expect(nonArray.capabilities == nil)
    }

    // MARK: - 8. KimiDate 并发安全与格式一致

    @Test("KimiDate 毫秒/无毫秒/偏移时区解析与 UTC ISO8601 格式化一致")
    func kimiDateFormatsConsistent() throws {
        let base = try #require(KimiDate.parse("2026-12-23T08:00:00Z"))
        #expect(KimiDate.parse("2026-12-23T08:00:00.000Z") == base)
        #expect(KimiDate.parse("2026-12-23T16:00:00+08:00") == base)
        #expect(KimiDate.parse("2026-12-23T16:00:00+0800") == base)
        #expect(KimiDate.parse("2026-12-23T16:00:00+08") == base)
        #expect(KimiDate.parse("2026-12-23T03:00:00-05:00") == base)

        let ms = try #require(KimiDate.parse("2026-12-23T16:00:00.123+08:00"))
        #expect(KimiDate.format(ms) == "2026-12-23T08:00:00.123Z")
        #expect(KimiDate.string(base) == "2026-12-23T08:00:00.000Z")
        #expect(KimiDate.parse(KimiDate.format(ms)) == ms)
    }

    @Test("KimiDate 高并发解析与格式化无竞争且结果稳定")
    func kimiDateConcurrentAccess() async {
        await withTaskGroup(of: Void.self) { group in
            for i in 0..<500 {
                group.addTask {
                    let iso = i % 2 == 0 ? "2026-12-23T08:00:00.123Z" : "2026-12-23T16:00:00+08:00"
                    let formatted = KimiDate.parse(iso).map { KimiDate.format($0) }
                    if i % 2 == 0 {
                        #expect(formatted == "2026-12-23T08:00:00.123Z")
                    } else {
                        #expect(formatted == "2026-12-23T08:00:00.000Z")
                    }
                }
            }
        }
    }

    // MARK: - 3. KimiTask 回填助手与 KimiSubagentKey.resolveScope

    @Test("KimiTask assigningOwner 外层非 nil 覆盖、nil 保留自身且不修改原值")
    func taskAssigningOwner() throws {
        let inner = try JSONDecoder().decode(
            KimiTask.self,
            from: Data(#"{"task_id":"task-1","kind":"subagent","status":"running","session_id":"s-inner","agent_id":"a-inner"}"#.utf8)
        )
        let overridden = inner.assigningOwner("a-outer", sessionID: "s-outer")
        #expect(overridden.ownerAgentId == "a-outer")
        #expect(overridden.sessionId == "s-outer")
        #expect(overridden.effectiveAgentID == "a-outer")
        #expect(overridden.taskId == "task-1")
        #expect(inner.ownerAgentId == "a-inner")
        #expect(inner.sessionId == "s-inner")

        let keepBoth = inner.assigningOwner(nil)
        #expect(keepBoth.ownerAgentId == "a-inner")
        #expect(keepBoth.sessionId == "s-inner")

        let onlyAgent = inner.assigningOwner("a-new", sessionID: nil)
        #expect(onlyAgent.ownerAgentId == "a-new")
        #expect(onlyAgent.sessionId == "s-inner")

        let onlySession = inner.assigningOwner(nil, sessionID: "s-new")
        #expect(onlySession.ownerAgentId == "a-inner")
        #expect(onlySession.sessionId == "s-new")

        // task.list / response.task 内层无 agent_id 时由外层帧回填
        let listInner = try JSONDecoder().decode(
            KimiTask.self,
            from: Data(#"{"task_id":"task-2","kind":"subagent","status":"running"}"#.utf8)
        )
        #expect(listInner.ownerAgentId == nil)
        #expect(listInner.effectiveAgentID == "main")
        let backfilled = listInner.assigningOwner("subagent-42", sessionID: "sess-9")
        #expect(backfilled.effectiveAgentID == "subagent-42")
        #expect(backfilled.sessionId == "sess-9")
    }

    @Test("KimiSubagentKey resolveScope 解析子代理 key 或回退 main 且 parse 行为不变")
    func subagentKeyResolveScope() {
        let scoped = KimiSubagentKey.resolveScope("s1::agent-9")
        #expect(scoped.sessionID == "s1")
        #expect(scoped.agentID == "agent-9")

        let plain = KimiSubagentKey.resolveScope("s1")
        #expect(plain.sessionID == "s1")
        #expect(plain.agentID == "main")

        // scopeKey -> resolveScope 往返一致
        let roundTripMain = KimiSubagentKey.resolveScope(KimiSubagentKey.scopeKey(sessionID: "s1", agentID: "main"))
        #expect(roundTripMain.sessionID == "s1")
        #expect(roundTripMain.agentID == "main")
        let roundTripSub = KimiSubagentKey.resolveScope(KimiSubagentKey.scopeKey(sessionID: "s1", agentID: "a2"))
        #expect(roundTripSub.sessionID == "s1")
        #expect(roundTripSub.agentID == "a2")

        // parse 原行为不变
        #expect(KimiSubagentKey.parse("s1") == nil)
        #expect(KimiSubagentKey.parse("s1::main") == nil)
        #expect(KimiSubagentKey.parse("s1::agent-9")?.agentID == "agent-9")
    }

    // MARK: - 9. KimiItem.agentId 与 KimiContextItemDetail.sequence

    @Test("KimiItem 解码与编码顶层 agent_id 且 init 向后兼容")
    func itemAgentIdCoding() throws {
        let item = try JSONDecoder().decode(
            KimiItem.self,
            from: Data(#"{"type":"notification","notification_id":"n1","agent_id":"agent-src","text":"done"}"#.utf8)
        )
        #expect(item.agentId == "agent-src")
        #expect(item.notificationId == "n1")

        let encoded = try JSONEncoder().encode(item)
        let json = try #require(try JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        #expect(json["agent_id"] as? String == "agent-src")
        let roundTrip = try JSONDecoder().decode(KimiItem.self, from: encoded)
        #expect(roundTrip.agentId == "agent-src")
        #expect(roundTrip == item)

        let missing = try JSONDecoder().decode(
            KimiItem.self,
            from: Data(#"{"type":"notification","notification_id":"n2"}"#.utf8)
        )
        #expect(missing.agentId == nil)

        let viaInit = KimiItem(type: "notification", notificationId: "n3", agentId: "init-agent")
        #expect(viaInit.agentId == "init-agent")
        let viaInitData = try JSONEncoder().encode(viaInit)
        let viaInitRoundTrip = try JSONDecoder().decode(KimiItem.self, from: viaInitData)
        #expect(viaInitRoundTrip.agentId == "init-agent")

        // 旧调用点不传 agentId 仍可编译，且编码不输出 agent_id
        let legacyInit = KimiItem(type: "text", text: "hi")
        #expect(legacyInit.agentId == nil)
        let legacyData = try JSONEncoder().encode(legacyInit)
        let legacyJSON = try #require(try JSONSerialization.jsonObject(with: legacyData) as? [String: Any])
        #expect(legacyJSON["agent_id"] == nil)
    }

    @Test("KimiContextItemDetail sequence 解码、默认值与 Codable 往返")
    func contextDetailSequence() throws {
        let detail = try JSONDecoder().decode(
            KimiContextItemDetail.self,
            from: Data(#"{"id":"m1","sequence":7,"parts":[{"kind":"text","text":"hi"}]}"#.utf8)
        )
        #expect(detail.sequence == 7)
        #expect(detail.id == "m1")

        let strSeq = try JSONDecoder().decode(
            KimiContextItemDetail.self,
            from: Data(#"{"id":"m2","sequence":"8"}"#.utf8)
        )
        #expect(strSeq.sequence == 8)

        let missing = try JSONDecoder().decode(
            KimiContextItemDetail.self,
            from: Data(#"{"id":"m3"}"#.utf8)
        )
        #expect(missing.sequence == nil)
        #expect(KimiContextItemDetail(id: "old").sequence == nil)

        let viaInit = KimiContextItemDetail(id: "m4", sequence: 12)
        #expect(viaInit.sequence == 12)
        let roundTrip = try JSONDecoder().decode(
            KimiContextItemDetail.self,
            from: JSONEncoder().encode(viaInit)
        )
        #expect(roundTrip.sequence == 12)
        #expect(roundTrip == viaInit)
    }
}
