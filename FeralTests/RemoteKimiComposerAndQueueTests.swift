import Foundation
import KimiKit
import Testing

@testable import Feral

// MARK: - Pure command router / menu

@Suite("K11 Kimi 命令解析与菜单", .serialized)
struct RemoteKimiCommandRouterTests {
    private func skill(_ name: String, source: String = "project", path: String? = nil) -> KimiSkill {
        KimiSkill(
            name: name,
            description: "\(name) desc",
            path: path ?? "/repo/.kimi/skills/\(name)/SKILL.md",
            source: source
        )
    }

    @Test("/compact、/plan、/undo、/fork、/reload、/btw 解析")
    func parsesBuiltinSlashCommands() {
        #expect(KimiCommandRouter.parseSlashInput("/compact")?.action == .compact(instruction: nil))
        #expect(KimiCommandRouter.parseSlashInput("/compact 保留测试结论")?.action
            == .compact(instruction: "保留测试结论"))
        #expect(KimiCommandRouter.parseSlashInput("  /compact  保留 重点  ")?.action
            == .compact(instruction: "保留 重点"))
        #expect(KimiCommandRouter.parseSlashInput("/plan")?.action == .togglePlan(nil))
        #expect(KimiCommandRouter.parseSlashInput("/plan on")?.action == .togglePlan(true))
        #expect(KimiCommandRouter.parseSlashInput("/plan OFF")?.action == .togglePlan(false))
        #expect(KimiCommandRouter.parseSlashInput("/plan something")?.action == .togglePlan(nil))
        #expect(KimiCommandRouter.parseSlashInput("/undo")?.action == .undoLatest)
        #expect(KimiCommandRouter.parseSlashInput("/fork")?.action == .fork)
        #expect(KimiCommandRouter.parseSlashInput("/reload")?.action == .reload)
        #expect(KimiCommandRouter.parseSlashInput("/new")?.action == .newSession)
        #expect(KimiCommandRouter.parseSlashInput("/export")?.action == .shareMarkdown)
        #expect(KimiCommandRouter.parseSlashInput("/btw")?.action == .btw(""))
        #expect(KimiCommandRouter.parseSlashInput("/btw 这个文件干嘛的")?.action == .btw("这个文件干嘛的"))
        #expect(KimiCommandRouter.parseSlashInput("/goal pause")?.action == .goalControl("pause"))
        #expect(KimiCommandRouter.parseSlashInput("/goal 发布 1.0")?.action == .goalCreate("发布 1.0"))
        #expect(KimiCommandRouter.parseSlashInput("/swarm")?.action == .swarm(nil))
        #expect(KimiCommandRouter.parseSlashInput("/swarm off")?.action == .swarm(false))
        #expect(KimiCommandRouter.parseSlashInput("/tower on")?.action == .tower(true))
    }

    @Test("/skill:<name> 与裸 /<name> 匹配 skills，普通中文文本不误判")
    func parsesSkillSlashCommandsAndRejectsPlainText() {
        let foo = skill("foo")
        let builtin = skill("review", source: "builtin")
        #expect(KimiCommandRouter.parseSlashInput("/skill:foo bar baz", skills: [foo])?.action
            == .activateSkill(skill: foo, args: "bar baz"))
        #expect(KimiCommandRouter.parseSlashInput("/foo 参数", skills: [foo])?.action
            == .activateSkill(skill: foo, args: "参数"))
        #expect(KimiCommandRouter.parseSlashInput("/FOO", skills: [foo])?.action
            == .activateSkill(skill: foo, args: ""))
        #expect(KimiCommandRouter.parseSlashInput("/review", skills: [builtin])?.action
            == .activateSkill(skill: builtin, args: ""))
        #expect(KimiCommandRouter.parseSlashInput("/skill:foo bar")?.action
            == .activateSkill(skill: KimiSkill(name: "foo"), args: "bar"))
        #expect(KimiCommandRouter.parseSlashInput("普通中文文本") == nil)
        #expect(KimiCommandRouter.parseSlashInput("普通文本 /plan") == nil)
        #expect(KimiCommandRouter.parseSlashInput("/unknown") == nil)
        #expect(KimiCommandRouter.parseSlashInput("/") == nil)
        #expect(KimiCommandRouter.parseSlashInput("") == nil)
    }

    @Test("菜单分组：内置命令 + 技能来源标签，/tower 仅在实验 flag 开启时出现")
    func menuSections() {
        let skills = [
            skill("foo", source: "project"),
            skill("review", source: "builtin"),
            KimiSkill(name: "hidden", description: "scope filtered", path: "/x", source: "user", type: "other"),
        ]
        let withoutTower = KimiCommandRouter.menuSections(skills: skills, experimentalTower: false)
        #expect(withoutTower.map(\.title) == ["内置命令", "技能"])
        let builtin = withoutTower[0].items
        #expect(builtin.map(\.title).contains("/compact"))
        #expect(builtin.map(\.title).contains("/plan"))
        #expect(builtin.map(\.title).contains("/undo"))
        #expect(builtin.map(\.title).contains("/fork"))
        #expect(builtin.map(\.title).contains("/reload"))
        #expect(!builtin.map(\.title).contains("/tower"))
        #expect(builtin.first { $0.title == "/compact" }?.acceptsInput == true)

        let withTower = KimiCommandRouter.menuSections(skills: skills, experimentalTower: true)
        #expect(withTower[0].items.map(\.title).contains("/tower"))

        let skillItems = withoutTower[1].items
        #expect(skillItems.map(\.title) == ["/skill:foo", "/review"])
        #expect(skillItems.map(\.sourceLabel) == ["project", "builtin"])
        #expect(!skillItems.map(\.title).contains("/skill:hidden"))
    }

    @Test("权限三档标题/说明与 auto 强确认文案精确匹配 Spec §9.3")
    func permissionOptions() {
        let all = KimiPermissionModeOption.all
        #expect(all.map(\.id) == ["manual", "yolo", "auto"])
        #expect(all.map(\.title) == ["始终询问", "必要时询问", "完全自动"])
        #expect(all[0].subtitle == "仅自动读取，其余操作逐一向你确认")
        #expect(all[1].subtitle == "自动完成常规修改和命令；高危操作、提问和计划仍会问你")
        #expect(all[2].subtitle == "所有操作和判断自动完成；只有计划模式下的计划仍会等你审阅")
        #expect(all.filter(\.requiresStrongConfirmation).map(\.id) == ["auto"])
        #expect(KimiPermissionModeOption.autoStrongConfirmationMessage
            == "完全自动模式下 Kimi 不会向你询问工具和敏感操作，也不会向你提问，只有计划审阅仍会等你确认")
        #expect(KimiPermissionModeOption.title(for: "manual") == "始终询问")
        #expect(KimiPermissionModeOption.title(for: "custom") == "custom")
    }

    @Test("思考标签、压缩提示、继续/Goal/Undo 文案")
    func labelsAndNotices() {
        #expect(KimiCommandRouter.thinkingTitle("off") == "关")
        #expect(KimiCommandRouter.thinkingTitle("high") == "High")
        #expect(KimiCommandRouter.thinkingTitle("xhigh") == "Xhigh")
        #expect(KimiCommandRouter.thinkingTitle(nil) == "默认")
        #expect(KimiCommandRouter.compactionNotice(acceptedAs: "queue") == "已预约本轮结束后压缩")
        #expect(KimiCommandRouter.compactionNotice(acceptedAs: "turn") == "已提交压缩")
        #expect(KimiCommandRouter.compactionNotice(acceptedAs: nil) == "已提交压缩")
        #expect(KimiCommandRouter.continueErrorNotice(forCode: 40901) == "会话正忙")
        #expect(KimiCommandRouter.continueErrorNotice(forCode: 40940) == "当前轮次不支持继续，请直接发消息指示")
        #expect(KimiCommandRouter.continueErrorNotice(forCode: 40113) == "模型未配置或不可用，请先切换模型")
        #expect(KimiCommandRouter.continueErrorNotice(forCode: 50001) == nil)
        #expect(KimiCommandRouter.goalErrorMessage(forCode: 40913)
            == "当前会话已有一个进行中的目标，请先取消它再创建新目标。")
        #expect(KimiCommandRouter.goalErrorMessage(forCode: 40916)
            == "这个目标无法恢复（可能已取消或已完成）。")

        let hintForCancelled = KimiCommandRouter.continueHint(for: KimiTurnOutcomeState(
            turnID: "t1", outcome: "interrupted", endReason: "user_cancelled", errorMessage: nil
        ))
        #expect(hintForCancelled == "已手动终止")
        let hintForMax = KimiCommandRouter.continueHint(for: KimiTurnOutcomeState(
            turnID: "t2", outcome: "interrupted", endReason: "max_steps", errorMessage: nil
        ))
        #expect(hintForMax == "达到本轮步数上限")
        let hintForFailed = KimiCommandRouter.continueHint(for: KimiTurnOutcomeState(
            turnID: "t3", outcome: "failed", endReason: "error", errorMessage: "boom"
        ))
        #expect(hintForFailed == "boom")
        let hintForGeneric = KimiCommandRouter.continueHint(for: KimiTurnOutcomeState(
            turnID: "t4", outcome: "failed", endReason: nil, errorMessage: nil
        ))
        #expect(hintForGeneric == "模型请求失败，本轮对话已中断")
    }

    @Test("skill 激活参数决策：无参走 :activate，有参走带 skills 的 prompt")
    func skillInvocationPlan() {
        let foo = skill("foo")
        #expect(KimiCommandRouter.skillInvocationPlan(skill: foo, args: "   ") == .activate(skill: foo))
        #expect(KimiCommandRouter.skillInvocationPlan(skill: foo, args: " 做这个 ") == .prompt(
            skill: foo, args: "做这个", text: "做这个"
        ))
    }

    @Test("Mention 查询：支持 @/＠，中文后触发，ASCII 单词中间不触发")
    func mentionQuery() {
        #expect(KimiMentionQuery.activeQuery(in: "看 @src/ma") == "src/ma")
        #expect(KimiMentionQuery.activeQuery(in: "看@文件") == "文件")
        #expect(KimiMentionQuery.activeQuery(in: "@") == "")
        #expect(KimiMentionQuery.activeQuery(in: "＠a") == "a")
        #expect(KimiMentionQuery.activeQuery(in: "foo@bar") == nil)
        #expect(KimiMentionQuery.activeQuery(in: "看 @a b") == nil)
        #expect(KimiMentionQuery.activeQuery(in: "普通文本") == nil)
    }
}

