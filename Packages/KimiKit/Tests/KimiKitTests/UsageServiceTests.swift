import Foundation
import Testing
import KimiKit

private func k7JSONValue(_ object: Any) throws -> JSONValue {
    let data = try JSONSerialization.data(withJSONObject: object)
    return try JSONDecoder().decode(JSONValue.self, from: data)
}

private struct K7StubKAPUsageProvider: KimiKAPUsageProviding {
    let handler: @Sendable (String?) async throws -> JSONValue

    func fetchKAPUsageJSON(provider: String?) async throws -> JSONValue {
        try await handler(provider)
    }
}

private func k7DirectService(
    transport: K7TestTransport,
    credential: @escaping @Sendable (Bool) async throws -> String
) -> KimiUsageService {
    KimiUsageService(
        auth: k7IsolatedAuth(),
        httpTransport: transport,
        credentialProvider: credential
    )
}

private let k7NewSnakeBody = #"""
{"usages":{
  "limit_5h":{"used_ratio":0.42,"reset_time":"2026-12-11T15:00:00.000Z"},
  "limit_7d":{"used_ratio":"0.86","reset_time":"2026-12-15T00:00:00Z"},
  "limit_month_total":{"used_ratio":0.31,"reset_time":"2027-01-01T00:00:00Z"},
  "limit_month_code":{"used_ratio":0.18,"resetAt":"2027-01-02T00:00:00Z"}
}}
"""#

private func k7Window(_ id: String, _ fraction: Double) -> KimiUsageWindow {
    KimiUsageWindow(id: id, title: id, usedFraction: fraction, resetsAt: nil)
}

@Suite("K7 KimiUsageService 模型、直连与 KAP 用量")
struct UsageServiceTests {
    @Test("KimiUsageWindow 比例钳制与别名属性；KimiExtraUsage 格式化；Snapshot 窗口便捷查找")
    func displayModels() {
        let upper = k7Window("5h", 1.4)
        #expect(upper.usedFraction == 1)
        #expect(upper.usedRatio == 1)
        #expect(upper.clampedFraction == 1)
        let lower = k7Window("7d", -0.2)
        #expect(lower.usedFraction == 0)
        #expect(lower.usedRatio == 0)

        let cny = KimiExtraUsage(
            balanceCents: 1234,
            totalCents: 5000,
            monthlyChargeLimitEnabled: true,
            monthlyChargeLimitCents: 2000,
            monthlyUsedCents: 300
        )
        #expect(cny.currency == "CNY")
        #expect(cny.balanceText == "¥12.34")
        #expect(cny.totalText == "¥50.00")
        #expect(cny.monthlyChargeLimitText == "¥20.00")
        #expect(cny.monthlyUsedText == "¥3.00")

        let usd = KimiExtraUsage(balanceCents: 50, currency: "USD")
        #expect(usd.balanceText == "USD 0.50")
        #expect(usd.totalCents == nil)

        let snapshot = KimiUsageSnapshot(
            windows: [
                KimiUsageWindow(id: "5h", title: "5 小时额度", usedFraction: 0.1, resetsAt: nil),
                KimiUsageWindow(id: "7d", title: "7 天额度", usedFraction: 0.2, resetsAt: nil),
                KimiUsageWindow(id: "monthTotal", title: "月度总额度", usedFraction: 0.3, resetsAt: nil),
                KimiUsageWindow(id: "monthCode", title: "月度 Code 额度", usedFraction: 0.4, resetsAt: nil),
            ],
            extraUsage: cny
        )
        #expect(snapshot.fiveHour?.usedFraction == 0.1)
        #expect(snapshot.weekly?.usedFraction == 0.2)
        #expect(snapshot.monthTotal?.usedFraction == 0.3)
        #expect(snapshot.monthCode?.usedFraction == 0.4)
        #expect(snapshot.sourceDescription == "直连读取")
    }

    @Test("KimiUsageError 7 个 case 文案与 Feral 完全一致并支持 KimiError 桥接")
    func usageErrorMessagesAndBridge() {
        #expect(KimiUsageError.notLoggedIn.errorDescription == "登录 Kimi 后可查看用量。")
        #expect(KimiUsageError.unauthorized.errorDescription == "Kimi 登录已失效，请重新登录。")
        #expect(KimiUsageError.unsupported.errorDescription == "当前账号没有可显示的 Kimi Code 额度。")
        #expect(KimiUsageError.frozen.errorDescription == "本月额度已冻结，额度重置或升级后可恢复。")
        #expect(KimiUsageError.http(503).errorDescription == "读取 Kimi 用量失败（HTTP 503）。")
        #expect(KimiUsageError.invalidResponse.errorDescription == "Kimi 返回的用量数据看不懂，请稍后再试。")
        #expect(KimiUsageError.transport("超时").errorDescription == "读取 Kimi 用量失败：超时")

        #expect(KimiUsageError.mapped(from: KimiAuthError.notLoggedIn) == .notLoggedIn)
        #expect(KimiUsageError.mapped(from: KimiAuthError.unauthorized) == .unauthorized)
        #expect(KimiUsageError.mapped(from: KimiError(code: nil, message: "expired", httpStatus: 401, kind: .authExpired)) == .unauthorized)
        #expect(KimiUsageError.mapped(from: KimiError(code: nil, message: "old", kind: .unsupportedCapability)) == .unsupported)
        guard case .transport = KimiUsageError.mapped(from: URLError(.timedOut)) else {
            Issue.record("URLError 应桥接为 transport")
            return
        }
    }

    @Test("直连 snake_case 四窗口 limit_5h/limit_7d/limit_month_total/limit_month_code、reset_time/resetAt 与请求头 URL")
    func directSnakeCaseFourWindows() async throws {
        let transport = K7TestTransport { req in
            #expect(req.method == "GET")
            #expect(req.url.absoluteString == "https://api.kimi.com/coding/v1/usages")
            #expect(k7Header(req, "Authorization") == "Bearer access-token")
            #expect(k7Header(req, "Accept") == "application/json")
            return K7TestJSON.text(k7NewSnakeBody)
        }
        let service = k7DirectService(transport: transport) { _ in "access-token" }

        let snapshot = try await service.fetchDirect(region: .mainland)

        #expect(snapshot.windows.map(\.id) == ["5h", "7d", "monthTotal", "monthCode"])
        #expect(snapshot.windows.map(\.title) == ["5 小时额度", "7 天额度", "月度总额度", "月度 Code 额度"])
        #expect(snapshot.windows.map(\.usedFraction) == [0.42, 0.86, 0.31, 0.18])
        #expect(snapshot.windows.allSatisfy { $0.resetsAt != nil })
        #expect(snapshot.extraUsage == nil)
        #expect(snapshot.sourceDescription == "直连读取")
        #expect(snapshot.fiveHour?.resetsAt == snapshot.windows[0].resetsAt)
    }

    @Test("迁移 Feral legacy：usage 周额度 remaining 计算与 limits 严格 300 MINUTE 5 小时窗口匹配规则")
    func legacyWindowMatchingRules() async throws {
        let legacy = #"""
        {"usage":{"limit":"100","remaining":"75","resetTime":"2026-12-15T00:00:00Z"},
         "limits":[
           {"window":{"duration":300,"timeUnit":"TIME_UNIT_HOUR"},"detail":{"limit":100,"used":99}},
           {"window":{"duration":60,"timeUnit":"TIME_UNIT_MINUTE"},"detail":{"limit":100,"used":88}},
           {"window":{"duration":300,"timeUnit":"time_unit_minute"},"detail":{"limit":"200","used":"50","resetTime":"2026-12-11T15:00:00Z"}},
           {"window":{"duration":300,"timeUnit":"TIME_UNIT_MINUTE"},"detail":{"limit":100,"used":95}}
         ]}
        """#
        let transport = K7TestTransport { _ in K7TestJSON.text(legacy) }
        let service = k7DirectService(transport: transport) { _ in "token" }

        let snapshot = try await service.fetchDirect(region: .mainland)

        #expect(snapshot.windows.map(\.id) == ["5h", "7d"])
        #expect(snapshot.fiveHour?.usedFraction == 0.25)
        #expect(snapshot.fiveHour?.resetsAt != nil)
        #expect(snapshot.weekly?.usedFraction == 0.25)
        #expect(snapshot.weekly?.resetsAt != nil)
        #expect(snapshot.monthTotal == nil)
        #expect(snapshot.monthCode == nil)

        // 非正 limit 不可计算；remaining 超过 limit 时负比例钳制为 0。
        let edgeTransport = K7TestTransport { _ in
            K7TestJSON.text(#"{"usage":{"limit":100,"remaining":150},"limits":[{"window":{"duration":300,"timeUnit":"TIME_UNIT_MINUTE"},"detail":{"limit":0,"used":0}}]}"#)
        }
        let edge = try await k7DirectService(transport: edgeTransport) { _ in "token" }
            .fetchDirect(region: .mainland)
        #expect(edge.fiveHour == nil)
        #expect(edge.weekly?.usedFraction == 0)
    }

    @Test("迁移 Feral：新版优先旧版补缺、坏窗口只丢自己、比例钳制 0...1、字符串数字兼容")
    func legacyFallbackAndBadWindowIsolation() async throws {
        let mixed = #"""
        {"usages":{
            "limit_5h":{"used_ratio":0.1},
            "limit_7d":{"reset_time":"2026-12-15T00:00:00Z"},
            "limit_month_total":{"used_ratio":1.4},
            "limit_month_code":{"used_ratio":"-0.3"}
         },
         "usage":{"limit":100,"used":25},
         "limits":[{"window":{"duration":300,"timeUnit":"TIME_UNIT_MINUTE"},"detail":{"limit":100,"used":90}}]}
        """#
        let transport = K7TestTransport { _ in K7TestJSON.text(mixed) }
        let snapshot = try await k7DirectService(transport: transport) { _ in "token" }
            .fetchDirect(region: .mainland)

        #expect(snapshot.fiveHour?.usedFraction == 0.1)
        #expect(snapshot.weekly?.usedFraction == 0.25)
        #expect(snapshot.monthTotal?.usedFraction == 1)
        #expect(snapshot.monthCode?.usedFraction == 0)
        #expect(snapshot.monthCode?.title == "月度 Code 额度")

        let badOnly5h = K7TestTransport { _ in
            K7TestJSON.text(#"{"usages":{"limit_5h":{"used_ratio":"not-a-number"},"limit_7d":{"used_ratio":0.5},"limit_month_total":42}}"#)
        }
        let partial = try await k7DirectService(transport: badOnly5h) { _ in "token" }
            .fetchDirect(region: .mainland)
        #expect(partial.fiveHour == nil)
        #expect(partial.weekly?.usedFraction == 0.5)
        #expect(partial.monthTotal == nil)
        #expect(partial.windows.count == 1)
    }

    @Test("boosterWallet camelCase 与 booster_wallet 蛇形字段都解析到 extraUsage")
    func boosterFlatCamelAndSnake() async throws {
        let camel = K7TestTransport { _ in
            K7TestJSON.text(#"""
            {"usages":{"limit_5h":{"used_ratio":0.2}},
             "boosterWallet":{"balanceCents":1234,"totalCents":5000,"monthlyChargeLimitEnabled":true,"monthlyChargeLimitCents":2000,"monthlyUsedCents":100,"currency":"CNY"}}
            """#)
        }
        let s1 = try await k7DirectService(transport: camel) { _ in "token" }.fetchDirect(region: .mainland)
        #expect(s1.extraUsage?.balanceCents == 1234)
        #expect(s1.extraUsage?.totalCents == 5000)
        #expect(s1.extraUsage?.monthlyChargeLimitEnabled == true)
        #expect(s1.extraUsage?.monthlyChargeLimitCents == 2000)
        #expect(s1.extraUsage?.monthlyUsedCents == 100)
        #expect(s1.extraUsage?.balanceText == "¥12.34")

        let snake = K7TestTransport { _ in
            K7TestJSON.text(#"""
            {"usages":{"limit_5h":{"used_ratio":0.2}},
             "booster_wallet":{"balance_cents":"2345","total_cents":"6000","monthly_charge_limit_enabled":false,"monthly_charge_limit_cents":3000,"monthly_used_cents":"250","currency":"USD"}}
            """#)
        }
        let s2 = try await k7DirectService(transport: snake) { _ in "token" }.fetchDirect(region: .mainland)
        #expect(s2.extraUsage?.balanceCents == 2345)
        #expect(s2.extraUsage?.currency == "USD")
        #expect(s2.extraUsage?.monthlyChargeLimitEnabled == false)
        #expect(s2.extraUsage?.monthlyUsedCents == 250)
        #expect(s2.extraUsage?.balanceText == "USD 23.45")
    }

    @Test("兼容官方直连真实 boosterWallet 固定点嵌套结构（balance.amount/amountLeft 与 monthlyChargeLimit）")
    func boosterOfficialNestedShape() async throws {
        let transport = K7TestTransport { _ in
            K7TestJSON.text(#"""
            {"usages":{"limit_5h":{"used_ratio":0.2}},
             "boosterWallet":{
               "balance":{"type":"BOOSTER","amount":"5000000000","amountLeft":"2500000000"},
               "monthlyChargeLimit":{"priceInCents":10000,"currency":"USD"},
               "monthlyUsed":{"priceInCents":125,"currency":"USD"},
               "monthlyChargeLimitEnabled":true
             }}
            """#)
        }
        let snapshot = try await k7DirectService(transport: transport) { _ in "token" }
            .fetchDirect(region: .mainland)

        #expect(snapshot.extraUsage?.balanceCents == 2500)
        #expect(snapshot.extraUsage?.totalCents == 5000)
        #expect(snapshot.extraUsage?.monthlyChargeLimitCents == 10000)
        #expect(snapshot.extraUsage?.monthlyUsedCents == 125)
        #expect(snapshot.extraUsage?.currency == "USD")
        #expect(snapshot.extraUsage?.balanceText == "USD 25.00")

        let emptyWallet = K7TestTransport { _ in
            K7TestJSON.text(#"{"usages":{},"boosterWallet":{"balance":{"type":"BOOSTER","amount":0,"amountLeft":0}}}"#)
        }
        let emptySnapshot = try await k7DirectService(transport: emptyWallet) { _ in "token" }
            .fetchDirect(region: .mainland)
        #expect(emptySnapshot.extraUsage == nil)
    }

    @Test("401 触发 credentialProvider(forceRefresh: true) 一次并换新 Bearer 重试；二次 401 不再重试")
    func direct401RefreshOnce() async throws {
        let flags = K7Box<[Bool]>([])
        let counter = K7Box(0)
        let transport = K7TestTransport { req in
            counter.update { $0 += 1 }
            if counter.get == 1 {
                #expect(k7Header(req, "Authorization") == "Bearer stale")
                return K7TestJSON.text("expired", status: 401)
            }
            #expect(k7Header(req, "Authorization") == "Bearer fresh")
            return K7TestJSON.text(k7NewSnakeBody)
        }
        let service = k7DirectService(transport: transport) { force in
            flags.update { $0.append(force) }
            return force ? "fresh" : "stale"
        }

        let ok = try await service.fetchDirect(region: .mainland)
        #expect(ok.fiveHour?.usedFraction == 0.42)
        #expect(flags.get == [false, true])
        #expect(transport.requests.count == 2)

        flags.set([])
        counter.set(0)
        let always401 = K7TestTransport { _ in K7TestJSON.text("", status: 401) }
        let flags401 = K7Box<[Bool]>([])
        let service401 = k7DirectService(transport: always401) { force in
            flags401.update { $0.append(force) }
            return force ? "fresh" : "stale"
        }
        let error = await k7CaptureError { try await service401.fetchDirect(region: .mainland) }
        #expect(error as? KimiUsageError == .unauthorized)
        #expect(flags401.get == [false, true])
        #expect(always401.requests.count == 2)
        #expect(transport.requests.count == 2)
    }

    @Test("迁移 Feral 错误分支：403 access_terminated_error frozen、普通 403 unauthorized、404 unsupported、500 http、坏 JSON invalidResponse、网络 transport、未登录 notLoggedIn")
    func directErrorBranches() async throws {
        let frozenTransport = K7TestTransport { _ in
            K7TestJSON.text(#"{"error":{"message":"access terminated","type":"access_terminated_error"}}"#, status: 403)
        }
        let frozenFlags = K7Box<[Bool]>([])
        let frozenErr = await k7CaptureError {
            try await k7DirectService(transport: frozenTransport) { force in
                frozenFlags.update { $0.append(force) }
                return "token"
            }.fetchDirect(region: .mainland)
        }
        #expect(frozenErr as? KimiUsageError == .frozen)
        #expect(frozenFlags.get == [false])

        let plain403 = K7TestTransport { _ in K7TestJSON.text("forbidden", status: 403) }
        let plain403Err = await k7CaptureError {
            try await k7DirectService(transport: plain403) { _ in "token" }.fetchDirect(region: .mainland)
        }
        #expect(plain403Err as? KimiUsageError == .unauthorized)

        for (status, expected) in [(404, KimiUsageError.unsupported), (500, .http(500))] {
            let t = K7TestTransport { _ in K7TestJSON.text("", status: status) }
            let err = await k7CaptureError {
                try await k7DirectService(transport: t) { _ in "token" }.fetchDirect(region: .mainland)
            }
            #expect(err as? KimiUsageError == expected)
            #expect(t.requests.count == 1)
        }

        for badBody in ["not-json", "[]"] {
            let t = K7TestTransport { _ in K7TestJSON.text(badBody, status: 200) }
            let err = await k7CaptureError {
                try await k7DirectService(transport: t) { _ in "token" }.fetchDirect(region: .mainland)
            }
            #expect(err as? KimiUsageError == .invalidResponse)
        }

        let offline = K7TestTransport { _ -> KimiHTTPResponse in throw URLError(.timedOut) }
        let offlineErr = await k7CaptureError {
            try await k7DirectService(transport: offline) { _ in "token" }.fetchDirect(region: .mainland)
        }
        guard case .transport(let message)? = offlineErr as? KimiUsageError else {
            Issue.record("网络错误应映射 transport，实际 \(String(describing: offlineErr))")
            return
        }
        #expect(!message.isEmpty)

        let noAuthHTTP = K7TestTransport()
        let noAuthErr = await k7CaptureError {
            try await k7DirectService(transport: noAuthHTTP) { _ -> String in
                throw KimiAuthError.notLoggedIn
            }.fetchDirect(region: .mainland)
        }
        #expect(noAuthErr as? KimiUsageError == .notLoggedIn)
        #expect(noAuthHTTP.requests.isEmpty)
    }

    @Test("直连 global 区打 api.kimi.ai（支持显式 region 与 auth.currentRegion 默认）")
    func directGlobalOrigin() async throws {
        let explicitTransport = K7TestTransport { req in
            #expect(req.url.host == "api.kimi.ai")
            #expect(req.url.path == "/coding/v1/usages")
            return K7TestJSON.text(k7NewSnakeBody)
        }
        _ = try await k7DirectService(transport: explicitTransport) { _ in "token" }
            .fetchDirect(region: .global)
        #expect(explicitTransport.requests.count == 1)

        let defaultsSuite = "K7UsageGlobal.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: defaultsSuite)!
        defer { defaults.removePersistentDomain(forName: defaultsSuite) }
        let auth = KimiAuthStore(
            credentials: K7MemoryCredentialStore(k7FreshCredential(region: "global")),
            deviceID: "phone-k7",
            region: .global,
            userDefaults: defaults
        )
        let defaultRegionTransport = K7TestTransport { req in
            #expect(req.url.absoluteString == "https://api.kimi.ai/coding/v1/usages")
            return K7TestJSON.text(k7NewSnakeBody)
        }
        let service = KimiUsageService(
            auth: auth,
            httpTransport: defaultRegionTransport,
            credentialProvider: { _ in "at-global" }
        )
        _ = try await service.fetchDirect()
        _ = try await service.fetch(region: .global)
        #expect(defaultRegionTransport.requests.count == 2)
    }

    @Test("KAP 经 KimiHTTPClient/KimiRESTClient：camelCase limit5h/resetAt + monthCode + extraUsage 与 provider query")
    func kapCamelUsageOverHTTPClient() async throws {
        let transport = K7TestTransport { req in
            #expect(req.method == "GET")
            #expect(req.url.path == "/api/v1/oauth/usage")
            return K7TestJSON.ok([
                "kind": "ok",
                "quota": [
                    "usages": [
                        "limit5h": ["usedRatio": 0.3, "resetAt": "2030-01-01T00:00:00.000Z"],
                        "limit7d": ["used_ratio": 0.2, "reset_time": "2030-01-02T00:00:00Z"],
                        "monthTotal": ["usedRatio": 0.4],
                        "monthCode": ["usedRatio": 0.25, "resetAt": "2030-02-01T00:00:00Z"],
                    ],
                    "extraUsage": [
                        "balanceCents": 800,
                        "totalCents": 1000,
                        "monthlyChargeLimitEnabled": false,
                        "monthlyChargeLimitCents": NSNull(),
                        "monthlyUsedCents": 50,
                        "currency": "CNY",
                    ],
                ],
            ])
        }
        let httpClient = KimiHTTPClient(
            endpoint: KimiServerEndpoint(origin: "https://k7-kap.test", deviceID: nil, directToken: "tok"),
            transport: transport
        )
        let service = KimiUsageService(auth: k7IsolatedAuth(), httpTransport: K7TestTransport())

        let snapshot = try await service.fetchKAP(using: httpClient, provider: "kimi")
        #expect(snapshot.sourceDescription == "经电脑读取")
        #expect(snapshot.windows.map(\.id) == ["5h", "7d", "monthTotal", "monthCode"])
        #expect(snapshot.windows.map(\.usedFraction) == [0.3, 0.2, 0.4, 0.25])
        #expect(snapshot.fiveHour?.resetsAt != nil)
        #expect(snapshot.extraUsage?.balanceCents == 800)
        #expect(snapshot.extraUsage?.monthlyChargeLimitCents == nil)
        #expect(k7Query(try #require(transport.requests.first), "provider") == "kimi")

        let rest = KimiRESTClient(http: httpClient)
        let second = try await service.fetchKAP(kapClient: rest, provider: nil)
        #expect(second.windows.count == 4)
        #expect(transport.requests.count == 2)
        #expect(k7Query(transport.requests.last!, "provider") == nil)
    }

    @Test("KAP extraUsage null 为 nil、kind 缺失但 usages 存在可解析、kind ok 携带 errorCode 不误判失败")
    func kapCompatibilityShapes() async throws {
        let nullExtra: [String: Any] = [
            "kind": "ok",
            "quota": [
                "usages": ["monthCode": ["usedRatio": 0.25]],
                "extraUsage": NSNull(),
            ],
        ]
        let provider1 = K7StubKAPUsageProvider { _ in try k7JSONValue(nullExtra) }
        let s1 = try await KimiUsageService(auth: k7IsolatedAuth()).fetchKAP(kapClient: provider1)
        #expect(s1.windows.map(\.id) == ["monthCode"])
        #expect(s1.extraUsage == nil)

        let provider2 = K7StubKAPUsageProvider { _ in
            try k7JSONValue([
                "usages": ["limit5h": ["usedRatio": 0.66, "resetTime": "2030-01-01T00:00:00Z"]],
                "errorCode": "stale-hint-must-be-ignored",
            ])
        }
        let s2 = try await KimiUsageService(auth: k7IsolatedAuth()).fetchKAP(kapClient: provider2)
        #expect(s2.fiveHour?.usedFraction == 0.66)
        #expect(s2.fiveHour?.resetsAt != nil)
    }

    @Test("KAP kind:error 外层 code=0 也抛 KimiUsageError：401/403 unauthorized、404 unsupported、message 透传 transport")
    func kapKindErrorOuterCodeZero() async {
        let cases: [(payload: [String: Any], expected: KimiUsageError)] = [
            (["kind": "error", "status": 401, "message": "login expired", "errorCode": "auth"], .unauthorized),
            (["kind": "error", "status": 403, "message": "forbidden"], .unauthorized),
            (["kind": "error", "status": 404, "message": "no endpoint"], .unsupported),
            (["kind": "error", "status": 502, "message": "上游额度服务繁忙", "error_code": "upstream"], .transport("上游额度服务繁忙")),
            (["kind": "error", "message": "自定义错误说明", "error_code": "custom"], .transport("自定义错误说明")),
        ]

        for item in cases {
            let transport = K7TestTransport { _ in K7TestJSON.ok(item.payload) }
            let httpClient = KimiHTTPClient(
                endpoint: KimiServerEndpoint(origin: "https://k7-kap.test", deviceID: nil, directToken: "tok"),
                transport: transport
            )
            let err = await k7CaptureError {
                try await KimiUsageService(auth: k7IsolatedAuth()).fetchKAP(using: httpClient)
            }
            #expect(err as? KimiUsageError == item.expected, "payload: \(item.payload)")
            #expect(transport.requests.count == 1)
        }

        let nonDict = K7TestTransport { _ in K7TestJSON.ok("not-an-object") }
        let httpClient = KimiHTTPClient(
            endpoint: KimiServerEndpoint(origin: "https://k7-kap.test", deviceID: nil, directToken: "tok"),
            transport: nonDict
        )
        let invalidErr = await k7CaptureError { try await KimiUsageService(auth: k7IsolatedAuth()).fetchKAP(using: httpClient) }
        #expect(invalidErr as? KimiUsageError == .invalidResponse)
    }

    @Test("fetchPreferred：KAP 成功优先用 KAP 不碰直连；KAP 404 endpointUnavailable 与 kind:error 404 回退直连成功")
    func fetchPreferredPriorityAndFallback() async throws {
        let kapProvider = K7StubKAPUsageProvider { _ in
            try k7JSONValue([
                "kind": "ok",
                "quota": ["usages": ["limit5h": ["usedRatio": 0.12]]],
            ])
        }
        let directShouldNotRun = K7TestTransport { _ in K7TestJSON.text(k7NewSnakeBody) }
        let preferred = try await KimiUsageService(
            auth: k7IsolatedAuth(),
            httpTransport: directShouldNotRun,
            credentialProvider: { _ in "token" }
        ).fetchPreferred(kapClient: kapProvider, provider: nil, region: .mainland)
        #expect(preferred.sourceDescription == "经电脑读取")
        #expect(preferred.fiveHour?.usedFraction == 0.12)
        #expect(directShouldNotRun.requests.isEmpty)

        for mode in ["throwEndpoint", "kind404"] {
            let failingKAP = K7StubKAPUsageProvider { _ in
                if mode == "throwEndpoint" {
                    throw KimiError(code: nil, message: "Route not found", httpStatus: 404, kind: .endpointUnavailable)
                }
                return try k7JSONValue(["kind": "error", "status": 404, "message": "usage unsupported"])
            }
            let directTransport = K7TestTransport { req in
                #expect(req.url.host == "api.kimi.ai")
                return K7TestJSON.text(k7NewSnakeBody)
            }
            let snapshot = try await KimiUsageService(
                auth: k7IsolatedAuth(),
                httpTransport: directTransport,
                credentialProvider: { _ in "token" }
            ).fetchPreferred(kapClient: failingKAP, region: .global)
            #expect(snapshot.sourceDescription == "直连读取")
            #expect(snapshot.monthCode?.usedFraction == 0.18)
            #expect(directTransport.requests.count == 1)
        }
    }

    @Test("fetchPreferred：KAP 明确登录失效（.unauthorized / authExpired）不回退直连；直连 401 兜底优先级与非 auth 首错保留规则")
    func fetchPreferredAuthRulesAndBothFail() async {
        for errorMode in ["kind401", "thrownAuthError"] {
            let kap = K7StubKAPUsageProvider { _ in
                if errorMode == "thrownAuthError" {
                    throw KimiError(code: nil, message: "登录失效", httpStatus: 401, kind: .authExpired)
                }
                return try k7JSONValue(["kind": "error", "status": 401, "message": "unauthorized"])
            }
            let direct = K7TestTransport { _ in K7TestJSON.text(k7NewSnakeBody) }
            let err = await k7CaptureError {
                try await KimiUsageService(auth: k7IsolatedAuth(), httpTransport: direct, credentialProvider: { _ in "token" })
                    .fetchPreferred(kapClient: kap, region: .mainland)
            }
            #expect(err as? KimiUsageError == .unauthorized)
            #expect(direct.requests.isEmpty)
        }

        let kapNetworkFail = K7StubKAPUsageProvider { _ -> JSONValue in
            throw KimiUsageError.transport("KAP 网络抖动")
        }
        let direct500 = K7TestTransport { _ in K7TestJSON.text("server error", status: 500) }
        let firstErr = await k7CaptureError {
            try await KimiUsageService(auth: k7IsolatedAuth(), httpTransport: direct500, credentialProvider: { _ in "token" })
                .fetchPreferred(kapClient: kapNetworkFail, region: .mainland)
        }
        #expect(firstErr as? KimiUsageError == .transport("KAP 网络抖动"))

        let direct401 = K7TestTransport { _ in K7TestJSON.text("", status: 401) }
        let authErr = await k7CaptureError {
            try await KimiUsageService(auth: k7IsolatedAuth(), httpTransport: direct401, credentialProvider: { _ in "token" })
                .fetchPreferred(kapClient: kapNetworkFail, region: .mainland)
        }
        #expect(authErr as? KimiUsageError == .unauthorized)

        let nilKAPDirect = K7TestTransport { _ in K7TestJSON.text(k7NewSnakeBody) }
        let directOnly = try? await KimiUsageService(
            auth: k7IsolatedAuth(),
            httpTransport: nilKAPDirect,
            credentialProvider: { _ in "token" }
        ).fetchPreferred(kapClient: nil, region: .mainland)
        #expect(directOnly?.sourceDescription == "直连读取")
    }

    @Test("KAP kind 非 ok/error 且缺 usages 抛 invalidResponse；KAP 非业务 KimiError 保留原错误类型")
    func kapInvalidAndTransportPassthrough() async {
        let badKind = K7StubKAPUsageProvider { _ in try k7JSONValue(["kind": "weird"]) }
        let badErr = await k7CaptureError { try await KimiUsageService(auth: k7IsolatedAuth()).fetchKAP(kapClient: badKind) }
        #expect(badErr as? KimiUsageError == .invalidResponse)

        let endpointDown = K7StubKAPUsageProvider { _ -> JSONValue in
            throw KimiError(code: nil, message: "endpoint down", httpStatus: 404, kind: .endpointUnavailable)
        }
        let passthrough = await k7CaptureError { try await KimiUsageService(auth: k7IsolatedAuth()).fetchKAP(kapClient: endpointDown) }
        #expect((passthrough as? KimiError)?.kind == .endpointUnavailable)
    }
}

@Suite("K7 配额重置卡")
struct QuotaResetCardTests {
    private static let endpoint = KimiServerEndpoint(
        origin: "https://k7-cards.test",
        deviceID: nil,
        directToken: "tok"
    )

    private func makeHTTP(transport: K7TestTransport) -> KimiHTTPClient {
        KimiHTTPClient(endpoint: Self.endpoint, transport: transport)
    }

    private func gates(_ version: String?) -> KimiGates {
        KimiGates(capabilities: nil, serverVersion: version)
    }

    private func cardDict(
        id: String = "card-1",
        name: String = "月度重置卡",
        status: String = "available"
    ) -> [String: Any] {
        [
            "id": id,
            "card_name": name,
            "status": status,
            "expired_at": "2030-01-31T23:59:59Z",
            "used_at": status == "used" ? "2026-12-20T10:00:00Z" : NSNull(),
        ]
    }

    @Test("KimiQuotaCardEligibility 全 reason 中文文案与 usable 优先规则、模型字段")
    func eligibilityReasonTexts() {
        let expected: [(String, String)] = [
            ("none", "可使用"),
            ("not_paid_member", "当前不是付费会员，无法使用重置卡"),
            ("no_quota_used", "当前额度尚未消耗，无需重置"),
            ("card_expired", "重置卡已过期"),
            ("card_used", "重置卡已使用"),
            ("processing", "正在处理上一笔重置请求，请稍候"),
            ("unspecified", "当前不可使用重置卡"),
        ]
        for (reason, text) in expected {
            let e = KimiQuotaCardEligibility(
                usable: reason == "none",
                reason: reason,
                isLegacyPlan: true,
                resetCode5h: true,
                resetCode7d: false
            )
            #expect(e.reasonText == text, "reason=\(reason)")
            #expect(e.isLegacyPlan)
            #expect(e.resetCode5h)
            #expect(!e.resetCode7d)
        }
        #expect(KimiQuotaCardEligibility(usable: false, reason: "brand_new_server_reason").reasonText == "当前不可使用重置卡")
        #expect(KimiQuotaCardEligibility(usable: false, reason: "none").reasonText == "当前不可使用重置卡")
    }

    @Test("canUseQuotaResetCards == false 时三个接口全部本地抛 unsupportedCapability 且零 HTTP 请求")
    func gateBlocksWithoutHTTP() async {
        let transport = K7TestTransport()
        let kap = makeHTTP(transport: transport)
        let service = KimiUsageService(auth: k7IsolatedAuth())
        let oldGates = gates("2.10.9")

        let e1 = await k7CaptureError {
            try await service.listQuotaResetCards(kap: kap, gates: oldGates)
        }
        let e2 = await k7CaptureError {
            try await service.quotaCardEligibility(kap: kap, cardID: "c1", gates: oldGates)
        }
        let e3 = await k7CaptureError {
            try await service.useQuotaResetCard(kap: kap, cardID: "c1", gates: oldGates)
        }

        for error in [e1, e2, e3] {
            #expect((error as? KimiError)?.isUnsupportedCapability == true)
            #expect((error as? KimiError)?.kind == .unsupportedCapability)
        }
        #expect(transport.requests.isEmpty)

        // KimiRESTClient 自带 meta.gates 重载同样零请求拦截。
        let rest = KimiRESTClient(
            http: kap,
            initialMeta: KimiMeta(product: "kimi-code-cli", serverVersion: "2.10.2")
        )
        let r1 = await k7CaptureError { try await service.listQuotaResetCards(client: rest) }
        let r2 = await k7CaptureError { try await service.quotaCardEligibility(client: rest, cardID: "c1") }
        let r3 = await k7CaptureError { try await service.useQuotaResetCard(client: rest, cardID: "c1") }
        #expect((r1 as? KimiError)?.isUnsupportedCapability == true)
        #expect((r2 as? KimiError)?.isUnsupportedCapability == true)
        #expect((r3 as? KimiError)?.isUnsupportedCapability == true)
        #expect(transport.requests.isEmpty)
    }

    @Test("listQuotaResetCards 蛇形 available_cards/history_cards/card_name/expired_at 解析、分页 query 与 error_code 非判据")
    func listCardsDecodingAndQuery() async throws {
        let transport = K7TestTransport { req in
            #expect(req.method == "GET")
            #expect(req.url.path == "/api/v1/oauth/quota-reset-cards")
            #expect(k7Query(req, "page_size") == "20")
            #expect(k7Query(req, "page_token") == "page-token-1")
            #expect(k7Query(req, "language") == "zh")
            return K7TestJSON.ok([
                "kind": "ok",
                "available_cards": [self.cardDict(id: "a1", name: "五小时重置卡", status: "available")],
                "history_cards": [self.cardDict(id: "h1", name: "已用重置卡", status: "used")],
                "next_page_token": "page-token-2",
                // 即便出现 error_code，kind != error 就不是失败判据
                "error_code": "ignored_hint",
            ])
        }
        let page = try await KimiUsageService(auth: k7IsolatedAuth()).listQuotaResetCards(
            kap: makeHTTP(transport: transport),
            pageSize: 20,
            pageToken: "page-token-1",
            language: "zh",
            gates: gates("2.11.0")
        )

        #expect(page.availableCards.count == 1)
        #expect(page.availableCards.first?.cardName == "五小时重置卡")
        #expect(page.availableCards.first?.status == "available")
        #expect(page.availableCards.first?.expiredAt != nil)
        #expect(page.availableCards.first?.usedAt == nil)
        #expect(page.historyCards.count == 1)
        #expect(page.historyCards.first?.cardName == "已用重置卡")
        #expect(page.historyCards.first?.usedAt != nil)
        #expect(page.nextPageToken == "page-token-2")
    }

    @Test("quotaCardEligibility 解析 is_legacy_plan/reset_code_5h/7d、路径正确、kind 缺失但 usable 存在兼容")
    func eligibilityDecoding() async throws {
        let transport = K7TestTransport { req in
            #expect(req.url.path == "/api/v1/oauth/quota-reset-cards/c1/eligibility")
            #expect(k7Query(req, "language") == "zh")
            return K7TestJSON.ok([
                "kind": "ok",
                "usable": false,
                "reason": "card_used",
                "is_legacy_plan": true,
                "reset_code_5h": false,
                "reset_code_7d": true,
            ])
        }
        let service = KimiUsageService(auth: k7IsolatedAuth())
        let result = try await service.quotaCardEligibility(
            kap: makeHTTP(transport: transport),
            cardID: "c1",
            language: "zh",
            gates: gates("2.11.0")
        )
        #expect(!result.usable)
        #expect(result.reason == "card_used")
        #expect(result.reasonText == "重置卡已使用")
        #expect(result.isLegacyPlan)
        #expect(!result.resetCode5h)
        #expect(result.resetCode7d)

        // kind 缺失但 usable 存在也按 usable 解析
        let noKindTransport = K7TestTransport { _ in
            K7TestJSON.ok(["usable": true, "reason": "none"])
        }
        let noKind = try await service.quotaCardEligibility(
            kap: makeHTTP(transport: noKindTransport),
            cardID: "c2",
            gates: gates("2.11.1")
        )
        #expect(noKind.usable)
        #expect(noKind.reasonText == "可使用")
    }

    @Test("useQuotaResetCard 路径段精确为 /use 无冒号、无 ::、无 %3A、无双重 /api/v1，解 card 与 quota_refreshed")
    func useCardPathAndOKResult() async throws {
        let transport = K7TestTransport { req in
            #expect(req.method == "POST")
            #expect(req.url.path == "/api/v1/oauth/quota-reset-cards/c1/use")
            let path = URLComponents(url: req.url, resolvingAgainstBaseURL: false)?.percentEncodedPath ?? ""
            #expect(path == "/api/v1/oauth/quota-reset-cards/c1/use")
            #expect(!path.contains("::"))
            #expect(!path.contains("%3A"))
            #expect(!path.contains("/api/v1/api/v1"))
            #expect(k7BodyDict(req)?["language"] as? String == "zh")
            return K7TestJSON.ok([
                "kind": "ok",
                "card": self.cardDict(id: "c1", name: "重置卡", status: "used"),
                "quota_refreshed": true,
            ])
        }
        let result = try await KimiUsageService(auth: k7IsolatedAuth()).useQuotaResetCard(
            kap: makeHTTP(transport: transport),
            cardID: "c1",
            language: "zh",
            gates: gates("2.11.0")
        )
        #expect(result.card.id == "c1")
        #expect(result.card.cardName == "重置卡")
        #expect(result.card.status == "used")
        #expect(result.quotaRefreshed)
        #expect(transport.requests.count == 1)
    }

    @Test("三个重置卡接口 kind:error 在 code=0 下都抛含 data.message 的错误（兼容 error_code/errorCode，message 原样）")
    func kindErrorMessageOnAllThree() async {
        let expectedMessage = "当前套餐不支持使用这张重置卡"
        let transport = K7TestTransport { req in
            let errorCodeKey = req.url.path.hasSuffix("/use") ? "errorCode" : "error_code"
            return K7TestJSON.ok([
                "kind": "error",
                "message": expectedMessage,
                errorCodeKey: "not_paid_member",
            ])
        }
        let kap = makeHTTP(transport: transport)
        let service = KimiUsageService(auth: k7IsolatedAuth())
        let g = gates("2.11.0")

        let errors = [
            await k7CaptureError { try await service.listQuotaResetCards(kap: kap, gates: g) },
            await k7CaptureError { try await service.quotaCardEligibility(kap: kap, cardID: "c1", gates: g) },
            await k7CaptureError { try await service.useQuotaResetCard(kap: kap, cardID: "c1", gates: g) },
        ]
        for error in errors {
            #expect(error != nil)
            #expect(error?.localizedDescription == expectedMessage || error?.localizedDescription.contains(expectedMessage) == true)
        }
        #expect(transport.requests.count == 3)
    }

    @Test("kind:ok 但关键结构缺失抛 KimiError invalidResponse 而不是伪造卡片")
    func malformedOKPayloadRejected() async {
        let transport = K7TestTransport { req in
            if req.method == "POST" {
                return K7TestJSON.ok(["kind": "ok", "quota_refreshed": true])
            }
            return K7TestJSON.ok(["kind": "ok"])
        }
        let kap = makeHTTP(transport: transport)
        let service = KimiUsageService(auth: k7IsolatedAuth())
        let g = gates("2.11.0")

        // 列表缺 available_cards/history_cards 时宽容给空数组；use 缺 card 必须抛 invalidResponse。
        let useError = await k7CaptureError {
            try await service.useQuotaResetCard(kap: kap, cardID: "c1", gates: g)
        }
        #expect((useError as? KimiError)?.kind == .invalidResponse)
    }

    @Test("eligibility 服务端未知 reason 按官方规则归一化为 unspecified / none，camelCase 分页字段兼容")
    func unknownReasonNormalizationAndCamelPageFields() async throws {
        let transport = K7TestTransport { req in
            if req.url.path.hasSuffix("/eligibility") {
                let reasonObj: [String: Any] = req.url.path.contains("c-ok")
                    ? ["kind": "ok", "usable": true, "reason": "future_unknown_reason"]
                    : ["kind": "ok", "usable": false, "reason": "future_unknown_reason"]
                return K7TestJSON.ok(reasonObj)
            }
            return K7TestJSON.ok([
                "kind": "ok",
                "availableCards": [self.cardDict(id: "camel-1")],
                "historyCards": [],
            ])
        }
        let service = KimiUsageService(auth: k7IsolatedAuth())
        let kap = makeHTTP(transport: transport)
        let g = gates("2.11.0")

        let badReason = try await service.quotaCardEligibility(kap: kap, cardID: "c-bad", gates: g)
        #expect(badReason.reason == "unspecified")
        #expect(badReason.reasonText == "当前不可使用重置卡")

        let okReason = try await service.quotaCardEligibility(kap: kap, cardID: "c-ok", gates: g)
        #expect(okReason.reason == "none")
        #expect(okReason.reasonText == "可使用")

        let page = try await service.listQuotaResetCards(kap: kap, gates: g)
        #expect(page.availableCards.map(\.id) == ["camel-1"])
    }

    @Test("gates 参数前置重载与 KimiRESTClient using 重载可直接调用并走 K4 路由")
    func labelOrderOverloadsAndRESTClient() async throws {
        let transport = K7TestTransport { req in
            switch (req.method, req.url.path) {
            case ("GET", "/api/v1/oauth/quota-reset-cards"):
                return K7TestJSON.ok(["kind": "ok", "available_cards": [], "history_cards": []])
            case ("GET", "/api/v1/oauth/quota-reset-cards/c1/eligibility"):
                return K7TestJSON.ok(["kind": "ok", "usable": true, "reason": "none"])
            case ("POST", "/api/v1/oauth/quota-reset-cards/c1/use"):
                return K7TestJSON.ok(["kind": "ok", "card": self.cardDict(id: "c1", status: "used"), "quota_refreshed": false])
            default:
                return K7TestJSON.response(["message": "not found"], status: 404)
            }
        }
        let kap = makeHTTP(transport: transport)
        let service = KimiUsageService(auth: k7IsolatedAuth())
        let g = gates("2.12.0")

        _ = try await service.listQuotaResetCards(kap: kap, gates: g, pageSize: 50)
        _ = try await service.quotaCardEligibility(kap: kap, cardID: "c1", gates: g, language: "zh")
        _ = try await service.useQuotaResetCard(kap: kap, cardID: "c1", gates: g, language: "zh")

        let rest = KimiRESTClient(http: kap, initialMeta: KimiMeta(serverVersion: "2.11.0"))
        _ = try await service.listQuotaResetCards(using: rest)
        _ = try await service.quotaCardEligibility(using: rest, cardID: "c1")
        _ = try await service.useQuotaResetCard(using: rest, cardID: "c1")
        #expect(transport.requests.count == 6)
    }
}
