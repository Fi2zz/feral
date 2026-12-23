import Foundation
import Testing
import KimiKit

@Suite("K6 KimiDiagnostics 与设备模型")
struct KimiDiagnosticsTests {
    private let onlineDevice = KimiDevice(deviceID: "dev-1", alias: "Mac", status: "online")

    private var goodMeta: KimiMeta {
        KimiMeta(product: "kimi-code-cli", serverVersion: "2.11.0", kimiAgentProtocolVersion: "1.0.0")
    }

    private var ackLive: KimiLiveStatus {
        KimiLiveStatus(
            openRequested: true, lastFrameAt: Date(),
            subscriptionPending: false, subscriptionAcknowledged: true, lastError: nil
        )
    }

    private func build(
        meta: Result<KimiMeta, any Error>,
        rtt: [TimeInterval] = [],
        devices: Result<KimiDeviceList, any Error>? = nil,
        deviceID: String? = "dev-1",
        live: KimiLiveStatus? = nil,
        auth: KimiAuthServerStatus? = nil
    ) -> [KimiLayerReport] {
        KimiLayerBuilder.build(
            metaResult: meta,
            rttSamples: rtt,
            devicesResult: devices ?? .success(KimiDeviceList(devices: [onlineDevice], maxDevices: 3)),
            deviceID: deviceID,
            live: live ?? ackLive,
            authStatus: auth
        )
    }

    @Test("迁移 Feral 六层证据：meta 门控错误不误判网络/relay/token，url 超时阻断版本门")
    func migratedKimiLayerEvidence() {
        let devices = KimiDeviceList(devices: [onlineDevice], maxDevices: nil)

        let failed = KimiLayerBuilder.build(
            metaResult: .failure(URLError(.timedOut)),
            rttSamples: [],
            devicesResult: .success(devices),
            deviceID: "dev-1",
            live: ackLive
        )
        #expect(failed.count == 6)
        #expect(failed.map(\.id) == [0, 1, 2, 3, 4, 5])
        #expect(failed[3].kind == .ok)
        #expect(failed[5].kind == .ok)
        #expect(failed[4].kind == .blocked)
        #expect(failed[0].kind == .pending)
        #expect(failed[2].kind == .blocked)

        // KimiHTTPClient 把 URLError 包成 httpStatus=0 的 KimiError 时同样判前层阻断
        let wrappedURLError = KimiError(code: nil, message: "Kimi relay网络请求失败：timed out", httpStatus: 0, kind: .other)
        let wrapped = build(meta: .failure(wrappedURLError))
        #expect(wrapped[4].kind == .blocked)
        #expect(wrapped[3].kind == .ok)
        #expect(wrapped[5].kind == .ok)

        let gateFailure = KimiLayerBuilder.build(
            metaResult: .failure(KimiMetaGateError.versionTooOld("2.6.0")),
            rttSamples: [],
            devicesResult: .success(devices),
            deviceID: "dev-1",
            live: ackLive
        )
        #expect(gateFailure[0].kind == .ok)
        #expect(gateFailure[1].kind == .ok)
        #expect(gateFailure[2].kind == .ok)
        #expect(gateFailure[4].kind == .failed)
        #expect(gateFailure[4].detail.contains("2.6.0"))
    }

    @Test("六层全绿与 RTT 均值/最近值展示")
    func allGreenAndRTT() {
        let reports = build(meta: .success(goodMeta), rtt: [100, 200, 300])
        #expect(reports.count == 6)
        #expect(reports.allSatisfy { $0.kind == .ok })
        #expect(reports.allSatisfy { !$0.needsRepair })
        #expect(reports[4].detail.contains("2.11.0"))
        #expect(reports[4].detail.contains("1.0.0"))
        #expect(reports[4].detail.contains("300"))
        #expect(reports[4].detail.contains("200"))

        let noRTT = build(meta: .success(goodMeta), rtt: [])
        #expect(!noRTT[4].detail.contains("均值"))

        let titles = reports.map(\.title)
        #expect(titles == ["本机网络", "官方 relay", "OAuth token", "远端设备", "KAP 与版本门", "WS 订阅流"])
    }