// MARK: - Queue ordering

@Suite("K11 队列排序计划", .serialized)
struct QueueOrderPlannerTests {
    private let ids = ["A", "B", "C", "D"]

    @Test("4 元素队列上移/下移/移到队首/队尾的 beforePromptID 精确正确")
    func plansBeforePromptIDForEveryDirection() {
        // 上移
        #expect(QueueOrderPlanner.plan(itemIDs: ids, moving: "B", direction: .up)
            == QueueMovePlan(itemID: "B", beforePromptID: "A", orderedIDs: ["B", "A", "C", "D"]))
        #expect(QueueOrderPlanner.plan(itemIDs: ids, moving: "C", direction: .up)
            == QueueMovePlan(itemID: "C", beforePromptID: "B", orderedIDs: ["A", "C", "B", "D"]))
        #expect(QueueOrderPlanner.plan(itemIDs: ids, moving: "D", direction: .up)
            == QueueMovePlan(itemID: "D", beforePromptID: "C", orderedIDs: ["A", "B", "D", "C"]))
        #expect(QueueOrderPlanner.plan(itemIDs: ids, moving: "A", direction: .up) == nil)

        // 下移（移到队尾时 beforePromptID 必须 nil，省略字段）
        #expect(QueueOrderPlanner.plan(itemIDs: ids, moving: "A", direction: .down)
            == QueueMovePlan(itemID: "A", beforePromptID: "C", orderedIDs: ["B", "A", "C", "D"]))
        #expect(QueueOrderPlanner.plan(itemIDs: ids, moving: "B", direction: .down)
            == QueueMovePlan(itemID: "B", beforePromptID: "D", orderedIDs: ["A", "C", "B", "D"]))
        #expect(QueueOrderPlanner.plan(itemIDs: ids, moving: "C", direction: .down)
            == QueueMovePlan(itemID: "C", beforePromptID: nil, orderedIDs: ["A", "B", "D", "C"]))
        #expect(QueueOrderPlanner.plan(itemIDs: ids, moving: "D", direction: .down) == nil)

        // 移到队首
        #expect(QueueOrderPlanner.plan(itemIDs: ids, moving: "C", direction: .top)
            == QueueMovePlan(itemID: "C", beforePromptID: "A", orderedIDs: ["C", "A", "B", "D"]))
        #expect(QueueOrderPlanner.plan(itemIDs: ids, moving: "D", direction: .top)
            == QueueMovePlan(itemID: "D", beforePromptID: "A", orderedIDs: ["D", "A", "B", "C"]))
        #expect(QueueOrderPlanner.plan(itemIDs: ids, moving: "A", direction: .top) == nil)

        // 移到队尾
        #expect(QueueOrderPlanner.plan(itemIDs: ids, moving: "A", direction: .bottom)
            == QueueMovePlan(itemID: "A", beforePromptID: nil, orderedIDs: ["B", "C", "D", "A"]))
        #expect(QueueOrderPlanner.plan(itemIDs: ids, moving: "C", direction: .bottom)
            == QueueMovePlan(itemID: "C", beforePromptID: nil, orderedIDs: ["A", "B", "D", "C"]))
        #expect(QueueOrderPlanner.plan(itemIDs: ids, moving: "D", direction: .bottom) == nil)

        #expect(QueueOrderPlanner.plan(itemIDs: ids, moving: "missing", direction: .up) == nil)
    }

    @Test("按有序 id 重排 inbox 项")
    func reordersItemsById() {
        let items = ids.map {
            RemoteInboxItem(id: $0, sessionID: "s1", text: $0, delivery: .queue, isCompaction: false)
        }
        let result = QueueOrderPlanner.reordered(items: items, ids: ["C", "A", "D", "B"])
        #expect(result.map(\.id) == ["C", "A", "D", "B"])
        #expect(result.map(\.text) == ["C", "A", "D", "B"])
    }
}

