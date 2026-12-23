import Foundation
import Testing
@testable import KimiKit

@Suite("KimiKit 能力门、错误分类与区域")
struct CapabilitiesErrorRegionTests {
    @Test("KimiCapabilities 11 个蛇形字段解码及缺失/异形态容错")
    func capabilitiesDecoding() throws {
        let full = Data(#"""
        {
          "websocket": true, "file_upload": true, "feedback": false, "fs_query": true,
          "mcp": true, "tasks": true, "interactions_list": false, "session_wait": true,
          "agent_close": true, "session_continue": true, "prompt_submit_ack": false
        }
        """#.utf8)
        let caps = try JSONDecoder().decode(KimiCapabilities.self, from: full)
        #expect(caps.websocket == true)
        #expect(caps.fileUpload == true)
        #expect(caps.feedback == false)
        #expect(caps.fsQuery == true)
        #expect(caps.mcp == true)
        #expect(caps.tasks == true)
        #expect(caps.interactionsList == false)
        #expect(caps.sessionWait == true)
        #expect(caps.agentClose == true)
        #expect(caps.sessionContinue == true)
        #expect(caps.promptSubmitAck == false)

        let legacy = try JSONDecoder().decode(KimiCapabilities.self, from: Data(#"{"websocket":true}"#.utf8))
        #expect(legacy.websocket == true)
        #expect(legacy.fileUpload == nil)
        #expect(legacy.sessionContinue == nil)

        let wrongType = try JSONDecoder().decode(KimiCapabilities.self, from: Data(#"{"websocket":"yes","mcp":true}"#.utf8))
        #expect(wrongType.websocket == nil)
        #expect(wrongType.mcp == true)
    }

    @Test("KimiMeta 蛇形字段、protocolVersion 别名与 gates")
    func metaDecoding() throws {
        let data = Data(#"""
        {
          "product": "kimi-code-cli",
          "server_version": "2.10.2",
          "kimi_agent_protocol_version": "1.0.0",
          "home_dir": "/Users/tester",
          "experimental_flags": {"prompt_prediction": true, "tower": false},
          "capabilities": {"websocket": true, "prompt_submit_ack": true}
        }
        """#.utf8)
        let meta = try JSONDecoder().decode(KimiMeta.self, from: data)
        #expect(meta.product == "kimi-code-cli")
        #expect(meta.serverVersion == "2.10.2")
        #expect(meta.kimiAgentProtocolVersion == "1.0.0")
        #expect(meta.protocolVersion == "1.0.0")
        #expect(meta.homeDir == "/Users/tester")
        #expect(meta.experimentalFlags == ["prompt_prediction": true, "tower": false])
        #expect(meta.gates.canUsePromptBody8MiB)
        #expect(meta.gates.canPredictPrompt)
        #expect(!meta.gates.canUseTower)
        #expect(meta.gates.serverVersion == KimiVersion(major: 2, minor: 10, patch: 2))

        let empty = try JSONDecoder().decode(KimiMeta.self, from: Data("{}".utf8))
        #expect(empty.product == nil)
        #expect(empty.capabilities == nil)
        #expect(empty.gates.serverVersion == nil)
    }

    @Test("KimiGates 门控矩阵：2.7/2.8/2.9/2.10.x/2.11 版本门")
    func versionOnlyGates() {
        let v27 = KimiGates(capabilities: nil, serverVersion: "2.7.0")
        #expect(v27.canUseSkills)
        #expect(!v27.canUseServerQuery)
        #expect(!v27.canUseWorkspaceRoot)
        #expect(!v27.canUseContextSummary)
        #expect(!v27.canUseContinue)
        #expect(!v27.canUseUIPreferences)
        #expect(!v27.canUseProfileRevision)
        #expect(!v27.canUseWorktree)
        #expect(!v27.canUsePutPrompt)
        #expect(!v27.canUsePromptBody8MiB)
        #expect(v27.maxPromptBodyBytes == 1024 * 1024)

        let v28 = KimiGates(capabilities: nil, serverVersion: "2.8.3")
        #expect(v28.canUseServerQuery)
        #expect(v28.canUseWorkspaceRoot)
        #expect(v28.canUseContextSummary)
        #expect(!v28.canUseUIPreferences)

        let v29 = KimiGates(capabilities: nil, serverVersion: "2.9.0")
        #expect(v29.canUseUIPreferences)
        #expect(v29.canUseProfileRevision)
        #expect(v29.canUseWorktree)
        #expect(!v29.canUseSessionImport)
        #expect(!v29.canUsePutPrompt)

        let v2100 = KimiGates(capabilities: nil, serverVersion: "2.10.0")
        #expect(v2100.canUseSessionImport)
        #expect(!v2100.canUsePutPrompt)
        #expect(!v2100.canUseQueueFrames)
        #expect(!v2100.canUseCompactionSchedule)
        #expect(!v2100.canUseMCPEntries)

        let v2101 = KimiGates(capabilities: nil, serverVersion: "2.10.1")
        #expect(v2101.canUsePutPrompt)
        #expect(v2101.canUseQueueFrames)
        #expect(v2101.canUseCompactionSchedule)
        #expect(v2101.canUseMCPEntries)
        #expect(!v2101.canUsePromptBody8MiB)
        #expect(v2101.maxPromptBodyBytes == 1024 * 1024)

        let v2102 = KimiGates(capabilities: nil, serverVersion: "2.10.2")
        #expect(v2102.canUsePromptBody8MiB)
        #expect(v2102.maxPromptBodyBytes == 8 * 1024 * 1024)
        #expect(!v2102.canUseURLMetadata)
        #expect(!v2102.canUseQuotaResetCards)

        let v211 = KimiGates(capabilities: nil, serverVersion: "2.11.0")
        #expect(v211.canUseURLMetadata)
        #expect(v211.canUseQuotaResetCards)
        #expect(v211.canUseSkills)
        #expect(!v211.canUsePromptSubmitAck)
    }

    @Test("KimiGates flag 与版本组合规则统一一致")
    func flagAndVersionRules() {
        func gates(_ flag: Bool?, version: String?) -> KimiGates {
            KimiGates(
                capabilities: KimiCapabilities(sessionContinue: flag),
                serverVersion: version
            )
        }
        // 有 version：版本满足且 flag 非 false
        #expect(gates(true, version: "2.8.0").canUseContinue)
        #expect(!gates(false, version: "2.8.0").canUseContinue)
        #expect(!gates(true, version: "2.7.9").canUseContinue)
        // 有 version 且 flag 为 nil：仅看 version
        #expect(gates(nil, version: "2.8.0").canUseContinue)
        #expect(!gates(nil, version: "2.7.0").canUseContinue)
        // version 缺失/解析不出：flag 说了算
        #expect(gates(true, version: nil).canUseContinue)
        #expect(gates(true, version: "garbage").canUseContinue)
        #expect(!gates(false, version: nil).canUseContinue)
        #expect(!gates(nil, version: nil).canUseContinue)

        // agentClose 同理
        #expect(KimiGates(capabilities: KimiCapabilities(agentClose: true), serverVersion: "2.8.1").canUseAgentClose)
        #expect(!KimiGates(capabilities: KimiCapabilities(agentClose: true), serverVersion: "2.7.5").canUseAgentClose)
        #expect(KimiGates(capabilities: nil, serverVersion: "2.8.1").canUseAgentClose)
        #expect(KimiGates(capabilities: KimiCapabilities(agentClose: true), serverVersion: nil).canUseAgentClose)

        // promptSubmitAck 严格要求 flag == true，且 version 存在时须 >=2.11
        #expect(KimiGates(capabilities: KimiCapabilities(promptSubmitAck: true), serverVersion: "2.11.0").canUsePromptSubmitAck)
        #expect(!KimiGates(capabilities: nil, serverVersion: "2.11.0").canUsePromptSubmitAck)
        #expect(!KimiGates(capabilities: KimiCapabilities(promptSubmitAck: false), serverVersion: "2.11.0").canUsePromptSubmitAck)
        #expect(!KimiGates(capabilities: KimiCapabilities(promptSubmitAck: true), serverVersion: "2.10.2").canUsePromptSubmitAck)
        #expect(KimiGates(capabilities: KimiCapabilities(promptSubmitAck: true), serverVersion: nil).canUsePromptSubmitAck)
    }

    @Test("KimiGates 实验 flag 门控与 nil 实验字典")
    func experimentalGates() {
        #expect(KimiGates(capabilities: nil, serverVersion: "2.7.0", experimentalFlags: ["prompt_prediction": true]).canPredictPrompt)
        #expect(!KimiGates(capabilities: nil, serverVersion: "2.11.0").canPredictPrompt)
        #expect(KimiGates(capabilities: nil, serverVersion: "2.7.0", experimentalFlags: ["tower": true]).canUseTower)
        #expect(!KimiGates(capabilities: nil, serverVersion: "2.11.0", experimentalFlags: ["tower": false]).canUseTower)
    }

    @Test("KimiRegion 与 KimiRelay 官方地址及白名单")
    func regionAndRelay() throws {
        #expect(KimiRegion.mainland.relayOrigin == "https://code-rc.kimi.com")
        #expect(KimiRegion.global.relayOrigin == "https://code-rc.kimi.ai")
        #expect(KimiRegion.mainland.authOrigin == "https://auth.kimi.com")
        #expect(KimiRegion.global.authOrigin == "https://auth.kimi.ai")
        #expect(KimiRegion.mainland.usageAPIOrigin == "https://api.kimi.com")
        #expect(KimiRegion.global.usageAPIOrigin == "https://api.kimi.ai")

        #expect(KimiRegion.region(forRelayHost: "code-rc.kimi.com") == .mainland)
        #expect(KimiRegion.region(forRelayHost: "CODE-RC.KIMI.AI") == .global)
        #expect(KimiRegion.region(forRelayHost: "code-rc.kimi.com:443") == .mainland)
        #expect(KimiRegion.region(forRelayHost: "https://code-rc.kimi.ai/devices/d1") == .global)
        #expect(KimiRegion.region(forRelayHost: "code-rc.evil.com") == nil)
        #expect(KimiRegion.region(forRelayHost: "evilcode-rc.kimi.com") == nil)

        #expect(KimiRegion.isOfficialRelayHost("code-rc.kimi.com"))
        #expect(KimiRegion.isOfficialRelayHost("code-rc.kimi.ai"))
        #expect(!KimiRegion.isOfficialRelayHost("kimi.com"))
        #expect(KimiRegion.isOfficialAuthHost("auth.kimi.com"))
        #expect(KimiRegion.isOfficialAuthHost("auth.kimi.ai"))
        #expect(!KimiRegion.isOfficialAuthHost("auth.kimi.evil.com"))

        #expect(KimiRelay.origin == KimiRegion.mainland.relayOrigin)
        #expect(KimiRelay.authOrigin == KimiRegion.mainland.authOrigin)
        #expect(KimiRelay.oauthClientID.count == 36)

        #expect(KimiRelay.isOfficial(try #require(URL(string: "https://code-rc.kimi.com/devices/d"))))
        #expect(KimiRelay.isOfficial(try #require(URL(string: "https://code-rc.kimi.ai/devices/d"))))
        #expect(KimiRelay.isOfficial(try #require(URL(string: "https://code-rc.kimi.com:443/devices/d"))))
        #expect(!KimiRelay.isOfficial(try #require(URL(string: "https://code-rc.kimi.com:8443/devices/d"))))
        #expect(!KimiRelay.isOfficial(try #require(URL(string: "http://code-rc.kimi.com/devices/d"))))
        #expect(!KimiRelay.isOfficial(try #require(URL(string: "https://code-rc.kimi.evil.com/devices/d"))))
    }

    @Test("KimiError code 分类表与 semanticStatus 映射")
    func errorCodeTable() {
        func kind(_ code: Int?, http: Int = 200) -> KimiError.Kind {
            KimiError.fromEnvelope(httpStatus: http, code: code, msg: nil, details: nil, data: nil, endpoint: nil).kind
        }
        #expect(kind(40901) == .sessionBusy)
        #expect(kind(40931) == .sessionOccupied)
        #expect(kind(40932) == .sessionStale)
        #expect(kind(40927) == .promptConflict)
        #expect(kind(40902) == .interactionEnded)
        #expect(kind(41001) == .approvalExpired)
        #expect(kind(41002) == .questionExpired)
        #expect(kind(40404) == .interactionNotFound)
        #expect(kind(41003) == .attachmentExpired)
        #expect(kind(40407) == .attachmentExpired)
        #expect(kind(41307) == .promptBodyTooLarge)
        #expect(kind(41301) == .uploadTooLarge)
        #expect(kind(40940) == .turnNotContinuable)
        #expect(kind(40911) == .undoUnavailable)
        #expect(kind(40939) == .agentNotClosable)
        #expect(kind(40943) == .worktreeStateInvalid)
        #expect(kind(40401) == .sessionNotFound)
        #expect(kind(40101) == .authExpired)
        #expect(kind(40111) == .modelAuthError)
        #expect(kind(40112) == .modelAuthError)
        #expect(kind(40113) == .modelNotResolved)
        #expect(kind(40113, http: 401) == .modelNotResolved)
        #expect(kind(40923) == .titleUnavailable)
        #expect(kind(12345) == .other)
        #expect(kind(nil, http: 500) == .other)

        for code in 40913...40918 {
            #expect(kind(code) == .goalConflict)
        }
        #expect(kind(40920) == .goalConflict)
        #expect(kind(40919) != .goalConflict)

        #expect(KimiError.fromEnvelope(httpStatus: 401, code: nil, msg: nil, details: nil, data: nil, endpoint: nil).kind == .authExpired)
        #expect(KimiError.fromEnvelope(httpStatus: 401, code: 40112, msg: nil, details: nil, data: nil, endpoint: nil).kind == .modelAuthError)

        let busy = KimiError.fromEnvelope(httpStatus: 200, code: 40901, msg: "busy", details: nil, data: nil, endpoint: nil)
        #expect(busy.httpStatus == 200)
        #expect(busy.semanticStatus == 409)
        #expect(busy.message == "busy")
        #expect(KimiError.fromEnvelope(httpStatus: 418, code: 40001, msg: nil, details: nil, data: nil, endpoint: nil).semanticStatus == 400)
        #expect(KimiError.fromEnvelope(httpStatus: 200, code: 40111, msg: nil, details: nil, data: nil, endpoint: nil).semanticStatus == 401)
        #expect(KimiError.fromEnvelope(httpStatus: 200, code: 50001, msg: nil, details: nil, data: nil, endpoint: nil).semanticStatus == 500)
        #expect(KimiError.fromEnvelope(httpStatus: 200, code: 41307, msg: nil, details: nil, data: nil, endpoint: nil).semanticStatus == 413)
        #expect(KimiError.fromEnvelope(httpStatus: 200, code: 60001, msg: nil, details: nil, data: nil, endpoint: nil).semanticStatus == 200)
    }

    @Test("KimiError isInteractionGone 仅含指定四码，绝不含 40901/40931")
    func interactionGoneSemantics() {
        for code in [40902, 40404, 41001, 41002] {
            let err = KimiError.fromEnvelope(httpStatus: 200, code: code, msg: nil, details: nil, data: nil, endpoint: nil)
            #expect(err.isInteractionGone)
        }
        for code in [40901, 40931, 40401, 40940] {
            let err = KimiError.fromEnvelope(httpStatus: 200, code: code, msg: nil, details: nil, data: nil, endpoint: nil)
            #expect(!err.isInteractionGone)
        }
    }

    @Test("KimiError 40911 undoUnavailableReason 从 data 读取而非 details")
    func undoReasonFromData() throws {
        let body = Data(#"""
        {"code":40911,"msg":"cannot undo","data":{"reason":"compaction_boundary","requested_count":3,"undoable_count":1},"details":{"holder":"x"}}
        """#.utf8)
        let err = KimiError.fromHTTP(httpStatus: 409, body: body, endpoint: "/undo")
        #expect(err.kind == .undoUnavailable)
        #expect(err.code == 40911)
        #expect(err.undoUnavailableReason == "compaction_boundary")
        #expect(err.detailsJSON != nil)
        #expect(err.dataJSON?.contains("compaction_boundary") == true)

        let mapped = KimiError.map(
            httpStatus: 200,
            envelopeCode: 40911,
            msg: "cannot undo",
            data: ["reason": "empty"],
            detailsJSON: nil,
            isEnvelope: true,
            endpointHint: nil
        )
        #expect(mapped.undoUnavailableReason == "empty")

        let viaEnvelope = KimiError.fromEnvelope(
            httpStatus: 200,
            code: 40911,
            msg: nil,
            details: nil,
            data: .object(["reason": .string("insufficient")]),
            endpoint: nil
        )
        #expect(viaEnvelope.undoUnavailableReason == "insufficient")
    }

    @Test("KimiError endpointUnavailable 判据：仅非信封 404/405 且非 relay 离线/代理错误")
    func endpointUnavailableDetection() {
        let fastify = KimiError.fromHTTP(
            httpStatus: 404,
            body: Data(#"{"statusCode":404,"error":"Not Found","message":"Route PUT:/x not found"}"#.utf8),
            endpoint: nil
        )
        #expect(fastify.kind == .endpointUnavailable)

        let method = KimiError.fromHTTP(httpStatus: 405, body: Data("Method Not Allowed".utf8), endpoint: nil)
        #expect(method.kind == .endpointUnavailable)

        let empty404 = KimiError.fromHTTP(httpStatus: 404, body: Data(), endpoint: nil)
        #expect(empty404.kind == .endpointUnavailable)

        let business = KimiError.fromHTTP(
            httpStatus: 404,
            body: Data(#"{"code":40401,"msg":"session not found","data":null}"#.utf8),
            endpoint: nil
        )
        #expect(business.kind == .sessionNotFound)
        #expect(business.code == 40401)
        #expect(business.semanticStatus == 404)

        let relay = KimiError.fromHTTP(
            httpStatus: 404,
            body: Data(#"{"error":{"message":"device tunnel is offline","type":"resource_not_found_error"}}"#.utf8),
            endpoint: nil
        )
        #expect(relay.kind == .relayOffline)
        #expect(relay.kind != .endpointUnavailable)

        let proxy = KimiError.fromHTTP(
            httpStatus: 404,
            body: Data(#"{"error":{"message":"not found"}}"#.utf8),
            endpoint: nil
        )
        #expect(proxy.kind != .endpointUnavailable)
        #expect(proxy.kind != .relayOffline)

        let plainOffline = KimiError.fromHTTP(httpStatus: 404, body: Data("device tunnel is offline".utf8), endpoint: nil)
        #expect(plainOffline.kind == .relayOffline)
    }

    @Test("KimiError 502/503 无信封归隧道超时繁忙，401 归登录失效，消息兜底可读")
    func tunnelAndFallbackMessages() {
        let empty502 = KimiError.fromHTTP(httpStatus: 502, body: Data(), endpoint: nil)
        #expect(empty502.kind == .tunnelTimeoutOrBusy)
        #expect(empty502.isRetryableNetwork)

        let busy503 = KimiError.fromHTTP(httpStatus: 503, body: Data("no capacity".utf8), endpoint: nil)
        #expect(busy503.kind == .tunnelTimeoutOrBusy)

        let envelope502 = KimiError.fromHTTP(
            httpStatus: 502,
            body: Data(#"{"code":50001,"msg":"kap failed","data":null}"#.utf8),
            endpoint: nil
        )
        #expect(envelope502.kind != .tunnelTimeoutOrBusy)
        #expect(envelope502.code == 50001)

        let unauth = KimiError.fromHTTP(httpStatus: 401, body: Data("Unauthorized".utf8), endpoint: nil)
        #expect(unauth.kind == .authExpired)

        let promptBig = KimiError.fromEnvelope(httpStatus: 413, code: 41307, msg: nil, details: nil, data: nil, endpoint: nil)
        #expect(!promptBig.message.isEmpty)
        #expect(!promptBig.message.contains("文件过大"))

        #expect(promptBig.description.contains("41307"))
        let local: any LocalizedError = promptBig
        #expect(local.errorDescription == promptBig.message)
    }
}
