import CryptoKit
import Foundation
import KimiKit
import Testing

@testable import Feral

// MARK: - K15 shared helpers

private func k15Auth(
    region: KimiRegion = .mainland,
    credential: KimiCredential? = testKimiCredential()
) -> KimiAuthStore {
    let suite = "feral.k15.auth.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    defaults.set(region.rawValue, forKey: KimiAuthStore.regionDefaultsKey)
    return KimiAuthStore(
        http: TestKimiAuthHTTP(),
        credentials: TestKimiCredentialStore(credential),
        deviceID: "test-device",
        userDefaults: defaults
    )
}

private func k15Client(
    server: RemoteServer = testKimiServer(),
    auth: KimiAuthStore? = nil,
    transport: (any KimiTransport)? = nil,
    defaults: UserDefaults? = nil
) -> KimiBridgeClient {
    KimiBridgeClient(
        server: server,
        auth: auth ?? k15Auth(),
        session: MockRemoteServer.session(),
        transport: transport ?? FakeKimiTransport(),
        defaults: defaults ?? UserDefaults(suiteName: "feral.k15.client.\(UUID().uuidString)")!
    )
}

private func k15MetaResponse(
    version: String = "2.11.0",
    product: String = "kimi-code-cli",
    homeDir: String? = nil,
    capabilities: String = #"{"feedback":true,"mcp":true,"session_wait":true}"#
) -> Data {
    let home = homeDir.map { #","home_dir":"\#($0)""# } ?? ""
    return Data(#"""
    {"code":0,"data":{"product":"\#(product)","server_version":"\#(version)","kimi_agent_protocol_version":"1.0.0","capabilities":\#(capabilities)\#(home)}}
    """#.utf8)
}

private func k15JSONBody(_ request: URLRequest?) -> [String: Any]? {
    guard let data = MockRemoteServer.body(of: request) else { return nil }
    return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
}

private func k15Query(_ request: URLRequest?, _ name: String) -> String? {
    guard let url = request?.url else { return nil }
    return URLComponents(url: url, resolvingAgainstBaseURL: false)?
        .queryItems?.first(where: { $0.name == name })?.value
}

private func k15Sha256(_ text: String) -> String {
    SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
}

private final class K15DeviceLoader: KimiDeviceLoading, @unchecked Sendable {
    var result: Result<KimiDeviceList, any Error> = .success(KimiDeviceList(devices: []))
    private(set) var calls = 0
    func devices() async throws -> KimiDeviceList {
        calls += 1
        return try result.get()
    }
}

private final class K15ServerBox: @unchecked Sendable {
    var servers: [RemoteServer]
    init(_ servers: [RemoteServer]) { self.servers = servers }
}

private final class K15Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var valueStorage = 0
    func increment() -> Int {
        lock.lock()
        defer { lock.unlock() }
        valueStorage += 1
        return valueStorage
    }
    var value: Int {
        lock.lock()
        defer { lock.unlock() }
        return valueStorage
    }
}

// MARK: - Item 1 Global region

@Suite("K15 全球区与账号区域", .serialized)
struct RemoteKimiRegionK15Tests {
    @Test("QR .ai 识别 global 与 sessionID 深链，区域文案映射")
    func qrRegionAndDeepLinkParse() {
        let globalLink = "https://code-rc.kimi.ai/devices/d1/sessions/s123?rc=1"
        let qr = KimiRemoteQR.decode(globalLink)
        #expect(qr?.deviceID == "d1")
        #expect(qr?.sessionID == "s123")
        #expect(KimiRegionSupport.region(forQRText: globalLink) == .global)

        let mainlandLink = "https://code-rc.kimi.com/devices/d2/sessions/s9"
        #expect(KimiRemoteQR.decode(mainlandLink)?.sessionID == "s9")
        #expect(KimiRegionSupport.region(forQRText: mainlandLink) == .mainland)
        #expect(KimiRegionSupport.region(forQRText: "not a kimi qr") == nil)

        #expect(KimiRegionSupport.region(forServerURL: "https://code-rc.kimi.ai") == .global)
        #expect(KimiRegionSupport.region(forServerURL: "https://code-rc.kimi.com") == .mainland)
        #expect(KimiRegionSupport.displayName(.mainland) == "中国大陆")
        #expect(KimiRegionSupport.displayName(.global) == "Global（国际区）")
        #expect(KimiRegionSupport.globalLoginRequiredMessage.contains("Global"))
        #expect(KimiRegionSupport.globalLoginRequiredMessage.contains("国际区"))

        // 扫码状态机在登录前保留 pendingSessionID，取用一次后清空
        var pairing = KimiQRPairingSession()
        let wait = pairing.handleScan(globalLink, loggedIn: false)
        #expect(wait == .waitForLogin(deviceID: "d1", sessionID: "s123"))
        #expect(pairing.pendingSessionID == "s123")
        let first = pairing.takePendingTargetAfterLogin()
        #expect(first?.deviceID == "d1")
        #expect(first?.sessionID == "s123")
        #expect(pairing.pendingDeviceID == nil)
        #expect(pairing.pendingSessionID == nil)
        #expect(pairing.takePendingTargetAfterLogin() == nil)
        let direct = pairing.handleScan(globalLink, loggedIn: true)
        #expect(direct == .connect(deviceID: "d1", sessionID: "s123"))
    }

    @Test(".ai server 的桥接 HTTP 请求打到 code-rc.kimi.ai")
    func bridgeRequestsUseGlobalRelayOrigin() async throws {
        MockRemoteServer.respond { request in
            #expect(request.url?.host == "code-rc.kimi.ai")
            return (200, k15MetaResponse(version: "2.11.0"))
        }
        let server = RemoteServer(
            id: "kimi-dev-1", name: "Mac", url: KimiRegion.global.relayOrigin,
            token: "", provider: .kimiCode, deviceID: "dev-1"
        )
        let client = k15Client(server: server)
        let info = try await client.info(server: server, url: server.url)

        #expect(info.version == "2.11.0")
        let request = try #require(MockRemoteServer.lastRequest)
        #expect(request.url?.host == "code-rc.kimi.ai")
        #expect(request.url?.path.hasPrefix("/devices/dev-1/api/v1/meta") == true)
    }

    @Test("直连用量跟随 auth 当前 region 并使用 api.kimi.ai")
    func directUsageFollowsAuthRegion() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockKimiUsageURLProtocol.self]
        MockKimiUsageURLProtocol.respond(sequence: [
            (200, #"{"usages":{"limit_month_code":{"used_ratio":0.25},"limit_5h":{"used_ratio":0.1}}}"#),
        ])
        let auth = k15Auth(region: .global)
        let client = KimiUsageClient(
            session: URLSession(configuration: config),
            credential: { _ in "token" },
            auth: auth
        )
        let snapshot = try await client.fetchSnapshot()
        #expect(snapshot.monthCode?.usedFraction == 0.25)
        #expect(MockKimiUsageURLProtocol.requests.first?.url?.host == "api.kimi.ai")
    }
}

// MARK: - Item 2 Device management

@Suite("K15 设备管理安全与别名", .serialized)
@MainActor
struct RemoteKimiDeviceAdminK15Tests {
    @Test("别名 trim 与 1–50 字符校验")
    func aliasValidation() {
        #expect((try? KimiDeviceAdminPolicy.validatedAlias("  MacBook  ").get()) == "MacBook")
        #expect((try? KimiDeviceAdminPolicy.validatedAlias("A").get()) == "A")
        #expect((try? KimiDeviceAdminPolicy.validatedAlias(String(repeating: "a", count: 50)).get()) != nil)
        if case .failure(let error) = KimiDeviceAdminPolicy.validatedAlias("   ") {
            #expect(error.message == "名称长度需在 1–50 个字符之间")
        } else {
            Issue.record("空别名应失败")
        }
        if case .failure = KimiDeviceAdminPolicy.validatedAlias(String(repeating: "a", count: 51)) {
        } else {
            Issue.record("51 字别名应失败")
        }
    }

    @Test("当前连接设备不可移除/停用，非当前设备允许")
    func currentDeviceProtection() async {
        #expect(!KimiDeviceAdminPolicy.canRemove(deviceID: "d1", currentDeviceID: "d1"))
        #expect(!KimiDeviceAdminPolicy.canRemove(deviceID: " d1 ", currentDeviceID: "d1"))
        #expect(KimiDeviceAdminPolicy.canRemove(deviceID: "d2", currentDeviceID: "d1"))
        #expect(KimiDeviceAdminPolicy.canRemove(deviceID: "d2", currentDeviceID: nil))

        let loader = K15DeviceLoader()
        loader.result = .success(KimiDeviceList(devices: [
            KimiDevice(deviceID: "d1", alias: "Mac", status: "online"),
            KimiDevice(deviceID: "d2", alias: "Studio", status: "online"),
        ]))
        let deleteCalls = K15Counter()
        let store = KimiDeviceStore(
            client: loader,
            renameDevice: { _, _ in },
            deleteDevice: { _ in _ = deleteCalls.increment() },
            deactivateDevice: { _ in _ = deleteCalls.increment() }
        )
        await store.load()

        let removedSelf = await store.removeDevice(deviceID: "d1", currentDeviceID: "d1")
        #expect(!removedSelf)
        #expect(deleteCalls.value == 0)
        #expect(store.actionError == KimiDeviceAdminPolicy.currentDeviceProtectedMessage)
        let deactivatedSelf = await store.deactivateDevice(deviceID: "d1", currentDeviceID: "d1")
        #expect(!deactivatedSelf)
        #expect(deleteCalls.value == 0)
    }

    @Test("重命名成功刷新列表并同步本地 server 名称；失败不发请求保留原名")
    func renameSyncsSavedServer() async {
        let loader = K15DeviceLoader()
        loader.result = .success(KimiDeviceList(devices: [
            KimiDevice(deviceID: "d1", alias: "Old", status: "online"),
        ]))
        let saved = K15ServerBox([
            RemoteServer(
                id: "kimi-d1", name: "Old", url: KimiRelay.origin, token: "",
                provider: .kimiCode, deviceID: "d1"
            )
        ])
        final class Calls: @unchecked Sendable {
            var aliases: [String] = []
        }
        let calls = Calls()
        let store = KimiDeviceStore(
            client: loader,
            loadServers: { saved.servers },
            saveServers: { saved.servers = $0 },
            renameDevice: { id, alias in
                #expect(id == "d1")
                calls.aliases.append(alias)
            },
            deleteDevice: { _ in },
            deactivateDevice: { _ in }
        )
        await store.load()

        let ok = await store.renameDevice(deviceID: "d1", alias: "  New Name  ")
        #expect(ok)
        #expect(calls.aliases == ["New Name"])
        #expect(store.devices.first?.alias == "New Name")
        #expect(saved.servers.first?.name == "New Name")

        let bad = await store.renameDevice(deviceID: "d1", alias: "  ")
        #expect(!bad)
        #expect(calls.aliases == ["New Name"])
        #expect(store.devices.first?.alias == "New Name")
        #expect(store.actionError != nil)
    }

    @Test("移除非当前设备后刷新列表并清理本地配对记录")
    func removeOtherDeviceSyncsSavedServers() async {
        let loader = K15DeviceLoader()
        loader.result = .success(KimiDeviceList(devices: [
            KimiDevice(deviceID: "d1", alias: "Mac", status: "online"),
            KimiDevice(deviceID: "d2", alias: "Gone", status: "online"),
        ]))
        let saved = K15ServerBox([
            RemoteServer(
                id: "kimi-d1", name: "Mac", url: KimiRelay.origin, token: "",
                provider: .kimiCode, deviceID: "d1"
            ),
            RemoteServer(
                id: "kimi-d2", name: "Gone", url: KimiRelay.origin, token: "",
                provider: .kimiCode, deviceID: "d2"
            ),
        ])
        let deleted = K15Counter()
        let store = KimiDeviceStore(
            client: loader,
            loadServers: { saved.servers },
            saveServers: { saved.servers = $0 },
            renameDevice: { _, _ in },
            deleteDevice: { id in
                #expect(id == "d2")
                _ = deleted.increment()
                loader.result = .success(KimiDeviceList(devices: [
                    KimiDevice(deviceID: "d1", alias: "Mac", status: "online"),
                ]))
            },
            deactivateDevice: { _ in }
        )
        await store.load()

        let removed = await store.removeDevice(deviceID: "d2", currentDeviceID: "d1")
        #expect(removed)
        #expect(deleted.value == 1)
        #expect(store.devices.map(\.deviceID) == ["d1"])
        #expect(saved.servers.map(\.id) == ["kimi-d1"])
    }
}

// MARK: - Item 3 Usage and quota cards

private func k15UsageSnapshot(extra: Bool = true) -> KimiUsageSnapshot {
        KimiUsageSnapshot(
            windows: [
                KimiUsageWindow(id: "5h", title: "5 小时额度", usedFraction: 0.2, resetsAt: nil),
                KimiUsageWindow(id: "7d", title: "7 天额度", usedFraction: 0.3, resetsAt: nil),
                KimiUsageWindow(id: "monthTotal", title: "月度总额度", usedFraction: 0.4, resetsAt: nil),
                KimiUsageWindow(id: "monthCode", title: "月度 Code 额度", usedFraction: 0.5, resetsAt: nil),
            ],
            extraUsage: extra ? KimiExtraUsage(balanceCents: 1234, totalCents: 2000, currency: "CNY") : nil,
            sourceDescription: "经电脑读取"
        )
}

@Suite("K15 用量面板与配额重置卡", .serialized)
struct RemoteKimiUsageAndQuotaK15Tests {
    @Test("monthCode 窗口与加油包余额映射到通用订阅视图")
    func mapsMonthCodeAndExtraUsage() throws {
        let availability = KimiSubscriptionSource.mappedAvailability(snapshot: k15UsageSnapshot())
        guard case .available(let mapped) = availability else {
            Issue.record("应当可用")
            return
        }
        #expect(mapped.windows.map(\.title) == ["5 小时", "本周", "本月", "月度 Code 额度"])
        #expect(mapped.windows.last?.usedFraction == 0.5)
        #expect(mapped.extraLines.first?.title == "加油包余额")
        #expect(mapped.extraLines.first?.value == "¥12.34")
        #expect(mapped.extraLines.first?.detail?.contains("¥20.00") == true)
        #expect(mapped.sourceDescription == "经电脑读取")
    }

    @Test("优先走已连接 Kimi 电脑 KAP，失败回退直连并带 server region")
    func kapPreferredThenFallbackToDirect() async throws {
        let server = RemoteServer(
            id: "kimi-d1", name: "Mac", url: KimiRegion.global.relayOrigin, token: "",
            provider: .kimiCode, deviceID: "d1"
        )
        let directCalls = K15Counter()
        final class Recorder: @unchecked Sendable {
            var kapCalls = 0
        }
        let recorder = Recorder()

        // 1) KAP 成功：直连不应被调用
        let preferred = KimiSubscriptionSource(
            client: KimiUsageClient(credential: { _ in
                _ = directCalls.increment()
                throw KimiAuthError.notLoggedIn
            }),
            kapServerProvider: { server },
            kapUsageLoader: { s in
                #expect(s.id == server.id)
                recorder.kapCalls += 1
                return k15UsageSnapshot()
            }
        )
        let preferredResult = try await preferred.loadSubscriptionUsage()
        guard case .available(let preferredSnapshot) = preferredResult else {
            Issue.record("KAP 应成功")
            return
        }
        #expect(preferredSnapshot.windows.last?.title == "月度 Code 额度")
        #expect(recorder.kapCalls == 1)
        #expect(directCalls.value == 0)

        // 2) KAP 失败：回退直连（用 Mock 返回空窗口 -> unsupported 可验证确实发起了直连）
        let fallback = KimiSubscriptionSource(
            client: KimiUsageClient(
                session: {
                    let config = URLSessionConfiguration.ephemeral
                    config.protocolClasses = [MockKimiUsageURLProtocol.self]
                    return URLSession(configuration: config)
                }(),
                credential: { _ in
                    _ = directCalls.increment()
                    return "token"
                }
            ),
            kapServerProvider: { server },
            kapUsageLoader: { _ in throw KimiUsageError.transport("kap down") }
        )
        MockKimiUsageURLProtocol.respond(sequence: [(200, #"{"usages":{"limit_5h":{"used_ratio":0.1}}}"#)])
        let fallbackResult = try await fallback.loadSubscriptionUsage()
        guard case .available(let fallbackSnapshot) = fallbackResult else {
            Issue.record("回退直连应成功")
            return
        }
        #expect(fallbackSnapshot.windows.map(\.title) == ["5 小时"])
        #expect(directCalls.value == 1)
        #expect(MockKimiUsageURLProtocol.requests.first?.url?.host == "api.kimi.ai")
    }

    @Test("配额重置卡入口仅在在线电脑且 gates ≥ 2.11 时显示")
    func quotaCardAvailabilityGates() async {
        let old = RemoteServer(
            id: "kimi-old", name: "Old 2.10.2", url: KimiRelay.origin, token: "",
            provider: .kimiCode, deviceID: "d-old"
        )
        let newer = RemoteServer(
            id: "kimi-new", name: "New 2.11", url: KimiRelay.origin, token: "",
            provider: .kimiCode, deviceID: "d-new"
        )
        let gates: [String: KimiGates] = [
            old.id: KimiGates(capabilities: nil, serverVersion: "2.10.2"),
            newer.id: KimiGates(capabilities: nil, serverVersion: "2.11.0"),
        ]

        let hiddenForOld = await KimiQuotaResetCardAvailability.resolve(
            servers: [old],
            onlineDeviceIDs: { _ in ["d-old"] },
            gatesProvider: { gates[$0.id] }
        )
        #expect(hiddenForOld == nil)

        let host = await KimiQuotaResetCardAvailability.resolve(
            servers: [old, newer],
            onlineDeviceIDs: { _ in ["d-old", "d-new"] },
            gatesProvider: { gates[$0.id] }
        )
        #expect(host?.server.id == newer.id)
        #expect(host?.displayName == "New 2.11")

        let offline = await KimiQuotaResetCardAvailability.resolve(
            servers: [newer],
            onlineDeviceIDs: { _ in [] },
            gatesProvider: { gates[$0.id] }
        )
        #expect(offline == nil)
        #expect(KimiQuotaResetCardAvailability.hint(displayName: "New 2.11")
            == "通过 New 2.11 查询，需电脑 Kimi Code ≥ 2.11")
        #expect(KimiQuotaCardPresentation.statusLabel(card: KimiQuotaResetCard(
            id: "c1", cardName: "重置卡", status: "available"
        ), isAvailable: true) == "可使用")
        #expect(KimiQuotaCardPresentation.statusLabel(card: KimiQuotaResetCard(
            id: "c2", cardName: "重置卡", status: "used"
        ), isAvailable: false) == "已使用")
        let refreshed = KimiQuotaResetUseResult(
            card: KimiQuotaResetCard(id: "c1", cardName: "卡", status: "used"), quotaRefreshed: true
        )
        #expect(KimiQuotaCardPresentation.useResultMessage(refreshed) == "额度已重置")
        let stale = KimiQuotaResetUseResult(
            card: KimiQuotaResetCard(id: "c1", cardName: "卡", status: "used"), quotaRefreshed: false
        )
        #expect(KimiQuotaCardPresentation.useResultMessage(stale).contains("已使用"))
    }
}

// MARK: - Item 4 AGENTS.md, diagnostics, MCP

@Suite("K15 AGENTS.md 编辑与诊断 MCP", .serialized)
@MainActor
struct RemoteKimiSettingsAndDiagnosticsK15Tests {
    private func meta(homeDir: String = "/home/kimi") -> KimiMeta {
        KimiMeta(
            product: "kimi-code-cli",
            serverVersion: "2.11.0",
            kimiAgentProtocolVersion: "1.0.0",
            homeDir: homeDir
        )
    }

    @Test("AGENTS.md PUT 原文 text/plain、revision 为 64 位 SHA-256，412 为可识别冲突")
    func agentsMDSaveAndConflict() async throws {
        let original = "旧全局指令\n第二行"
        var uploadedBody = Data()
        MockRemoteServer.respond { request in
            let path = request.url?.path ?? ""
            if path.hasSuffix("/api/v1/fs:content"), request.httpMethod == "GET" {
                return (200, Data(original.utf8))
            }
            if path.hasSuffix("/api/v1/fs:content"), request.httpMethod == "PUT" {
                uploadedBody = MockRemoteServer.body(of: request) ?? Data()
                return (200, Data(#"{"code":0,"data":{"revision":"deadbeef"}}"#.utf8))
            }
            return (500, Data())
        }
        let server = testKimiServer()
        let client = k15Client(server: server)
        await client.setMeta(meta())

        let loaded = try await client.globalAgentsMD(server: server)
        #expect(loaded.path == "/home/kimi/AGENTS.md")
        #expect(loaded.content == original)
        #expect(loaded.revision == k15Sha256(original))
        #expect(loaded.revision.count == 64)

        let newRevision = try await client.saveGlobalAgentsMD(
            server: server, path: loaded.path, content: "新全局指令", revision: loaded.revision
        )
        #expect(newRevision == "deadbeef")
        let putRequest = try #require(MockRemoteServer.lastRequest)
        #expect(putRequest.httpMethod == "PUT")
        #expect(putRequest.url?.path.hasSuffix("/api/v1/fs:content") == true)
        #expect(k15Query(putRequest, "path") == "/home/kimi/AGENTS.md")
        #expect(k15Query(putRequest, "revision") == loaded.revision)
        #expect(k15Query(putRequest, "revision")?.range(of: #"^[0-9a-f]{64}$"#, options: .regularExpression) != nil)
        #expect(putRequest.value(forHTTPHeaderField: "Content-Type")?.contains("text/plain") == true)
        #expect(String(decoding: uploadedBody, as: UTF8.self) == "新全局指令")

        MockRemoteServer.respond { request in
            if request.url?.path.hasSuffix("/api/v1/fs:content") == true {
                return (412, Data(#"{"code":41201,"msg":"file changed"}"#.utf8))
            }
            return (500, Data())
        }
        do {
            _ = try await client.saveGlobalAgentsMD(
                server: server, path: loaded.path, content: "冲突文本", revision: loaded.revision
            )
            Issue.record("412 应抛冲突错误")
        } catch {
            #expect(KimiAgentsMDSupport.isConflict(error))
            #expect(KimiAgentsMDSupport.errorMessage(error).contains("修改"))
        }
        #expect(KimiAgentsMDSupport.conflictMessage == "文件在电脑上已被其它进程修改")
        #expect(!KimiAgentsMDSupport.isConflict(KimiError(code: 500, message: "boom", httpStatus: 500)))
        #expect(KimiAgentsMDSupport.footer.contains("所有 Kimi Code 会话共享"))
    }

    @Test("诊断构建包含电脑模型账号就绪层，过期给出明确提示")
    func diagnosticsModelAccountLayer() {
        let live = KimiLiveStatus(
            openRequested: true, lastFrameAt: Date(),
            subscriptionPending: false, subscriptionAcknowledged: true, lastError: nil
        )
        let device = KimiDevice(deviceID: "d1", alias: "Mac", status: "online")
        let notReady = KimiAuthServerStatus(
            modelsReady: false, providersCount: 0, managedProviderName: nil, managedProviderStatus: nil
        )
        let built = KimiLayerBuilder.build(
            metaResult: .success(meta()),
            devicesResult: .success(KimiDeviceList(devices: [device])),
            deviceID: "d1",
            live: live,
            authStatus: notReady
        )
        #expect(built.count == 7)
        let layer = try! #require(built.last)
        #expect(layer.id == KimiLayerBuilder.modelAccountLayerID)
        #expect(layer.title == "电脑模型账号就绪")
        #expect(layer.kind == .failed)
        #expect(layer.detail.contains("未就绪") || layer.detail.contains("重新登录"))

        let expired = KimiAuthServerStatus(
            modelsReady: true, providersCount: 1,
            managedProviderName: "kimi-code", managedProviderStatus: "expired"
        )
        let expiredLayer = RemoteKimiDiagnosticsPresentation.modelAccountReport(.success(expired))
        #expect(expiredLayer.kind == .failed)
        #expect(expiredLayer.detail.contains("过期"))

        let ready = KimiAuthServerStatus(
            modelsReady: true, providersCount: 1,
            managedProviderName: "kimi-code", managedProviderStatus: "authenticated"
        )
        let okLayer = RemoteKimiDiagnosticsPresentation.modelAccountReport(.success(ready))
        #expect(okLayer.kind == .ok)
        #expect(RemoteKimiDiagnosticsPresentation.modelAccountReport(.failure(URLError(.timedOut))).kind == .pending)
    }

    @Test("MCP 状态文案不冒充 connected，40945/40946 文案与 scope target 正确")
    func mcpStatusAndErrors() {
        #expect(KimiMCPSupport.statusLabel("configured") == "已启用（配置）")
        #expect(KimiMCPSupport.statusLabel("disabled") == "已停用")
        #expect(KimiMCPSupport.statusLabel("unknown") == "状态未知")
        let connectedLabel = KimiMCPSupport.statusLabel("connected")
        #expect(!connectedLabel.contains("已连接"))
        #expect(connectedLabel == "已启用（配置）")

        let global = KimiMCPSupport.target(scope: "global", projectID: nil)
        #expect(global["scope"] as? String == "global")
        #expect(global["project_id"] == nil)
        let project = KimiMCPSupport.target(scope: "project", projectID: "w1")
        #expect(project["scope"] as? String == "project")
        #expect(project["project_id"] as? String == "w1")

        let readOnly = KimiError(code: 40945, message: "read only", httpStatus: 400)
        #expect(KimiMCPSupport.errorMessage(for: readOnly, entry: nil) == KimiMCPSupport.readOnlyMessage)
        #expect(KimiMCPSupport.readOnlyMessage.contains("插件"))
        let untrusted = KimiError(code: 40946, message: "untrusted", httpStatus: 400)
        #expect(KimiMCPSupport.errorMessage(for: untrusted, entry: nil) == KimiMCPSupport.needsTrustMessage)
        #expect(KimiMCPSupport.errorMessage(
            for: KimiError(code: 500, message: "boom", httpStatus: 500), entry: nil
        ) == "boom")
        #expect(KimiMCPSupport.successNotice == "已更新配置，重载会话或新开会话后生效")

        let entry = KimiMCPEntry(
            name: "exa", source: "project", scope: "project", transport: "http",
            summary: "", enabled: true, editable: true, managed: false,
            projectId: "w1"
        )
        #expect(KimiMCPSupport.target(for: entry)["project_id"] as? String == "w1")
    }
}

// MARK: - Item 6 Worktree

@Suite("K15 Worktree 纯逻辑与协议", .serialized)
@MainActor
struct RemoteKimiWorktreeK15Tests {
    private func branch(
        _ name: String, remoteRef: String? = nil
    ) -> KimiGitBranch {
        KimiGitBranch(name: name, committedAt: nil, remoteRef: remoteRef)
    }

    @Test("Worktree 文案、失败原因、held prompt 与分支条件映射")
    func worktreePresentationMapping() throws {
        #expect(KimiWorktreePresentation.stepTitle("fetch") == "拉取远端代码")
        #expect(KimiWorktreePresentation.stepTitle("create") == "创建工作树目录")
        #expect(KimiWorktreePresentation.stepTitle("changes") == "带入本地改动")
        #expect(KimiWorktreePresentation.stepTitle("include") == "复制包含文件")
        #expect(KimiWorktreePresentation.stepTitle("prune") == "清理记录")
        #expect(KimiWorktreePresentation.failureText(KimiWorktreeFailure(kind: "fetch_failed")) == "拉取远端失败")
        #expect(KimiWorktreePresentation.failureText(KimiWorktreeFailure(kind: "fetch_timeout")) == "拉取远端超时")
        #expect(KimiWorktreePresentation.failureText(KimiWorktreeFailure(kind: "disk_full")) == "磁盘空间不足")
        #expect(KimiWorktreePresentation.failureText(KimiWorktreeFailure(kind: "create_failed")) == "工作树创建失败")
        let conflict = KimiWorktreeFailure(
            kind: "conflict", conflictFiles: ["a.swift", "b.swift", "c.swift", "d.swift"]
        )
        let conflictText = try #require(KimiWorktreePresentation.failureText(conflict))
        #expect(conflictText.contains("本地改动与远端冲突"))
        #expect(conflictText.contains("a.swift"))
        #expect(!conflictText.contains("d.swift"))
        #expect(KimiWorktreePresentation.unavailableMessage("repo_subdirectory")
            .contains("不是 Git 根目录"))
        #expect(KimiWorktreePresentation.unavailableMessage("not_git_repo").contains("不是 Git"))

        let held = KimiWorktreeHeldPrompt(
            promptId: "p1",
            failure: nil,
            content: [
                .object(["type": .string("text"), "text": .string("帮我改代码")]),
                .string("第二段"),
            ]
        )
        let worktree = KimiWorktreeState(
            path: "/repo/.worktrees/x", branch: "kimi/1224-abcd", missing: false,
            setup: KimiWorktreeSetup(status: "running", steps: [
                KimiWorktreeStep(kind: "fetch", state: "running"),
                KimiWorktreeStep(kind: "create", state: "pending"),
            ]),
            heldPrompt: held
        )
        #expect(KimiWorktreePresentation.isRunning(worktree))
        #expect(KimiWorktreePresentation.runningStepTitle(worktree) == "拉取远端代码")
        #expect(KimiWorktreePresentation.heldPromptText(held) == "帮我改代码\n第二段")
        #expect(KimiWorktreePresentation.heldPromptNotice(worktree)?.contains("挂起") == true)
        let heldFailure = KimiWorktreeHeldPrompt(
            promptId: "p2", failure: KimiWorktreeHeldFailure(code: 40943, msg: "失败原因")
        )
        #expect(KimiWorktreePresentation.heldPromptFailureText(heldFailure) == "失败原因")
        #expect(KimiWorktreePresentation.isHeldPromptFailed(heldFailure))

        let missing = KimiWorktreeState(path: "/repo/wt", missing: true)
        #expect(KimiWorktreePresentation.isMissing(missing))
        #expect(KimiWorktreePresentation.statusTitle(missing) == "工作树目录不存在")

        let branches = KimiGitBranches(
            isRepo: true, headBranch: "main", dirty: true, remotes: ["origin"],
            branches: [branch("main", remoteRef: "origin/main"), branch("dev")]
        )
        #expect(KimiWorktreePresentation.defaultBranch(branches) == "main")
        #expect(KimiWorktreePresentation.canUseRemote(branches, branch: "main"))
        #expect(!KimiWorktreePresentation.canUseRemote(branches, branch: "dev"))
        #expect(KimiWorktreePresentation.canIncludeLocalChanges(branches, branch: "main"))
        #expect(!KimiWorktreePresentation.canIncludeLocalChanges(branches, branch: "dev"))

        let request = try #require(KimiWorktreePresentation.worktreeRequest(
            branches: branches, branch: "main", useRemote: true, includeLocalChanges: true
        ))
        #expect(request.sourceBranch == "main")
        #expect(request.useRemote == true)
        #expect(request.includeLocalChanges == true)
        // dev 不能带本地改动也不能 use_remote，自动收敛为 false
        let devRequest = try #require(KimiWorktreePresentation.worktreeRequest(
            branches: branches, branch: "dev", useRemote: true, includeLocalChanges: true
        ))
        #expect(devRequest.sourceBranch == "dev")
        #expect(devRequest.useRemote == false)
        #expect(devRequest.includeLocalChanges == false)
        #expect(KimiWorktreePresentation.worktreeRequest(
            branches: KimiGitBranches(isRepo: false), branch: "", useRemote: false, includeLocalChanges: false
        ) == nil)

        let inspection = KimiWorktreeInspection(
            path: "/repo/wt", branch: "kimi/x", uncommittedFiles: 3, unpushedCommits: 2,
            sessions: [
                KimiWorktreeSessionRef(id: "s1", title: "A", archived: false, busy: true),
                KimiWorktreeSessionRef(id: "s2", title: "B", archived: false, busy: false),
            ]
        )
        #expect(KimiWorktreePresentation.isInUseByOtherSessions(inspection, sessionID: "s1"))
        #expect(KimiWorktreePresentation.isInUseByOtherSessions(inspection, sessionID: "s2"))
        let soloInspection = KimiWorktreeInspection(
            path: "/repo/wt", branch: "kimi/x", uncommittedFiles: 0, unpushedCommits: 0,
            sessions: [KimiWorktreeSessionRef(id: "s2", title: "B", archived: false, busy: false)]
        )
        #expect(!KimiWorktreePresentation.isInUseByOtherSessions(soloInspection, sessionID: "s2"))
        #expect(KimiWorktreePresentation.riskLines(inspection).contains { $0.contains("未提交") })
        #expect(KimiWorktreePresentation.riskLines(inspection).contains { $0.contains("未推送") })
    }

    @Test("创建 worktree 会话一次提交完整 worktree body")
    func createWorktreeBody() async throws {
        MockRemoteServer.respond { request in
            switch request.url?.path ?? "" {
            case let p where p.hasSuffix("/api/v1/workspaces"):
                return (200, Data(#"{"code":0,"data":{"items":[{"id":"w1","root":"/repo","name":"Repo"}]}}"#.utf8))
            case let p where p.hasSuffix("/api/v1/sessions"):
                return (200, Data(#"{"code":0,"data":{"id":"s-new","workspace_id":"w1","cwd":"/repo","title":"","worktree":{"path":"/repo/.wt","branch":"kimi/1224-abcd","setup":{"status":"running"}}}}"#.utf8))
            default:
                return (500, Data())
            }
        }
        let server = testKimiServer()
        let client = k15Client(server: server)
        await client.setMeta(testKimiMeta(version: "2.9.0"))
        let created = try await client.createSessionInWorkspace(
            server: server, workspaceID: "w1", directory: "/repo", title: "新会话",
            model: nil, thinking: nil, planMode: nil, swarmMode: nil,
            worktree: KimiWorktreeRequest(
                sourceBranch: "main", includeLocalChanges: true, useRemote: true
            )
        )
        #expect(created.id == "s-new")
        #expect(created.worktreeDetail?.setup?.status == "running")
        #expect(created.worktreeDetail?.branch == "kimi/1224-abcd")

        let createRequest = try #require(MockRemoteServer.requests.last { $0.url?.path.hasSuffix("/api/v1/sessions") == true })
        #expect(createRequest.httpMethod == "POST")
        let body = try #require(k15JSONBody(createRequest))
        let worktree = try #require(body["worktree"] as? [String: Any])
        #expect(worktree["source_branch"] as? String == "main")
        #expect(worktree["use_remote"] as? Bool == true)
        #expect(worktree["include_local_changes"] as? Bool == true)
        #expect(body["workspace_id"] as? String == "w1")
    }

    @Test("worktree setup running 时 Stop 调 worktree:cancel 而非 :cancel")
    func stopPrioritizesWorktreeCancel() async throws {
        let sessionJSON = #"""
        {"code":0,"data":{"id":"s1","workspace_id":"w1","cwd":"/repo","title":"W","worktree":{"path":"/repo/.wt","branch":"kimi/x","setup":{"status":"running","steps":[{"kind":"fetch","state":"running"}]}}}}
        """#
        let stoppedJSON = #"""
        {"code":0,"data":{"id":"s1","workspace_id":"w1","cwd":"/repo","title":"W","worktree":{"path":"/repo/.wt","branch":"kimi/x","setup":{"status":"stopped"}}}}
        """#
        MockRemoteServer.respond { request in
            let path = request.url?.path ?? ""
            if path.hasSuffix("/api/v1/meta") { return (200, k15MetaResponse(version: "2.11.0")) }
            if path.hasSuffix("/api/v1/workspaces") { return (200, Data(#"{"code":0,"data":{"items":[]}}"#.utf8)) }
            if path.hasSuffix("/api/v1/sessions/s1/worktree:cancel") { return (200, Data(stoppedJSON.utf8)) }
            if path.hasSuffix("/api/v1/sessions/s1:cancel") { return (200, Data(#"{"code":0,"data":{"cancelled":false}}"#.utf8)) }
            if path.hasSuffix("/api/v1/sessions") {
                return (200, Data(#"{"code":0,"data":{"items":[{"id":"s1","workspace_id":"w1","cwd":"/repo","title":"W","worktree":{"path":"/repo/.wt","branch":"kimi/x","setup":{"status":"running","steps":[{"kind":"fetch","state":"running"}]}}}]}}"#.utf8))
            }
            if path.hasSuffix("/api/v1/sessions/s1") { return (200, Data(sessionJSON.utf8)) }
            if path.hasSuffix("/api/v1/models") { return (200, Data(#"{"code":0,"data":{"items":[]}}"#.utf8)) }
            if path.hasSuffix("/api/v1/sessions/s1/prompts") { return (200, Data(#"{"code":0,"data":{"active":null,"queued":[]}}"#.utf8)) }
            if path.hasSuffix("/api/v1/sessions/s1/agents/main/turns") { return (200, Data(#"{"code":0,"data":{"turns":[],"has_more":false}}"#.utf8)) }
            if path.hasSuffix("/api/v1/sessions/s1/interactions") { return (200, Data(#"{"code":0,"data":{"items":[]}}"#.utf8)) }
            return (200, Data(#"{"code":0,"data":{}}"#.utf8))
        }
        let server = testKimiServer()
        let api = k15Client(server: server)
        let cache = RemoteCache(root: FileManager.default.temporaryDirectory
            .appendingPathComponent("feral-k15-wt-\(UUID().uuidString)"))
        let store = RemoteMonitorStore(
            server: server, api: api, cache: cache,
            defaults: UserDefaults(suiteName: "feral.k15.wt.\(UUID().uuidString)")!,
            persistServer: { _ in }, sleep: { _ in }
        )
        await store.connect()
        await store.select("s1")
        #expect(store.selectedSession?.worktreeDetail?.setup?.status == "running")
        await store.stop()

        let paths = MockRemoteServer.requests.map { $0.url?.path ?? "" }
        #expect(paths.contains { $0.hasSuffix("/api/v1/sessions/s1/worktree:cancel") })
        #expect(!paths.contains { $0.hasSuffix("/api/v1/sessions/s1:cancel") })
        #expect(store.selectedSession?.worktreeDetail?.setup?.status == "stopped")
    }

    @Test("held/queued prompt 计入已送达清 outbox，不触发重试")
    func heldPromptQueuedDoesNotRetry() async throws {
        MockRemoteServer.respond { request in
            let path = request.url?.path ?? ""
            if path.hasSuffix("/api/v1/meta") { return (200, k15MetaResponse(version: "2.11.0")) }
            if path.hasSuffix("/api/v1/workspaces") { return (200, Data(#"{"code":0,"data":{"items":[]}}"#.utf8)) }
            if path.hasSuffix("/api/v1/sessions") {
                return (200, Data(#"{"code":0,"data":{"items":[{"id":"s1","workspace_id":"w1","cwd":"/repo","title":"W"}]}}"#.utf8))
            }
            if path.hasSuffix("/api/v1/sessions/s1") {
                return (200, Data(#"{"code":0,"data":{"id":"s1","workspace_id":"w1","cwd":"/repo","title":"W"}}"#.utf8))
            }
            if path.hasSuffix("/api/v1/models") { return (200, Data(#"{"code":0,"data":{"items":[]}}"#.utf8)) }
            if path.hasSuffix("/api/v1/sessions/s1/prompts") {
                return (200, Data(#"{"code":0,"data":{"active":null,"queued":[]}}"#.utf8))
            }
            if path.hasSuffix("/api/v1/sessions/s1/agents/main/turns") {
                return (200, Data(#"{"code":0,"data":{"turns":[],"has_more":false}}"#.utf8))
            }
            if path.contains("/prompts/") {
                return (200, Data(#"{"code":0,"data":{"prompt_id":"msg_q","status":"queued","accepted_as":"queue"}}"#.utf8))
            }
            return (200, Data(#"{"code":0,"data":{}}"#.utf8))
        }
        let server = testKimiServer()
        let api = k15Client(server: server)
        let cache = RemoteCache(root: FileManager.default.temporaryDirectory
            .appendingPathComponent("feral-k15-held-\(UUID().uuidString)"))
        let store = RemoteMonitorStore(
            server: server, api: api, cache: cache,
            defaults: UserDefaults(suiteName: "feral.k15.held.\(UUID().uuidString)")!,
            persistServer: { _ in }, sleep: { _ in },
            outboxRetryDelays: [0.01, 0.01, 0.01]
        )
        await store.connect()
        await store.select("s1")
        await store.sendDraft(RemoteSendDraft(sessionID: "s1", text: "继续改"))

        #expect(store.outbox.isEmpty)
        let promptRequests = MockRemoteServer.requests.filter {
            $0.url?.path.contains("/prompts/") == true && $0.httpMethod == "PUT"
        }
        #expect(promptRequests.count == 1)
        try? await _Concurrency.Task.sleep(for: .milliseconds(120))
        let promptRequestsAfter = MockRemoteServer.requests.filter {
            $0.url?.path.contains("/prompts/") == true && $0.httpMethod == "PUT"
        }
        #expect(promptRequestsAfter.count == 1)
        #expect(store.inbox.contains { $0.id == "msg_q" })
    }

    @Test("inspect 与删除 worktree 会话请求路径和 body 正确，含 failed outcome")
    func worktreeInspectAndDelete() async throws {
        MockRemoteServer.respond { request in
            let path = request.url?.path ?? ""
            if path.hasSuffix("/api/v1/worktrees:inspect") {
                return (200, Data(#"""
                {"code":0,"data":{"items":[{"path":"/repo/.wt","branch":"kimi/x","uncommitted_files":2,"unpushed_commits":1,"sessions":[{"id":"s1","title":"W","archived":false,"busy":false}]}],"errors":[]}}
                """#.utf8))
            }
            if path.hasSuffix("/api/v1/sessions/s1:delete") {
                return (200, Data(#"{"code":0,"data":{"deleted":true,"worktree":{"outcome":"failed","reason":"busy"}}}"#.utf8))
            }
            return (500, Data())
        }
        let server = testKimiServer()
        let client = k15Client(server: server)
        await client.setMeta(testKimiMeta(version: "2.9.0"))

        let items = try await client.inspectWorktrees(server: server, paths: ["/repo/.wt"])
        #expect(items.first?.uncommittedFiles == 2)
        let inspectBody = try #require(k15JSONBody(MockRemoteServer.lastRequest))
        #expect((inspectBody["paths"] as? [String]) == ["/repo/.wt"])

        let outcome = try await client.deleteSessionWithWorktree(
            server: server, sessionID: "s1", removeWorktree: true, deleteBranch: true
        )
        #expect(outcome == "failed")
        let deleteBody = try #require(k15JSONBody(MockRemoteServer.lastRequest))
        #expect(deleteBody["remove_worktree"] as? Bool == true)
        #expect(deleteBody["delete_branch"] as? Bool == true)

        _ = try await client.deleteSessionWithWorktree(
            server: server, sessionID: "s1", removeWorktree: false, deleteBranch: false
        )
        let keepBody = try #require(k15JSONBody(MockRemoteServer.lastRequest))
        #expect(keepBody["remove_worktree"] as? Bool == false)
        #expect(keepBody["delete_branch"] as? Bool == false)
    }

    @Test("WS session updated 同步 worktreeDetail 与 cwd，旧缓存 JSON 兼容新增字段")
    func sessionUpsertUpdatesWorktreeAndCwd() async throws {
        let api = FakeRemoteAPI()
        api.infoHandler = { _, _ in
            RemoteServerInfo(
                version: "2.11.0", pid: nil, urls: nil,
                product: "kimi-code-cli", kapVersion: "1.0.0"
            )
        }
        api.sessionsHandler = { _ in [] }
        api.eventsHandler = { _ in AsyncThrowingStream { _ in } }
        let store = RemoteMonitorStore(
            server: testKimiServer(), api: api,
            cache: RemoteCache(root: FileManager.default.temporaryDirectory
                .appendingPathComponent("feral-k15-upsert-\(UUID().uuidString)")),
            defaults: UserDefaults(suiteName: "feral.k15.upsert.\(UUID().uuidString)")!,
            persistServer: { _ in }, sleep: { _ in }
        )
        await store.connect()
        let worktree = KimiWorktreeState(
            path: "/repo/.wt", branch: "kimi/x", missing: false,
            setup: KimiWorktreeSetup(status: "running")
        )
        var session = RemoteSession(
            id: "s1", projectID: "w1", title: "W", directory: "/repo",
            updatedAt: Date(), idleMilliseconds: nil, viewedMilliseconds: nil,
            model: nil, parentID: nil, worktreeDetail: worktree
        )
        store.handle(.sessionUpserted(session))
        #expect(store.sessions.first?.worktreeDetail?.setup?.status == "running")
        session.directory = "/repo/.wt"
        session.worktreeDetail = KimiWorktreeState(
            path: "/repo/.wt", branch: "kimi/x", missing: false,
            setup: KimiWorktreeSetup(status: "ready")
        )
        store.handle(.sessionUpserted(session))
        #expect(store.sessions.first?.directory == "/repo/.wt")
        #expect(store.sessions.first?.worktreeDetail?.setup?.status == "ready")

        let mapped = KimiBridgeMapper.session(KimiSession(
            id: "s2", workspaceId: "w1", cwd: "/repo/.wt", title: "Mapped",
            worktree: session.worktreeDetail
        ))
        #expect(mapped.directory == "/repo/.wt")
        #expect(mapped.worktreeDetail?.setup?.status == "ready")

        // 旧缓存 JSON 无 worktreeDetail 字段仍可解码
        let legacy = #"""
        {"id":"old","projectID":"p","title":"Old","directory":"/a","updatedAt":0,"idleMilliseconds":null,"viewedMilliseconds":null,"model":null,"parentID":null}
        """#
        let decoded = try JSONDecoder().decode(RemoteSession.self, from: Data(legacy.utf8))
        #expect(decoded.worktreeDetail == nil)
        let encoded = try JSONEncoder().encode(session)
        let roundTrip = try JSONDecoder().decode(RemoteSession.self, from: encoded)
        #expect(roundTrip.worktreeDetail?.setup?.status == "ready")
    }
}