// MARK: - Pure helpers: draft edit, file references, outbox Codable

@Suite("K11 草稿/文件引用/Outbox 纯逻辑", .serialized)
struct RemoteKimiComposerHelperTests {
    @Test("编辑/撤销放回草稿用 typeBelow 追加并保留空行，不覆盖已有草稿")
    func appendBelowWithoutOverwrite() {
        #expect(RemoteOutboxEditMerge.textBelow(existing: "已有草稿", restored: "排队原文") == "已有草稿\n\n排队原文")
        #expect(RemoteOutboxEditMerge.textBelow(existing: "", restored: "排队原文") == "排队原文")
        #expect(RemoteOutboxEditMerge.textBelow(existing: "已有", restored: "") == "已有")
    }

    @Test("文件引用已转为附件块时清理文本里的重复 @path/@name token")
    func cleansDuplicateReferenceTokens() {
        let file = RemoteFileReference(name: "a.swift", mime: "text/plain", path: "/repo/a.swift")
        #expect(RemoteFileReference.cleanedTextRemovingReferences(
            "看看 @/repo/a.swift 谢谢", files: [file]
        ) == "看看 谢谢")
        #expect(RemoteFileReference.cleanedTextRemovingReferences(
            "看看\n@/repo/a.swift", files: [file]
        ) == "看看")
        #expect(RemoteFileReference.cleanedTextRemovingReferences(
            "普通文本", files: [file]
        ) == "普通文本")
    }

    @Test("RemoteOutboxItem.lastErrorCode Codable 兼容旧 JSON 且可往返")
    func outboxLastErrorCodeCodable() throws {
        let old = Data(#"{"id":"o1","sessionID":"s1","text":"hi"}"#.utf8)
        let decoded = try JSONDecoder().decode(RemoteOutboxItem.self, from: old)
        #expect(decoded.lastErrorCode == nil)

        var item = decoded
        item.lastErrorCode = 40931
        let roundTrip = try JSONDecoder().decode(
            RemoteOutboxItem.self, from: JSONEncoder().encode(item)
        )
        #expect(roundTrip.lastErrorCode == 40931)
    }

    @Test("RemoteModelInfo.defaultEffort Codable 兼容旧 JSON")
    func remoteModelDefaultEffortCodable() throws {
        let old = Data(#"{"providerID":"kimi-code","modelID":"k2","name":"K2"}"#.utf8)
        let decoded = try JSONDecoder().decode(RemoteModelInfo.self, from: old)
        #expect(decoded.defaultEffort == nil)
        let model = RemoteModelInfo(
            providerID: "kimi-code", modelID: "k2", name: "K2",
            variants: ["off", "low", "high"], explicitID: "k2", defaultEffort: "high"
        )
        let roundTrip = try JSONDecoder().decode(
            RemoteModelInfo.self, from: JSONEncoder().encode(model)
        )
        #expect(roundTrip.defaultEffort == "high")
    }
}

// MARK: - Integration helpers

private final class K11Box<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: T
    init(_ value: T) { storage = value }
    func with<R>(_ body: (inout T) -> R) -> R {
        lock.lock()
        defer { lock.unlock() }
        return body(&storage)
    }
    var value: T {
        lock.lock()
        defer { lock.unlock() }
        return storage
    }
    func set(_ value: T) {
        lock.lock()
        storage = value
        lock.unlock()
    }
}

private func k11JSONBody(_ request: URLRequest?) -> [String: Any]? {
    guard let data = MockRemoteServer.body(of: request) else { return nil }
    return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
}

private func k11ProfileConfig(_ request: URLRequest?) -> [String: Any]? {
    k11JSONBody(request)?["agent_config"] as? [String: Any]
}

private func k11OK(_ dataJSON: String = "{}") -> (Int, Data) {
    (200, Data("{\"code\":0,\"data\":\(dataJSON)}".utf8))
}

private func k11Envelope(code: Int, message: String, dataJSON: String = "{}") -> (Int, Data) {
    (200, Data("{\"code\":\(code),\"message\":\"\(message)\",\"data\":\(dataJSON)}".utf8))
}