    @Test("本机网络 notConnectedToInternet 失败与 relay/token 各分支")
    func networkRelayTokenBranches() {
        let offline = build(meta: .failure(URLError(.notConnectedToInternet)))
        #expect(offline[0].kind == .failed)
        #expect(offline[0].detail.contains("没有联网"))
        #expect(offline[4].kind == .blocked)

        // 收到 HTTP 业务/远端错误响应（有 status/code，非纯网络错）说明 relay 通
        let httpErr = build(meta: .failure(KimiError(code: 50001, message: "upstream busy", httpStatus: 502, kind: .other)))
        #expect(httpErr[1].kind == .ok)
        #expect(httpErr[1].detail.contains("upstream busy"))

        // 纯网络 URLError：relay failed
        let relayDown = build(meta: .failure(URLError(.cannotConnectToHost)))
        #expect(relayDown[1].kind == .failed)

        // token 401：kind authExpired / code 40101 / HTTP 401 无 model code → failed + needsRepair
        for err in [
            KimiError(code: 40101, message: "token 失效", httpStatus: 200, kind: .authExpired),
            KimiError(code: nil, message: "401", httpStatus: 401, kind: .other),
            KimiError(code: nil, message: "login expired", httpStatus: 401, kind: .authExpired),
        ] {
            let t = build(meta: .failure(err))
            #expect(t[2].kind == .failed)
            #expect(t[2].needsRepair)
            #expect(t[2].detail.contains("重新登录"))
        }

        // 40110 是模型账号错误而非用户 OAuth token 失效 → 不触发手机端重新登录修复
        let modelAuthErr = build(meta: .failure(KimiError(code: 40110, message: "model auth", httpStatus: 401, kind: .modelAuthError)))
        #expect(!modelAuthErr[2].needsRepair)
        #expect(modelAuthErr[2].kind != .failed || !modelAuthErr[2].needsRepair)

        // KimiAuthError.unauthorized 同样触发修复
        let authErr = build(meta: .failure(KimiAuthError.unauthorized))
        #expect(authErr[2].kind == .failed)
        #expect(authErr[2].needsRepair)
    }

    @Test("远端设备层各分支：不在列表、离线、查询失败回退")
    func deviceLayerBranches() {
        let notListed = build(meta: .success(goodMeta), devices: .success(KimiDeviceList(devices: [], maxDevices: nil)))
        #expect(notListed[3].kind == .failed)
        #expect(notListed[3].detail.contains("不在当前 Kimi 账号"))

        let offlineDev = KimiDevice(deviceID: "dev-1", alias: "Mac", status: "offline")
        let offline = build(meta: .success(goodMeta), devices: .success(KimiDeviceList(devices: [offlineDev], maxDevices: nil)))
        #expect(offline[3].kind == .failed)
        #expect(offline[3].detail.contains("不在线"))
        #expect(!offlineDev.isOnline)

        let queryFailedButMetaOK = build(meta: .success(goodMeta), devices: .failure(URLError(.timedOut)))
        #expect(queryFailedButMetaOK[3].kind == .ok)
        #expect(queryFailedButMetaOK[3].detail.contains("隧道已响应"))

        let queryFailedAndMetaFailed = build(meta: .failure(URLError(.timedOut)), devices: .failure(URLError(.timedOut)))
        #expect(queryFailedAndMetaFailed[3].kind == .pending)
    }