private func k11Respond(
    metaVersion: String = "2.10.1",
    experimentalFlagsJSON: String = "{}",
    sessionsJSON: String? = nil,
    queueJSON: String = #"{"active":null,"queued":[]}"#,
    interactionsJSON: String = #"{"items":[]}"#,
    turnsJSON: String = #"{"turns":[],"has_more":false}"#,
    modelsJSON: String = #"{"items":[]}"#,
    extra: @escaping (URLRequest) throws -> (Int, Data)? = { _ in nil }
) {
    MockRemoteServer.respond { request in
        if let custom = try extra(request) { return custom }
        let path = request.url?.path ?? ""
        if path.hasSuffix("/api/v1/meta") {
            return (200, Data("""
            {"code":0,"data":{"product":"kimi-code-cli","server_version":"\(metaVersion)","kimi_agent_protocol_version":"1.0.0","experimental_flags":\(experimentalFlagsJSON)}}
            """.utf8))
        }
        if path.hasSuffix("/api/v1/models") {
            return (200, Data("{\"code\":0,\"data\":\(modelsJSON)}".utf8))
        }
        if path.hasSuffix("/api/v1/sessions"), request.httpMethod == "GET" {
            let json = sessionsJSON ?? #"{"items":[{"id":"s1","workspace_id":"w1","cwd":"/repo","title":"S","activity":"idle","updated_at":"2026-12-24T00:00:00Z","metadata":{"model":"k1"}}],"has_more":false}"#
            return (200, Data("{\"code\":0,\"data\":\(json)}".utf8))
        }
        if path.hasSuffix("/agents/main/turns") {
            return (200, Data("{\"code\":0,\"data\":\(turnsJSON)}".utf8))
        }
        if path.hasSuffix("/interactions") {
            return (200, Data("{\"code\":0,\"data\":\(interactionsJSON)}".utf8))
        }
        if path.hasSuffix("/prompts"), request.httpMethod == "GET" {
            return (200, Data("{\"code\":0,\"data\":\(queueJSON)}".utf8))
        }
        if path.hasSuffix("/profile") {
            return k11OK(#"{"agent":{"profile_revision":1}}"#)
        }
        return (404, Data())
    }
}

@MainActor
private func k11MakeClient() -> KimiBridgeClient {
    let auth = KimiAuthStore(
        http: TestKimiAuthHTTP(),
        credentials: TestKimiCredentialStore(testKimiCredential()),
        deviceID: "test-device"
    )
    return KimiBridgeClient(
        server: testKimiServer(), auth: auth, session: MockRemoteServer.session(),
        transport: FakeKimiTransport(),
        liveConfiguration: KimiLiveConfiguration(
            responseTimeout: 0.5, reconnectBaseDelay: 0.05, reconnectJitterMax: 0
        )
    )
}

@MainActor
private func k11MakeStore(_ client: KimiBridgeClient) -> RemoteMonitorStore {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("feral-k11-\(UUID().uuidString)")
    return RemoteMonitorStore(
        server: testKimiServer(), api: client, cache: RemoteCache(root: root),
        defaults: UserDefaults(suiteName: "feral.k11.\(UUID().uuidString)") ?? .standard,
        persistServer: { _ in }, sleep: { _ in }
    )
}

@MainActor
private func k11Ready() async throws -> (RemoteMonitorStore, KimiBridgeClient) {
    let client = k11MakeClient()
    let store = k11MakeStore(client)
    await store.connect()
    try #require(store.phase == .connected)
    await store.select("s1")
    return (store, client)
}

// MARK: - Thinking / permission / plan / model

@Suite("K11 Profile、思考档、权限与 Plan", .serialized)
@MainActor
struct RemoteKimiProfileControlTests {
    @Test("switchThinkingEffort 发 thinking 字符串 high/off，绝不发 on；40001 透传 Supported efforts")
    func switchThinkingEffortBodies() async throws {
        let configs = K11Box<[[String: Any]]>([])
        let failThinking = K11Box(false)
        k11Respond(extra: { request in
            let path = request.url?.path ?? ""
            if path.hasSuffix("/profile") {
                let config = k11ProfileConfig(request) ?? [:]
                configs.with { $0.append(config) }
                if failThinking.value {
                    return k11Envelope(code: 40001, message: "Unsupported thinking effort. Supported efforts: low, high")
                }
                let thinking = config["thinking"] as? String
                let json = thinking.map { #"{"agent":{"thinking":"\#($0)","profile_revision":2}}"# } ?? #"{"agent":{"profile_revision":2}}"#
                return k11OK(json)
            }
            return nil
        })
        let (store, client) = try await k11Ready()
        defer { store.disconnect() }
        defer { Task { await client.stopLive() } }

        await store.switchThinkingEffort("high")
        #expect(configs.value.last?["thinking"] as? String == "high")
        #expect(configs.value.last?["thinking"] as? String != "on")
        #expect(store.thinkingBySession["s1"] == "high")
        #expect(store.sendError == nil)

        await store.switchThinkingEffort("off")
        #expect(configs.value.last?["thinking"] as? String == "off")
        #expect(store.thinkingBySession["s1"] == "off")

        failThinking.set(true)
        await store.switchThinkingEffort("max")
        #expect(store.sendError?.contains("Supported efforts") == true)
        await client.stopLive()
    }

    @Test("switchPermissionMode auto body 正确，策略回落以服务端返回为准并提示")
    func switchPermissionModeServerOverride() async throws {
        let configs = K11Box<[[String: Any]]>([])
        let serverMode = K11Box<String?>("manual")
        k11Respond(extra: { request in
            let path = request.url?.path ?? ""
            if path.hasSuffix("/profile") {
                let config = k11ProfileConfig(request) ?? [:]
                configs.with { $0.append(config) }
                let mode = serverMode.value ?? (config["permission_mode"] as? String) ?? "manual"
                return k11OK("{\"agent\":{\"permission_mode\":\"\(mode)\",\"profile_revision\":2}}")
            }
            return nil
        })
        let (store, client) = try await k11Ready()
        defer { store.disconnect() }
        defer { Task { await client.stopLive() } }

        await store.switchPermissionMode("auto")
        #expect(configs.value.last?["permission_mode"] as? String == "auto")
        #expect(store.permissionModeBySession["s1"] == "manual")
        #expect(store.commandNotice?.contains("电脑端策略已限制该模式") == true)

        store.clearCommandNotice()
        serverMode.set(nil)
        await store.switchPermissionMode("yolo")
        #expect(configs.value.last?["permission_mode"] as? String == "yolo")
        #expect(store.permissionModeBySession["s1"] == "yolo")
        #expect(store.commandNotice == nil)
        await client.stopLive()
    }

    @Test("setPlanMode 携带 plan_mode 布尔并互斥 tower；WS agent 帧自动跟随权限/Plan")
    func planModeBodyAndWSFollow() async throws {
        let configs = K11Box<[[String: Any]]>([])
        k11Respond(extra: { request in
            let path = request.url?.path ?? ""
            if path.hasSuffix("/profile") {
                let config = k11ProfileConfig(request) ?? [:]
                configs.with { $0.append(config) }
                let plan = config["plan_mode"] as? Bool ?? false
                return k11OK("{\"agent\":{\"plan_mode\":\(plan ? "true" : "false"),\"profile_revision\":3}}")
            }
            return nil
        })
        let (store, client) = try await k11Ready()
        defer { store.disconnect() }
        defer { Task { await client.stopLive() } }

        await store.setPlanMode(true)
        #expect(configs.value.last?["plan_mode"] as? Bool == true)
        #expect(configs.value.last?["tower_mode"] as? Bool == false)
        #expect(store.currentPlanMode == true)

        await store.setPlanMode(false)
        #expect(configs.value.last?["plan_mode"] as? Bool == false)
        #expect(store.currentPlanMode == false)

        store.handle(.agentState(sessionID: "s1", model: "k1", thinking: "high", permissionMode: "auto"))
        store.handle(.kimiProfileUpdated(
            sessionID: "s1", model: "k1", thinking: "high", permissionMode: "auto",
            planMode: true, compacting: false, pendingCompactionPromptID: nil,
            pendingCompactionInstruction: nil, towerMode: false, missingModel: nil,
            profileRevision: 5, agentStatus: "running"
        ))
        #expect(store.currentPermissionMode == "auto")
        #expect(store.currentPlanMode == true)
        #expect(store.currentThinkingEffort == "high")
        await client.stopLive()
    }

    @Test("切换模型写 alias 而非双前缀；当前 thinking 不被支持时带 default_effort")
    func switchModelAliasAndDefaultEffort() async throws {
        let configs = K11Box<[[String: Any]]>([])
        let modelsJSON = #"{"items":[{"provider":"kimi-code","model":"k2","display_name":"K2","support_efforts":["low","high"],"default_effort":"low","capabilities":["thinking"],"max_context_size":128000}]}"#
        k11Respond(modelsJSON: modelsJSON, extra: { request in
            let path = request.url?.path ?? ""
            if path.hasSuffix("/profile") {
                let config = k11ProfileConfig(request) ?? [:]
                configs.with { $0.append(config) }
                return k11OK(#"{"agent":{"model":"k2","thinking":"low","profile_revision":4}}"#)
            }
            return nil
        })
        let (store, client) = try await k11Ready()
        defer { store.disconnect() }
        defer { Task { await client.stopLive() } }
        let model = try #require(store.models.first { $0.modelID == "k2" })
        #expect(model.defaultEffort == "low")
        #expect(model.explicitID == "k2")
        store.handle(.kimiProfileUpdated(
            sessionID: "s1", model: "k1", thinking: "max", permissionMode: "manual",
            planMode: false, compacting: false, pendingCompactionPromptID: nil,
            pendingCompactionInstruction: nil, towerMode: false, missingModel: nil,
            profileRevision: 2, agentStatus: "idle"
        ))

        await store.switchModel(model, variant: nil)
        let config = try #require(configs.value.last)
        #expect(config["model"] as? String == "k2")
        #expect(config["model"] as? String != "kimi-code/k2")
        #expect(config["thinking"] as? String == "low")
        #expect(store.selectedSession?.model == "k2")
        #expect(store.thinkingBySession["s1"] == "low")
        await client.stopLive()
    }
}

// MARK: - Slash / skills / compact / undo / reload / fork

@Suite("K11 Slash 拦截、Skills 与压缩", .serialized)
@MainActor
struct RemoteKimiSlashAndSkillTests {
    @Test("/compact 拦截只发 :compact，不走 outbox 普通 prompt，区分 acceptedAs 提示")
    func compactInterceptNeverSendsPrompt() async throws {
        let compactCalls = K11Box(0)
        let compactBodies = K11Box<[[String: Any]]>([])
        let promptCalls = K11Box(0)
        let compactResponse = K11Box(#"{"accepted_as":"queue","prompt_id":"cp-1"}"#)
        k11Respond(extra: { request in
            let path = request.url?.path ?? ""
            if path.hasSuffix(":compact") {
                compactCalls.with { $0 += 1 }
                compactBodies.with { $0.append(k11JSONBody(request) ?? [:]) }
                return k11OK(compactResponse.value)
            }
            if path.contains("/prompts/"), request.httpMethod == "PUT" {
                promptCalls.with { $0 += 1 }
                return k11OK(#"{"prompt_id":"p1","status":"running"}"#)
            }
            return nil
        })
        let (store, client) = try await k11Ready()
        defer { store.disconnect() }
        defer { Task { await client.stopLive() } }

        await store.send("/compact")
        #expect(compactCalls.value == 1)
        #expect(promptCalls.value == 0)
        #expect(store.outbox.isEmpty)
        #expect(!store.messages.contains { $0.text.contains("/compact") })
        #expect(store.commandNotice == "已预约本轮结束后压缩")
        #expect(compactBodies.value.last?["instruction"] == nil)

        store.clearCommandNotice()
        compactResponse.set(#"{"accepted_as":"turn","prompt_id":"cp-2"}"#)
        await store.send("/compact 保留测试结论")
        #expect(compactCalls.value == 2)
        #expect(promptCalls.value == 0)
        #expect(compactBodies.value.last?["instruction"] as? String == "保留测试结论")
        #expect(store.commandNotice == "已提交压缩")

        // /plan 也走本地拦截，不发普通 prompt。
        store.clearCommandNotice()
        await store.send("/plan on")
        #expect(promptCalls.value == 0)
        #expect(compactCalls.value == 2)
        await client.stopLive()
    }

    @Test("skill 无参走 POST /skills/<name>:activate，body 带合规 prompt_id 与 path，held 提示暂存")
    func skillActivateNoArgs() async throws {
        let activatePaths = K11Box<[String]>([])
        k11Respond(extra: { request in
            let path = request.url?.path ?? ""
            if path.contains("/skills/"), path.hasSuffix(":activate") {
                activatePaths.with { $0.append(path) }
                return k11OK(#"{"activated":true,"skill_name":"foo","prompt_id":"p-out","held":true}"#)
            }
            return nil
        })
        let (store, client) = try await k11Ready()
        defer { store.disconnect() }
        defer { Task { await client.stopLive() } }
        let skill = KimiSkill(
            name: "foo", description: "d", path: "/repo/.kimi/skills/foo/SKILL.md", source: "project"
        )

        let promptID = try await store.activateSkill(sessionID: "s1", skill: skill, args: "   ")
        #expect(promptID == "p-out")
        #expect(store.commandNotice == "已暂存，等待工作树就绪后执行")
        let request = try #require(MockRemoteServer.lastRequest)
        #expect(request.httpMethod == "POST")
        let path = try #require(request.url?.path)
        #expect(path.hasSuffix("/api/v1/sessions/s1/skills/foo:activate"))
        #expect(path.contains("::") == false)
        #expect(!path.contains(":activate:activate"))
        let body = try #require(k11JSONBody(request))
        let pid = try #require(body["prompt_id"] as? String)
        #expect(KimiPromptBuilder.isValidPromptID(pid))
        #expect(body["path"] as? String == "/repo/.kimi/skills/foo/SKILL.md")
        #expect(activatePaths.value.count == 1)
        await client.stopLive()
    }

    @Test("skill 带 args 走 PUT prompt：skills 数组 + content 含非空 text 块")
    func skillActivateWithArgs() async throws {
        let putBodies = K11Box<[[String: Any]]>([])
        let activateCalls = K11Box(0)
        k11Respond(extra: { request in
            let path = request.url?.path ?? ""
            if path.hasSuffix(":activate") {
                activateCalls.with { $0 += 1 }
                return k11OK(#"{"activated":true}"#)
            }
            if path.contains("/prompts/"), request.httpMethod == "PUT" {
                putBodies.with { $0.append(k11JSONBody(request) ?? [:]) }
                return k11OK(#"{"prompt_id":"p-skill","status":"running"}"#)
            }
            return nil
        })
        let (store, client) = try await k11Ready()
        defer { store.disconnect() }
        defer { Task { await client.stopLive() } }
        let skill = KimiSkill(
            name: "foo", description: "d", path: "/repo/.kimi/skills/foo/SKILL.md", source: "project"
        )

        let promptID = try await store.activateSkill(sessionID: "s1", skill: skill, args: "检查登录")
        #expect(promptID == "p-skill")
        #expect(activateCalls.value == 0)
        let request = try #require(MockRemoteServer.lastRequest)
        #expect(request.httpMethod == "PUT")
        let path = try #require(request.url?.path)
        #expect(path.contains("/api/v1/sessions/s1/prompts/"))
        #expect(path.contains("::") == false)
        let body = try #require(putBodies.value.last)
        let skills = try #require(body["skills"] as? [[String: Any]])
        #expect(skills.count == 1)
        #expect(skills[0]["name"] as? String == "foo")
        #expect(skills[0]["path"] as? String == "/repo/.kimi/skills/foo/SKILL.md")
        #expect(skills[0]["args"] as? String == "检查登录")
        let content = try #require(body["content"] as? [[String: Any]])
        let textBlocks = content.filter { $0["type"] as? String == "text" }
        #expect(textBlocks.contains { (($0["text"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines) == "检查登录" })
        await client.stopLive()
    }

    @Test("loadSkills 按会话缓存并过滤不可用技能")
    func loadSkillsCachesPerSession() async throws {
        let skillFetches = K11Box(0)
        k11Respond(extra: { request in
            let path = request.url?.path ?? ""
            if path.hasSuffix("/sessions/s1/skills") {
                skillFetches.with { $0 += 1 }
                return k11OK(#"{"skills":[{"name":"foo","description":"d","path":"/p/SKILL.md","source":"project"},{"name":"hidden","description":"h","path":"/h","source":"user","type":"other"}]}"#)
            }
            return nil
        })
        let (store, client) = try await k11Ready()
        defer { store.disconnect() }
        defer { Task { await client.stopLive() } }

        await store.loadSkills()
        #expect(store.skills.map(\.name) == ["foo"])
        #expect(store.skillsBySession["s1"]?.map(\.name) == ["foo"])
        await store.loadSkills()
        #expect(skillFetches.value == 1)
        await client.stopLive()
    }

    @Test("/undo 先弹确认候选（仅 canUndo=true），确认后调 :undo、移除 turns 并回填草稿")
    func undoSlashRestoresDraft() async throws {
        let undoBodies = K11Box<[[String: Any]]>([])
        let promptCalls = K11Box(0)
        k11Respond(extra: { request in
            let path = request.url?.path ?? ""
            if path.hasSuffix(":undo") {
                undoBodies.with { $0.append(k11JSONBody(request) ?? [:]) }
                return k11OK(#"{"removed_turn_ids":["t2"]}"#)
            }
            if path.contains("/prompts/"), request.httpMethod == "PUT" {
                promptCalls.with { $0 += 1 }
                return k11OK(#"{"prompt_id":"p1","status":"running"}"#)
            }
            return nil
        })
        let (store, client) = try await k11Ready()
        defer { store.disconnect() }
        defer { Task { await client.stopLive() } }
        store.handle(.snapshot(sessionID: "s1", messages: [
            RemoteMessage(id: "u1", role: .user, text: "旧问", sourceTurnID: "t1", ordinal: 0, canUndo: true),
            RemoteMessage(id: "u2", role: .user, text: "要撤销的原文", sourceTurnID: "t2", ordinal: 1, canUndo: true),
            RemoteMessage(id: "steer", role: .user, text: "插话", sourceTurnID: "t3", ordinal: 2),
            RemoteMessage(id: "a2", role: .assistant, text: "答", sourceTurnID: "t2", ordinal: 1),
        ], hasMore: false))

        var appendedDraft: String?
        await store.sendDraft(
            RemoteSendDraft(sessionID: "s1", text: "/undo"),
            onDraftText: { appendedDraft = $0 }
        )
        #expect(undoBodies.value.isEmpty, "/undo 必须经确认后才发 :undo")
        #expect(promptCalls.value == 0)
        #expect(store.outbox.isEmpty)
        #expect(store.pendingUndoMessage?.id == "u2")
        let pending = try #require(store.pendingUndoMessage)
        #expect(await store.undoFromMessage(pending, onDraftText: { appendedDraft = $0 }))
        #expect(undoBodies.value.last?["turn_id"] as? String == "t2")
        #expect(appendedDraft == "要撤销的原文")
        #expect(!store.messages.contains { $0.sourceTurnID == "t2" })
        #expect(store.messages.map(\.id).contains("u1"))
        #expect(!store.messages.map(\.id).contains("u2"))
        #expect(store.outbox.isEmpty)
        await client.stopLive()
    }

    @Test("/tower 按实验 flag 走 profile tower_mode 且与 Plan 互斥；/btw 暂存问题待 K13 浮层")
    func towerFlagAndBtwPlaceholder() async throws {
        let configs = K11Box<[[String: Any]]>([])
        k11Respond(experimentalFlagsJSON: #"{"tower":true}"#, extra: { request in
            let path = request.url?.path ?? ""
            if path.hasSuffix("/profile") {
                let config = k11ProfileConfig(request) ?? [:]
                configs.with { $0.append(config) }
                return k11OK(#"{"agent":{"tower_mode":true,"plan_mode":false,"profile_revision":3}}"#)
            }
            return nil
        })
        let (store, client) = try await k11Ready()
        defer { store.disconnect() }
        defer { Task { await client.stopLive() } }
        #expect(store.kimiExperimentalTowerEnabled)

        await store.send("/tower on")
        #expect(configs.value.last?["tower_mode"] as? Bool == true)
        #expect(configs.value.last?["plan_mode"] as? Bool == false)
        #expect(store.currentTowerMode == true)
        #expect(store.currentPlanMode == false)

        store.clearCommandNotice()
        await store.send("/btw 这段代码做什么")
        #expect(store.pendingBtwInitialText == "这段代码做什么")
        #expect(store.commandNotice == "旁路速问即将支持")
        #expect(store.outbox.isEmpty)
        await client.stopLive()
    }

    @Test("/reload 与 /fork 走本地命令并更新会话")
    func reloadAndForkSlash() async throws {
        let paths = K11Box<[String]>([])
        k11Respond(extra: { request in
            let path = request.url?.path ?? ""
            if path.hasSuffix(":reload") {
                paths.with { $0.append(path) }
                return k11OK(#"{"id":"s1","cwd":"/repo","title":"已重载"}"#)
            }
            if path.hasSuffix(":fork") {
                paths.with { $0.append(path) }
                return k11OK(#"{"id":"s2","cwd":"/repo","title":"Fork 会话"}"#)
            }
            return nil
        })
        let (store, client) = try await k11Ready()
        defer { store.disconnect() }
        defer { Task { await client.stopLive() } }

        await store.send("/reload")
        #expect(store.sessions.first { $0.id == "s1" }?.title == "已重载")
        #expect(paths.value.last?.hasSuffix("/api/v1/sessions/s1:reload") == true)

        var opened: RemoteSession?
        await store.performSlashAction(.fork, onOpenedSession: { opened = $0 })
        #expect(opened?.id == "s2")
        #expect(store.sessions.contains { $0.id == "s2" })
        #expect(paths.value.last?.hasSuffix("/api/v1/sessions/s1:fork") == true)
        await client.stopLive()
    }

    @Test("cancelScheduledCompaction 调 :abort 清状态，40402 静默")
    func cancelScheduledCompaction() async throws {
        let abortPaths = K11Box<[String]>([])
        let errorCode = K11Box<Int?>(nil)
        k11Respond(extra: { request in
            let path = request.url?.path ?? ""
            if path.hasSuffix(":abort") {
                abortPaths.with { $0.append(path) }
                if let code = errorCode.value {
                    return k11Envelope(code: code, message: "gone")
                }
                return k11OK()
            }
            return nil
        })
        let (store, client) = try await k11Ready()
        defer { store.disconnect() }
        defer { Task { await client.stopLive() } }
        store.handle(.kimiProfileUpdated(
            sessionID: "s1", model: "k1", thinking: "high", permissionMode: "manual",
            planMode: false, compacting: false, pendingCompactionPromptID: "cp1",
            pendingCompactionInstruction: "保留重点", towerMode: false, missingModel: nil,
            profileRevision: 3, agentStatus: "idle"
        ))
        #expect(store.currentPendingCompactionPromptID == "cp1")

        await store.cancelScheduledCompaction()
        #expect(abortPaths.value.last?.hasSuffix("/api/v1/sessions/s1/prompts/cp1:abort") == true)
        #expect(store.pendingCompactionBySession["s1"] == nil)

        store.handle(.kimiProfileUpdated(
            sessionID: "s1", model: "k1", thinking: "high", permissionMode: "manual",
            planMode: false, compacting: false, pendingCompactionPromptID: "cp2",
            pendingCompactionInstruction: nil, towerMode: false, missingModel: nil,
            profileRevision: 4, agentStatus: "idle"
        ))
        errorCode.set(40402)
        await store.cancelScheduledCompaction()
        #expect(store.pendingCompactionBySession["s1"] == nil)
        #expect(store.sendError == nil)
        await client.stopLive()
    }
}

// MARK: - Queue / mention / continue / takeover

@Suite("K11 实时队列、Mention、继续与接管", .serialized)
@MainActor
struct RemoteKimiQueueAndContinueTests {
    private static let queuedJSON = #"""
    {"active":null,"queued":[
      {"prompt_id":"q1","status":"queued","content":[{"type":"text","text":"第一条"}]},
      {"prompt_id":"q2","status":"queued","content":[{"type":"text","text":"第二条"}]},
      {"prompt_id":"q3","status":"queued","content":[{"type":"text","text":"第三条"}]}
    ]}
    """#

    @Test("队列 :move 串行链：前一个未完成时后一个不发出；4 元素 beforePromptID 正确")
    func queueMoveSerialChain() async throws {
        let moveBodies = K11Box<[[String: Any]]>([])
        let movePaths = K11Box<[String]>([])
        let firstRelease = DispatchSemaphore(value: 0)
        k11Respond(queueJSON: Self.queuedJSON, extra: { request in
            let path = request.url?.path ?? ""
            if path.contains(":move") {
                let index = moveBodies.with { bodies -> Int in
                    bodies.append(k11JSONBody(request) ?? [:])
                    return bodies.count
                }
                movePaths.with { $0.append(path) }
                if index == 1 { firstRelease.wait() }
                return k11OK()
            }
            return nil
        })
        let (store, client) = try await k11Ready()
        defer { store.disconnect() }
        defer { Task { await client.stopLive() } }
        #expect(store.inbox.map(\.id) == ["q1", "q2", "q3"])

        let first = Task { await store.moveInboxItem("q3", direction: .up) }
        for _ in 0..<200 where moveBodies.value.isEmpty {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(moveBodies.value.count == 1)
        #expect(store.inbox.map(\.id) == ["q1", "q3", "q2"])

        let second = Task { await store.moveInboxItem("q3", direction: .top) }
        try await Task.sleep(for: .milliseconds(120))
        #expect(moveBodies.value.count == 1)
        #expect(store.inbox.map(\.id) == ["q3", "q1", "q2"])

        firstRelease.signal()
        _ = await first.value
        _ = await second.value
        #expect(moveBodies.value.count == 2)
        #expect(movePaths.value.first?.hasSuffix("/api/v1/sessions/s1/agents/main/queue/q3:move") == true)
        #expect(moveBodies.value[0]["before_prompt_id"] as? String == "q2")
        #expect(moveBodies.value[1]["before_prompt_id"] as? String == "q1")
        #expect(store.inbox.map(\.id) == ["q3", "q1", "q2"])
        await client.stopLive()
    }

    @Test("队列 :move 失败回滚并刷新，40402 静默对齐")
    func queueMoveFailureRollbackAnd40402() async throws {
        let mode = K11Box("fail")
        let queueReads = K11Box(0)
        k11Respond(queueJSON: Self.queuedJSON, extra: { request in
            let path = request.url?.path ?? ""
            if path.contains(":move") {
                if mode.value == "40402" {
                    return k11Envelope(code: 40402, message: "gone")
                }
                return k11Envelope(code: 50001, message: "move failed")
            }
            if path.hasSuffix("/prompts"), request.httpMethod == "GET" {
                queueReads.with { $0 += 1 }
            }
            return nil
        })
        let (store, client) = try await k11Ready()
        defer { store.disconnect() }
        defer { Task { await client.stopLive() } }

        let moved = await store.moveInboxItem("q3", direction: .top)
        #expect(!moved)
        #expect(store.inbox.map(\.id) == ["q1", "q2", "q3"])
        #expect(store.sendError?.contains("move failed") == true)

        store.clearSendError()
        mode.set("40402")
        let readsBefore = queueReads.value
        let silent = await store.moveInboxItem("q3", direction: .top)
        #expect(!silent)
        #expect(store.sendError == nil)
        #expect(queueReads.value >= readsBefore + 1)
        #expect(store.inbox.map(\.id) == ["q1", "q2", "q3"])
        await client.stopLive()
    }

    @Test("steer 请求单冒号 /prompts:steer 且 40402 静默；编辑先 abort 再放回原文")
    func steerAndEditQueueItem() async throws {
        let steerBodies = K11Box<[[String: Any]]>([])
        let steerPaths = K11Box<[String]>([])
        let steer40402 = K11Box(false)
        let abortPaths = K11Box<[String]>([])
        let queueJSON = K11Box(Self.queuedJSON)
        k11Respond(extra: { request in
            let path = request.url?.path ?? ""
            if path.hasSuffix("/prompts:steer") {
                steerPaths.with { $0.append(path) }
                steerBodies.with { $0.append(k11JSONBody(request) ?? [:]) }
                if steer40402.value {
                    return k11Envelope(code: 40402, message: "gone")
                }
                return k11OK()
            }
            if path.contains(":abort") {
                abortPaths.with { $0.append(path) }
                return k11OK()
            }
            if path.hasSuffix("/prompts"), request.httpMethod == "GET" {
                return (200, Data("{\"code\":0,\"data\":\(queueJSON.value)}".utf8))
            }
            return nil
        })
        let (store, client) = try await k11Ready()
        defer { store.disconnect() }
        defer { Task { await client.stopLive() } }

        await store.steerQueuedPrompts(["q1"])
        #expect(steerPaths.value.first?.hasSuffix("/api/v1/sessions/s1/prompts:steer") == true)
        #expect(steerPaths.value.first?.contains("::") == false)
        #expect(steerBodies.value.first?["prompt_ids"] as? [String] == ["q1"])
        #expect(store.sendError == nil)

        store.clearSendError()
        steer40402.set(true)
        await store.steerQueuedPrompts(["q2"])
        #expect(store.sendError == nil)

        queueJSON.set(#"{"active":null,"queued":[{"prompt_id":"q1","status":"queued","content":[{"type":"text","text":"第一条"}]},{"prompt_id":"q2","status":"queued","content":[{"type":"text","text":"第二条"}]}]}"#)
        await store.select("s1")
        queueJSON.set(#"{"active":null,"queued":[{"prompt_id":"q2","status":"queued","content":[{"type":"text","text":"第二条"}]}]}"#)
        let restored = await store.takeBackQueuedItem("q1")
        #expect(restored == "第一条")
        #expect(store.inbox.map(\.id) == ["q2"])
        #expect(abortPaths.value.last?.hasSuffix("/api/v1/sessions/s1/agents/main/queue/q1:abort") == true)

        let merged = RemoteOutboxEditMerge.textBelow(existing: "已有草稿", restored: restored ?? "")
        #expect(merged == "已有草稿\n\n第一条")
        await client.stopLive()
    }

    @Test("Mention 搜索：Kimi 走 findFiles query + limit 50，空 query 失败回退顶层目录")
    func mentionSearchUsesFindFilesAndFallback() async throws {
        let api = FakeRemoteAPI()
        api.supportsFileFind = true
        api.infoHandler = { _, _ in RemoteServerInfo(version: "2.10.1", pid: nil, urls: nil) }
        api.eventsHandler = { _ in AsyncThrowingStream { _ in } }
        api.findFilesHandler = { _, _, query, _ in
            if query == "src" {
                return [RemoteFileEntry(path: "/repo/src/main.swift", type: "file")]
            }
            throw RemoteError("fs:search unavailable")
        }
        api.listDirectoryHandler = { _, _, path in
            RemoteFileListing(directory: path ?? "/", entries: [
                RemoteFileEntry(path: "/repo/README.md", type: "file"),
                RemoteFileEntry(path: "/repo/src", type: "directory"),
            ])
        }
        let store = RemoteMonitorStore(
            server: testKimiServer(), api: api,
            cache: RemoteCache(root: FileManager.default.temporaryDirectory.appendingPathComponent("feral-k11-mention-\(UUID().uuidString)")),
            defaults: UserDefaults(suiteName: "feral.k11.mention.\(UUID().uuidString)") ?? .standard,
            persistServer: { _ in }, sleep: { _ in }
        )
        await store.connect()
        defer { store.disconnect() }

        await store.loadMentionFiles(directory: "/repo", query: "src")
        #expect(api.findFilesCalls.last?.directory == "/repo")
        #expect(api.findFilesCalls.last?.query == "src")
        #expect(api.findFilesCalls.last?.limit == 50)
        #expect(store.mentionFiles.map(\.path) == ["/repo/src/main.swift"])

        await store.loadMentionFiles(directory: "/repo", query: "")
        #expect(api.findFilesCalls.last?.query == "")
        #expect(store.mentionFiles.map(\.path) == ["/repo/README.md", "/repo/src"])
    }

    @Test("Kimi 发送带附件时清理正文重复 @path token，只保留一次文件引用")
    func sendCleansDuplicateReferenceToken() async throws {
        let api = FakeRemoteAPI()
        api.infoHandler = { _, _ in RemoteServerInfo(version: "2.10.1", pid: nil, urls: nil) }
        api.sessionsHandler = { _ in [
            RemoteSession(
                id: "s1", projectID: "w1", title: "S", directory: "/repo",
                updatedAt: Date(timeIntervalSince1970: 1), idleMilliseconds: nil,
                viewedMilliseconds: nil, model: "k1", parentID: nil
            ),
        ] }
        api.sessionHandler = { _, id in
            RemoteSession(
                id: id, projectID: "w1", title: "S", directory: "/repo",
                updatedAt: Date(timeIntervalSince1970: 1), idleMilliseconds: nil,
                viewedMilliseconds: nil, model: "k1", parentID: nil
            )
        }
        api.eventsHandler = { _ in AsyncThrowingStream { _ in } }
        api.messagesHandler = { _, _, _ in RemoteMessagesPage(messages: []) }
        let captured = K11Box<RemotePromptRequest?>(nil)
        api.promptRequestHandler = { request in
            captured.set(request)
            return RemotePromptReceipt(promptID: request.messageID, userMessageID: nil, status: .running)
        }
        let store = RemoteMonitorStore(
            server: testKimiServer(), api: api,
            cache: RemoteCache(root: FileManager.default.temporaryDirectory.appendingPathComponent("feral-k11-ref-\(UUID().uuidString)")),
            defaults: UserDefaults(suiteName: "feral.k11.ref.\(UUID().uuidString)") ?? .standard,
            persistServer: { _ in }, sleep: { _ in }
        )
        await store.connect()
        await store.select("s1")
        defer { store.disconnect() }
        let file = RemoteFileReference(name: "a.swift", mime: "text/plain", path: "/repo/a.swift")
        await store.sendDraft(RemoteSendDraft(
            sessionID: "s1", text: "看看 @/repo/a.swift 谢谢", files: [file], delivery: .steer
        ))
        let request = try #require(captured.value)
        #expect(request.text == "看看 谢谢")
        #expect(request.files == [file])
    }

    @Test("继续按钮逻辑：成功调 :continue；40901/40940/40113 文案与隐藏/引导模型选择")
    func continueSessionOutcomes() async throws {
        let codeToReturn = K11Box<Int?>(nil)
        let continueCalls = K11Box(0)
        k11Respond(extra: { request in
            let path = request.url?.path ?? ""
            if path.hasSuffix(":continue") {
                continueCalls.with { $0 += 1 }
                if let code = codeToReturn.value {
                    return k11Envelope(code: code, message: "err")
                }
                return k11OK()
            }
            return nil
        })
        let (store, client) = try await k11Ready()
        defer { store.disconnect() }
        defer { Task { await client.stopLive() } }

        func seedInterrupted() {
            store.handle(.turnOutcome(
                sessionID: "s1", turnID: "t1", outcome: "interrupted",
                endReason: "user_cancelled", errorMessage: nil, continuation: nil, kind: "agent"
            ))
        }

        seedInterrupted()
        #expect(store.canContinueCurrentSession)
        await store.continueCurrentSession()
        #expect(continueCalls.value == 1)
        #expect(store.sendError == nil)
        #expect(!store.canContinueCurrentSession)

        seedInterrupted()
        codeToReturn.set(40901)
        await store.continueCurrentSession()
        #expect(store.sendError == "会话正忙")

        store.clearSendError()
        seedInterrupted()
        codeToReturn.set(40940)
        await store.continueCurrentSession()
        #expect(store.sendError == "当前轮次不支持继续，请直接发消息指示")
        #expect(!store.canContinueCurrentSession)

        store.clearSendError()
        seedInterrupted()
        codeToReturn.set(40113)
        await store.continueCurrentSession()
        #expect(store.sendError == "模型未配置或不可用，请先切换模型")
        #expect(store.requestsModelPicker)
        store.dismissModelPickerRequest()
        #expect(!store.requestsModelPicker)
        await client.stopLive()
    }

    @Test("40931 outbox 保存 lastErrorCode，接管后用原 prompt_id 与原 contentData 重发")
    func takeover40931RetriesOriginalRequest() async throws {
        let puts = K11Box<[(path: String, body: [String: Any])]>([])
        let takeoverCalls = K11Box(0)
        let putCount = K11Box(0)
        k11Respond(extra: { request in
            let path = request.url?.path ?? ""
            if path.hasSuffix(":takeover") {
                takeoverCalls.with { $0 += 1 }
                return k11OK(#"{"taken_over":true}"#)
            }
            if path.contains("/prompts/"), request.httpMethod == "PUT" {
                let count = putCount.with { value -> Int in value += 1; return value }
                let body = k11JSONBody(request) ?? [:]
                puts.with { $0.append((path: path, body: body)) }
                if count == 1 {
                    return k11Envelope(code: 40931, message: "会话被其他实例占用")
                }
                let pid = request.url?.lastPathComponent ?? "p"
                return k11OK("{\"prompt_id\":\"\(pid)\",\"status\":\"running\"}")
            }
            return nil
        })
        let (store, client) = try await k11Ready()
        defer { store.disconnect() }
        defer { Task { await client.stopLive() } }

        await store.send("占用消息")
        let item = try #require(store.outbox.first)
        #expect(item.state == .conflict)
        #expect(item.lastErrorCode == 40931)
        let original = try #require(puts.value.first)
        #expect(original.path.contains("/api/v1/sessions/s1/prompts/"))
        let originalContent = try #require(original.body["content"] as? [[String: Any]])
        #expect(originalContent.first?["text"] as? String == "占用消息")

        await store.takeoverAndRetryOutbox(item.id)
        #expect(takeoverCalls.value == 1)
        #expect(puts.value.count == 2)
        #expect(puts.value[1].path == puts.value[0].path)
        let retriedContent = try #require(puts.value[1].body["content"] as? [[String: Any]])
        #expect(retriedContent.first?["text"] as? String == "占用消息")
        #expect(store.outbox.isEmpty)
        #expect(store.selectedSession != nil)
        await client.stopLive()
    }
}