    @Test("WS 订阅层四分支与 meta 非网络 500 失败")
    func wsAndMetaBranches() {
        let base = KimiLiveStatus(openRequested: false, lastFrameAt: nil, subscriptionPending: false, subscriptionAcknowledged: false, lastError: nil)
        #expect(KimiLayerBuilder.build(
            metaResult: .success(goodMeta), devicesResult: .success(KimiDeviceList(devices: [onlineDevice])),
            deviceID: "dev-1", live: base
        )[5].kind == .failed)

        var l1 = base
        l1.openRequested = true
        let l1Report = KimiLayerBuilder.build(
            metaResult: .success(goodMeta), devicesResult: .success(KimiDeviceList(devices: [onlineDevice])),
            deviceID: "dev-1", live: l1
        )[5]
        #expect(l1Report.kind == .pending)
        #expect(l1Report.detail == "已发起连接，尚未收到服务端帧")

        var l2 = l1
        l2.lastFrameAt = Date()
        let l2Report = KimiLayerBuilder.build(
            metaResult: .success(goodMeta), devicesResult: .success(KimiDeviceList(devices: [onlineDevice])),
            deviceID: "dev-1", live: l2
        )[5]
        #expect(l2Report.kind == .pending)
        #expect(l2Report.detail.contains("待确认"))

        var l3 = l1
        l3.lastError = "握手失败：401"
        #expect(KimiLayerBuilder.build(
            metaResult: .success(goodMeta), devicesResult: .success(KimiDeviceList(devices: [onlineDevice])),
            deviceID: "dev-1", live: l3
        )[5].detail == "握手失败：401")

        let internalErr = build(meta: .failure(KimiError(code: 50000, message: "internal error", httpStatus: 500)))
        #expect(internalErr[4].kind == .failed)
        #expect(internalErr[4].detail.contains("internal error"))
    }

    @Test("第 7 层：电脑模型账号就绪/未就绪/拉取失败，独立入口与 build 追加")
    func modelAccountLayer() {
        let okManaged = KimiAuthServerStatus(modelsReady: true, providersCount: 1, managedProviderName: "kimi", managedProviderStatus: "authenticated")
        let okThirdParty = KimiAuthServerStatus(modelsReady: true, providersCount: 1, managedProviderStatus: nil)

        for status in [okManaged, okThirdParty] {
            let layer = KimiLayerBuilder.modelAccountLayer(authStatusResult: .success(status))
            #expect(layer.kind == .ok)
            #expect(layer.id == 6)
            #expect(!layer.needsRepair)
        }

        let badStatuses: [String?] = [nil, "expired", "revoked", "unauthenticated"]
        for st in badStatuses {
            // modelsReady == false 一律失败
            let notReady = KimiAuthServerStatus(modelsReady: false, providersCount: 1, managedProviderStatus: st)
            let layer = KimiLayerBuilder.modelAccountLayer(authStatusResult: .success(notReady))
            #expect(layer.kind == .failed, "status \(String(describing: st)) 应失败")
            #expect(layer.detail.contains("电脑端模型账号未就绪"))
            #expect(layer.detail.contains("请在电脑上重新登录 Kimi Code"))
        }

        // 即使 modelsReady 为 true，expired/revoked/unauthenticated 也判失败
        for st in ["expired", "revoked", "unauthenticated"] {
            let expired = KimiAuthServerStatus(modelsReady: true, providersCount: 1, managedProviderStatus: st)
            #expect(KimiLayerBuilder.modelAccountLayer(authStatusResult: .success(expired)).kind == .failed)
        }

        // 拉取失败 → pending
        let fetchFailed = KimiLayerBuilder.modelAccountLayer(authStatusResult: .failure(URLError(.timedOut)))
        #expect(fetchFailed.kind == .pending)

        // build 传 authStatus 追加第 7 层
        let seven = build(meta: .success(goodMeta), auth: okManaged)
        #expect(seven.count == 7)
        #expect(seven[6].kind == .ok)
        #expect(seven[6].title.contains("模型账号"))

        let sevenFail = build(meta: .success(goodMeta), auth: KimiAuthServerStatus(modelsReady: false, providersCount: 0, managedProviderStatus: "expired"))
        #expect(sevenFail.count == 7)
        #expect(sevenFail[6].kind == .failed)
        #expect(sevenFail[6].detail.contains("重新登录"))
    }

    @Test("KimiDevice / KimiDeviceList Codable 容错解码与编码")
    func deviceModelsCodable() throws {
        let json = #"""
        {"devices":[
          {"device_id":"d1","status":"online","platform":"darwin","client_version":"2.11.0","local_base_url":"http://127.0.0.1:8080"},
          {"id":"d2","alias":"备用机","status":"offline"},
          {"device_id":"abcdef123456","status":"online"}
        ],"max_devices":3}
        """#
        let list = try JSONDecoder().decode(KimiDeviceList.self, from: Data(json.utf8))
        #expect(list.devices.count == 3)
        #expect(list.maxDevices == 3)
        #expect(list.devices[0].deviceID == "d1")
        #expect(list.devices[0].isOnline)
        #expect(list.devices[0].id == "d1")
        #expect(list.devices[0].localBaseURL == "http://127.0.0.1:8080")
        #expect(list.devices[0].clientVersion == "2.11.0")
        #expect(!list.devices[0].alias.isEmpty)

        #expect(list.devices[1].deviceID == "d2")
        #expect(list.devices[1].alias == "备用机")
        #expect(!list.devices[1].isOnline)

        // 缺 status 默认 offline
        let noStatus = try JSONDecoder().decode(KimiDevice.self, from: Data(#"{"device_id":"dx"}"#.utf8))
        #expect(noStatus.status == "offline")
        #expect(!noStatus.isOnline)

        let encoded = try JSONEncoder().encode(list)
        let decoded = try JSONDecoder().decode(KimiDeviceList.self, from: encoded)
        #expect(decoded == list)
    }
}
