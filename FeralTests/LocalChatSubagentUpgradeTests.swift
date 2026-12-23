import Foundation
import SwiftData
import SwiftusAgent
import SwiftusCore
import SwiftusFoundation
import SwiftusLLM
import Testing

@testable import Feral

private struct UpgradeTimeoutError: Error {}

private final class UpgradeTimeoutBox<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<T, Error>?
    private var child: _Concurrency.Task<Void, Never>?
    private var timer: _Concurrency.Task<Void, Never>?
    private var settledResult: Result<T, Error>?
    private var cancelledBeforeAttach = false

    func attach(continuation: CheckedContinuation<T, Error>, child: _Concurrency.Task<Void, Never>, timer: _Concurrency.Task<Void, Never>) {
        lock.lock()
        if let result = settledResult {
            lock.unlock()
            timer.cancel(); child.cancel()
            continuation.resume(with: result)
            return
        }
        if cancelledBeforeAttach {
            lock.unlock()
            timer.cancel(); child.cancel()
            continuation.resume(throwing: CancellationError())
            return
        }
        self.continuation = continuation
        self.child = child
        self.timer = timer
        lock.unlock()
    }

    func resume(with result: Result<T, Error>) {
        lock.lock()
        guard settledResult == nil, !cancelledBeforeAttach else { lock.unlock(); return }
        settledResult = result
        let cont = continuation; continuation = nil
        let c = child; child = nil
        let t = timer; timer = nil
        lock.unlock()
        t?.cancel(); c?.cancel()
        cont?.resume(with: result)
    }

    func cancel() {
        lock.lock()
        guard settledResult == nil, !cancelledBeforeAttach else { lock.unlock(); return }
        cancelledBeforeAttach = true
        let cont = continuation; continuation = nil
        let c = child; child = nil
        let t = timer; timer = nil
        lock.unlock()
        t?.cancel(); c?.cancel()
        cont?.resume(throwing: CancellationError())
    }
}

/// 超时立即结算外层 continuation 并取消子任务，绝不等不响应取消的子任务退出（不会挂死 xcodebuild）。
private func withUpgradeTimeout<T: Sendable>(
    seconds: Double = 8,
    _ operation: @escaping @Sendable () async throws -> T
) async throws -> T {
    let box = UpgradeTimeoutBox<T>()
    return try await withTaskCancellationHandler {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<T, Error>) in
            let child = _Concurrency.Task {
                do { box.resume(with: .success(try await operation())) }
                catch { box.resume(with: .failure(error)) }
            }
            let timer = _Concurrency.Task {
                try? await _Concurrency.Task.sleep(for: .milliseconds(max(1, Int(seconds * 1000))))
                if !_Concurrency.Task.isCancelled {
                    box.resume(with: .failure(UpgradeTimeoutError()))
                }
            }
            box.attach(continuation: continuation, child: child, timer: timer)
            if _Concurrency.Task.isCancelled { box.cancel() }
        }
    } onCancel: {
        box.cancel()
    }
}

private final class UpgradeLiveRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [SubAgentLiveEvent] = []
    private var deltasStorage: [String] = []

    func recordLive(_ event: SubAgentLiveEvent) {
        lock.lock(); storage.append(event); lock.unlock()
    }

    func recordDelta(_ delta: String) {
        lock.lock(); deltasStorage.append(delta); lock.unlock()
    }

    var events: [SubAgentLiveEvent] {
        lock.lock(); defer { lock.unlock() }; return storage
    }

    var deltas: [String] {
        lock.lock(); defer { lock.unlock() }; return deltasStorage
    }
}

private final class ConcurrencyMeter: @unchecked Sendable {
    private let lock = NSLock()
    private var running = 0
    private var peakValue = 0
    private var startedTasks: [String] = []

    func begin(_ task: String) {
        lock.lock()
        startedTasks.append(task)
        running += 1
        peakValue = max(peakValue, running)
        lock.unlock()
    }

    func end() {
        lock.lock()
        running -= 1
        lock.unlock()
    }

    var peak: Int { lock.lock(); defer { lock.unlock() }; return peakValue }
    var tasks: [String] { lock.lock(); defer { lock.unlock() }; return startedTasks }
}

private final class LockedBox<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: T
    init(_ value: T) { storage = value }
    var value: T {
        get { lock.lock(); defer { lock.unlock() }; return storage }
        set { lock.lock(); storage = newValue; lock.unlock() }
    }
}

private func toolNames(in request: LlmRequest) -> [String] {
    (request.tools ?? []).compactMap { item in
        item.objectValue?["name"]?.stringValue
            ?? item.objectValue?["function"]?.objectValue?["name"]?.stringValue
    }
}

private func streamOf(_ events: [LlmStreamEvent]) -> AsyncThrowingStream<LlmStreamEvent, Error> {
    AsyncThrowingStream { continuation in
        for event in events { continuation.yield(event) }
        continuation.finish()
    }
}

/// 记录子代理请求参数；子代理用流式回应，主代理 spawn 一次后汇总。
@ContextTreeActor
private final class ChildCaptureLlm: LlmProvider {
    let name = "child-capture"
    private(set) var childOptions: [String: JSONValue]?
    private(set) var childOptionsWasNonNil = false
    private(set) var childHeaders: [String: String]?
    private(set) var childSystem: String?
    private(set) var lastParentSystem: String?
    private(set) var parentToolNames: [String] = []
    private var parentCalls = 0

    func chat(_ request: LlmRequest) async throws -> LlmResult {
        let isChild = request.messages.first?.content.contains("内部子助手") == true
        if isChild {
            captureChild(request)
            return LlmResult(content: "子简报", provider: name, model: name)
        }
        parentToolNames = toolNames(in: request)
        lastParentSystem = request.messages.first?.content
        parentCalls += 1
        if parentCalls == 1 {
            var result = LlmResult(content: "", provider: name, model: name)
            result.toolCalls = [LlmToolCall(id: "sp-1", name: "spawn_agent", arguments: #"{"task":"查一个事实","name":"资料员"}"#)]
            return result
        }
        return LlmResult(content: "主汇总", provider: name, model: name)
    }

    func chatStream(_ request: LlmRequest) -> AsyncThrowingStream<LlmStreamEvent, Error> {
        let isChild = request.messages.first?.content.contains("内部子助手") == true
        if isChild {
            captureChild(request)
            return streamOf([.textDelta("子简报"), .done(LlmStreamDone())])
        }
        return streamOf([])
    }

    private func captureChild(_ request: LlmRequest) {
        childOptions = request.options
        childOptionsWasNonNil = request.options != nil
        childHeaders = request.headers
        childSystem = request.messages.first?.content
    }
}

/// 主代理一次发出 `tasks` 三个任务；每个子代理前两步都搜同一 query（仅空白/大小写不同），第三步给简报。
@ContextTreeActor
private final class BatchRealChildLlm: LlmProvider {
    let name = "batch-real-child"

    func chat(_ request: LlmRequest) async throws -> LlmResult {
        var result = LlmResult(content: "", provider: name, model: name)
        let isChild = request.messages.first?.content.contains("内部子助手") == true
        if isChild {
            result.content = "子简报"
            return result
        }
        let parentCalls = request.messages.filter { $0.role == "assistant" }.count
        if parentCalls == 0 {
            result.toolCalls = [LlmToolCall(
                id: "batch-1",
                name: "spawn_agent",
                arguments: #"{"tasks":[{"task":"调研甲","name":"甲"},{"task":"调研乙","name":"乙"},{"task":"调研丙","name":"丙"}]}"#
            )]
            return result
        }
        result.content = "整合最终回答"
        return result
    }

    func chatStream(_ request: LlmRequest) -> AsyncThrowingStream<LlmStreamEvent, Error> {
        let isChild = request.messages.first?.content.contains("内部子助手") == true
        guard isChild else { return streamOf([]) }
        let assistantRounds = request.messages.filter { $0.role == "assistant" }.count
        if assistantRounds == 0 {
            var done = LlmStreamDone()
            done.toolCalls = [LlmToolCall(id: "q1", name: "web_search", arguments: #"{"query":"Swift 并发"}"#)]
            return streamOf([.done(done)])
        }
        if assistantRounds == 1 {
            var done = LlmStreamDone()
            done.toolCalls = [LlmToolCall(id: "q2", name: "web_search", arguments: #"{"query":"  swift   并发 "}"#)]
            return streamOf([.done(done)])
        }
        let taskText = request.messages.first { $0.role == "user" }?.content ?? "子任务"
        let shortTask = taskText.components(separatedBy: "\n").first ?? taskText
        return streamOf([
            .textDelta("简报-\(shortTask)：核心结论"),
            .done(LlmStreamDone()),
        ])
    }
}

/// 主代理第一步直接调 web_search，第二步给答案。
@ContextTreeActor
private final class ParentDirectSearchLlm: LlmProvider {
    let name = "parent-search"
    private var calls = 0
    private(set) var seenToolNames: [String] = []

    func chat(_ request: LlmRequest) async throws -> LlmResult {
        seenToolNames = toolNames(in: request)
        calls += 1
        var result = LlmResult(content: "", provider: name, model: name)
        if calls == 1 {
            result.toolCalls = [LlmToolCall(id: "s1", name: "web_search", arguments: #"{"query":"今天月球距离"}"#)]
            return result
        }
        result.content = "直接快搜结论"
        return result
    }

    func chatStream(_ request: LlmRequest) -> AsyncThrowingStream<LlmStreamEvent, Error> {
        streamOf([])
    }
}

/// 主代理最终回答走流式分片；可选先输出一段带工具调用的中间文本再进入最终回答。
@ContextTreeActor
private final class StreamingMainLlm: LlmProvider {
    let name = "streaming-main"
    private let emitIntermediateStep: Bool
    private var parentCalls = 0

    init(emitIntermediateStep: Bool = false) {
        self.emitIntermediateStep = emitIntermediateStep
    }

    func chat(_ request: LlmRequest) async throws -> LlmResult {
        parentCalls += 1
        if emitIntermediateStep, parentCalls == 1 {
            var result = LlmResult(content: "我先查一下", provider: name, model: name)
            result.toolCalls = [LlmToolCall(id: "s1", name: "web_search", arguments: #"{"query":"A"}"#)]
            return result
        }
        return LlmResult(content: "最终答案正文", provider: name, model: name)
    }

    func chatStream(_ request: LlmRequest) -> AsyncThrowingStream<LlmStreamEvent, Error> {
        parentCalls += 1
        if emitIntermediateStep, parentCalls == 1 {
            var done = LlmStreamDone()
            done.toolCalls = [LlmToolCall(id: "s1", name: "web_search", arguments: #"{"query":"A"}"#)]
            return streamOf([.textDelta("我先查一下"), .done(done)])
        }
        return streamOf([
            .textDelta("最终"),
            .textDelta("答案"),
            .textDelta("正文"),
            .done(LlmStreamDone()),
        ])
    }
}

@Suite("子代理并发流式与思考档升级", .serialized)
struct LocalChatSubagentUpgradeTests {
    // MARK: - 主代理工具与思考档

    @Test("parentTools 注册 web_search 且不重复注册 web_fetch，主代理可直接快搜")
    @ContextTreeActor
    func parentHasWebSearchAndUsesItDirectly() async throws {
        let context = Context.root(name: "c4-parent-search")
        let broker = await MainActor.run { AgentQuestionBroker() }
        let searchCounter = LockedBox(0)
        let llm = ParentDirectSearchLlm()
        let runner = AgentRunner(
            context: context,
            provider: llm,
            sessionID: UUID(),
            questionBroker: broker,
            search: { query, _, _ in
                searchCounter.value += 1
                return SearchBundle(hits: [SearchHit(title: query, url: "https://example.com/moon")], pages: [])
            }
        )

        let result = try await withUpgradeTimeout {
            try await runner.run(
                system: "system",
                conversation: [],
                question: "月球现在多远",
                images: [],
                headers: [:]
            ) { _ in } onLive: { _ in }
        }

        #expect(result.reply == "直接快搜结论")
        #expect(searchCounter.value == 1, "主代理应能直接调 web_search，实际搜索次数 \(searchCounter.value)")
        #expect(llm.seenToolNames.contains("web_search"))
        #expect(llm.seenToolNames.contains("spawn_agent"))
        #expect(llm.seenToolNames.contains("web_fetch"))
        #expect(llm.seenToolNames.contains("ask_user"))
        #expect(llm.seenToolNames.filter { $0 == "web_fetch" }.count == 1, "web_fetch 不得重复注册")
        #expect(llm.seenToolNames.filter { $0 == "web_search" }.count == 1, "web_search 不得重复注册")
        #expect(result.subagents.isEmpty)
    }

    @Test("子代理思考档用轻量 low 而非主模型 max，且保留 headers")
    @ContextTreeActor
    func childUsesLightThinkingOptionsAndKeepsHeaders() async throws {
        let context = Context.root(name: "c4-child-options")

        // 1) 支持 low 的模型：显式 light 选项（复用 C1 非 nil helper）落到子代理请求
        let lowModel = ChatModel(
            id: "deepseek-v4.1-flash",
            title: "Flash",
            note: "测试",
            reasoningEfforts: [.low, .high, .max]
        )
        let lightOptions = ContextCompactor.compactionOptions(for: lowModel)
        #expect(lightOptions["reasoning_effort"]?.stringValue == "low")

        let llm = ChildCaptureLlm()
        let broker = await MainActor.run { AgentQuestionBroker() }
        let runner = AgentRunner(
            context: context,
            provider: llm,
            sessionID: UUID(),
            questionBroker: broker,
            childOptions: lightOptions
        )
        _ = try await withUpgradeTimeout {
            try await runner.run(
                system: "system",
                conversation: [],
                question: "帮我查",
                images: [],
                headers: ["x-opencode-session": "session-c4-123"]
            ) { _ in } onLive: { _ in }
        }

        #expect(llm.childOptionsWasNonNil)
        #expect(llm.childOptions?["reasoning_effort"]?.stringValue == "low")
        #expect(llm.childOptions?.values.contains(.string("max")) != true, "子代理 options 不得混入用户 max 档")
        #expect(llm.childHeaders?["x-opencode-session"] == "session-c4-123")

        // 2) 默认路径（不传 childOptions）：子代理 options 非 nil 且绝不是 max 档
        let defaultLLM = ChildCaptureLlm()
        let defaultRunner = AgentRunner(
            context: context,
            provider: defaultLLM,
            sessionID: UUID(),
            questionBroker: broker
        )
        _ = try await withUpgradeTimeout {
            try await defaultRunner.run(
                system: "system",
                conversation: [],
                question: "默认路径",
                images: [],
                headers: [:]
            ) { _ in } onLive: { _ in }
        }
        #expect(defaultLLM.childOptionsWasNonNil, "默认子代理 options 必须显式非 nil，防回落主模型 max")
        #expect(defaultLLM.childOptions?["reasoning_effort"]?.stringValue != "max")
        if ChatLlmConfig.selectedModel.reasoningEfforts.contains(.low) {
            #expect(defaultLLM.childOptions?["reasoning_effort"]?.stringValue == "low")
        }
    }

    @Test("不支持 low 的 max-only 模型子代理也拿到非 nil 空 options 阻断回落 max")
    @ContextTreeActor
    func maxOnlyModelGetsNonNilEmptyOptions() async throws {
        let maxOnly = ChatModel(
            id: "kimi-k3",
            title: "K3",
            note: "测试",
            reasoningEfforts: [.max]
        )
        let options = ContextCompactor.compactionOptions(for: maxOnly)
        #expect(options.isEmpty)

        let context = Context.root(name: "c4-max-only")
        let broker = await MainActor.run { AgentQuestionBroker() }
        let llm = ChildCaptureLlm()
        let runner = AgentRunner(
            context: context,
            provider: llm,
            sessionID: UUID(),
            questionBroker: broker,
            childOptions: options
        )
        _ = try await withUpgradeTimeout {
            try await runner.run(
                system: "system",
                conversation: [],
                question: "测试 max-only",
                images: [],
                headers: ["x-opencode-session": "s-max"]
            ) { _ in } onLive: { _ in }
        }
        #expect(llm.childOptionsWasNonNil, "max-only 模型子代理 options 不能为 nil（nil 会触发 provider 回落用户 max）")
        #expect(llm.childOptions?["reasoning_effort"] == nil)
        #expect(llm.childHeaders?["x-opencode-session"] == "s-max")
    }

    @Test("子代理 system prompt 含当前日期时区、语言要求与四段简报格式")
    @ContextTreeActor
    func childPromptHasDateAndFourSections() async throws {
        let context = Context.root(name: "c4-child-prompt")
        let broker = await MainActor.run { AgentQuestionBroker() }
        let llm = ChildCaptureLlm()
        let runner = AgentRunner(
            context: context,
            provider: llm,
            sessionID: UUID(),
            questionBroker: broker
        )
        _ = try await withUpgradeTimeout {
            try await runner.run(
                system: "system",
                conversation: [],
                question: "测试 prompt",
                images: [],
                headers: [:]
            ) { _ in } onLive: { _ in }
        }

        let prompt = try #require(llm.childSystem)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone.current
        formatter.dateFormat = "yyyy-MM-dd"
        let today = formatter.string(from: Date())

        #expect(prompt.contains("内部子助手"), "保留「内部子助手」标识兼容现有测试与识别")
        #expect(prompt.contains(today), "子代理 system 应含当天日期 \(today)，实际：\(prompt)")
        #expect(prompt.contains(TimeZone.current.identifier))
        #expect(prompt.contains("语言"))
        #expect(prompt.contains("## 核心结论"))
        #expect(prompt.contains("关键数据"))
        #expect(prompt.contains("来源链接"))
        #expect(prompt.contains("未证实"))
        #expect(prompt.contains("URL"))
    }

    // MARK: - LocalSpawnAgentTool 并发 tasks

    @Test("spawn_agent schema 保留单任务字段并新增 tasks 数组")
    @ContextTreeActor
    func spawnSchemaKeepsLegacyFieldsAndAddsTasks() {
        let tool = LocalSpawnAgentTool(
            host: Context.root(name: "c4-schema"),
            llm: ChildCaptureLlm(),
            tools: ToolRegistry(),
            onLive: { _ in }
        )
        let names = tool.params.map(\.name)
        for expected in ["task", "name", "avatar", "tools", "max_rounds", "tasks"] {
            #expect(names.contains(expected), "schema 缺少 \(expected)")
        }
        let schemaObject = tool.schema.objectValue
        let parameters = schemaObject?["parameters"]?.objectValue
        let properties = parameters?["properties"]?.objectValue
        #expect(properties?["tasks"] != nil)
        #expect(properties?["task"] != nil)
    }

    @Test("tasks 三个子任务并发执行：总耗时小于串行且峰值 2–3，返回结构化合并结果")
    @ContextTreeActor
    func batchTasksRunConcurrently() async throws {
        let meter = ConcurrencyMeter()
        let live = UpgradeLiveRecorder()
        let tool = LocalSpawnAgentTool(
            host: Context.root(name: "c4-batch"),
            llm: ChildCaptureLlm(),
            tools: ToolRegistry(),
            defaultTools: ["web_search"],
            onLive: { live.recordLive($0) },
            subTaskExecutor: { request, _ in
                meter.begin(request.task)
                defer { meter.end() }
                try? await _Concurrency.Task.sleep(for: .milliseconds(50))
                return SubAgentResult(
                    status: "success",
                    output: "简报-\(request.task)",
                    rounds: 2,
                    toolCalls: ["web_search"]
                )
            }
        )

        let start = Date()
        let result = try await withUpgradeTimeout(seconds: 4) {
            try await tool.call(ToolContext(ToolCall(
                name: "spawn_agent",
                arguments: [
                    "tasks": .array([
                        .object(["task": .string("任务甲"), "name": .string("甲员")]),
                        .object(["task": .string("任务乙"), "name": .string("乙员")]),
                        .object(["task": .string("任务丙"), "name": .string("丙员")]),
                    ]),
                ]
            )))
        }
        let elapsed = Date().timeIntervalSince(start)

        #expect(!result.failed)
        #expect(elapsed < 0.12, "3 个 50ms 任务并发总耗时应 < 120ms（串行为 150ms+），实测 \(elapsed * 1000)ms")
        #expect(meter.peak >= 2 && meter.peak <= 3, "并发峰值应在 2–3 之间，实测 \(meter.peak)")
        for token in ["甲员", "乙员", "丙员", "简报-任务甲", "简报-任务乙", "简报-任务丙"] {
            #expect(result.content.contains(token), "合并文本缺少 \(token)")
        }
        #expect(result.value?.objectValue?["results"]?.arrayValue?.count == 3)
        #expect(live.events.filter { if case .started = $0 { return true }; return false }.count == 3)
        #expect(live.events.filter { if case .finished = $0 { return true }; return false }.count == 3)
    }

    @Test("tasks 最多取前 3 项，单个子任务失败/停止不拖垮整组")
    @ContextTreeActor
    func batchTasksCapsAtThreeAndIsolatesFailures() async throws {
        let meter = ConcurrencyMeter()
        let tool = LocalSpawnAgentTool(
            host: Context.root(name: "c4-batch-fail"),
            llm: ChildCaptureLlm(),
            tools: ToolRegistry(),
            onLive: { _ in },
            subTaskExecutor: { request, _ in
                meter.begin(request.task)
                defer { meter.end() }
                if request.task.contains("爆炸") {
                    throw NSError(domain: "child-fail", code: 42, userInfo: [NSLocalizedDescriptionKey: "子任务网络爆炸"])
                }
                if request.task.contains("停止") {
                    return SubAgentResult(status: "stopped", output: "子代理已停止。", rounds: 1, toolCalls: [])
                }
                return SubAgentResult(status: "success", output: "正常结果-\(request.task)", rounds: 1, toolCalls: [])
            }
        )

        let tasks: [JSONValue] = [
            .object(["task": .string("正常一"), "name": .string("一号")]),
            .object(["task": .string("爆炸二"), "name": .string("二号")]),
            .object(["task": .string("停止三"), "name": .string("三号")]),
            .object(["task": .string("超出的第四项"), "name": .string("四号")]),
        ]
        let result = try await withUpgradeTimeout(seconds: 4) {
            try await tool.call(ToolContext(ToolCall(
                name: "spawn_agent",
                arguments: ["tasks": .array(tasks)]
            )))
        }

        #expect(!result.failed, "单个子代理失败不应让整个 group 失败抛错")
        #expect(meter.tasks.count == 3, "tasks 最多只执行前 3 项，实际 \(meter.tasks.count)")
        #expect(!meter.tasks.contains("超出的第四项"))
        #expect(result.content.contains("正常结果-正常一"))
        #expect(result.content.contains("爆炸") || result.content.contains("失败"), "应包含失败子代理的错误说明：\(result.content)")
        #expect(result.content.contains("已停止"))
        let results = result.value?.objectValue?["results"]?.arrayValue
        #expect(results?.count == 3)
        let statuses = results?.compactMap { $0.objectValue?["status"]?.stringValue } ?? []
        #expect(statuses.contains("success"))
        #expect(statuses.contains("failed"))
        #expect(statuses.contains("stopped"))
    }

    @Test("单任务 task 路径行为与返回结构保持兼容")
    @ContextTreeActor
    func singleTaskPathRemainsCompatible() async throws {
        let tool = LocalSpawnAgentTool(
            host: Context.root(name: "c4-single"),
            llm: ChildCaptureLlm(),
            tools: ToolRegistry(),
            onLive: { _ in },
            subTaskExecutor: { _, _ in
                SubAgentResult(status: "success", output: "单任务简报", rounds: 1, toolCalls: [])
            }
        )
        let result = try await withUpgradeTimeout {
            try await tool.call(ToolContext(ToolCall(
                name: "spawn_agent",
                arguments: ["task": .string("单独查一下"), "name": .string("资料员"), "avatar": .string("📚")]
            )))
        }
        #expect(!result.failed)
        #expect(result.content == "单任务简报")
        #expect(result.value?.objectValue?["status"]?.stringValue == "success")
        #expect(result.value?.objectValue?["output"]?.stringValue == "单任务简报")
        #expect(result.value?.objectValue?["name"]?.stringValue == "资料员")
        #expect(result.value?.objectValue?["avatar"]?.stringValue == "📚")
    }

    // MARK: - input XML 格式与主循环流式

    @Test("AgentRunner.input 用 XML 角色标签包裹历史与当前问题")
    @ContextTreeActor
    func inputUsesXMLRoleTags() {
        let text = AgentRunner.input(
            conversation: [
                LlmMessage("user", "第一问"),
                LlmMessage("assistant", "第一答"),
            ],
            question: "第二问"
        )
        #expect(text.contains("<conversation_history>"))
        #expect(text.contains("</conversation_history>"))
        #expect(text.contains("<user>"))
        #expect(text.contains("第一问"))
        #expect(text.contains("</user>"))
        #expect(text.contains("<assistant>"))
        #expect(text.contains("第一答"))
        #expect(text.contains("</assistant>"))
        #expect(text.contains("<current_request>"))
        #expect(text.contains("第二问"))
        #expect(text.contains("</current_request>"))
        #expect(!text.contains("用户："), "不再用裸中文前缀拼历史")

        guard let closeHistory = text.range(of: "</conversation_history>")?.upperBound,
              let openCurrent = text.range(of: "<current_request>")?.lowerBound else {
            Issue.record("缺少预期标签边界")
            return
        }
        #expect(closeHistory <= openCurrent, "当前问题必须在历史之后")

        let emptyHistory = AgentRunner.input(conversation: [], question: "只有当前问题")
        #expect(emptyHistory.contains("只有当前问题"))
        #expect(emptyHistory.contains("<current_request>"))
    }

    @Test("主 loop onStream 多次回调 onMainTextDelta 且最终结果不重复")
    @ContextTreeActor
    func agentRunnerStreamsMainDeltas() async throws {
        let context = Context.root(name: "c4-main-stream")
        let broker = await MainActor.run { AgentQuestionBroker() }
        let llm = StreamingMainLlm()
        let runner = AgentRunner(
            context: context,
            provider: llm,
            sessionID: UUID(),
            questionBroker: broker,
            search: { _, _, _ in SearchBundle.empty }
        )
        let recorder = UpgradeLiveRecorder()
        let result = try await withUpgradeTimeout {
            try await runner.run(
                system: "system",
                conversation: [],
                question: "流式回答我",
                images: [],
                headers: [:],
                onEvent: { _ in },
                onLive: { _ in },
                onMainTextDelta: { recorder.recordDelta($0) }
            )
        }
        #expect(recorder.deltas.count >= 3, "流式回调应多次触发，实际 \(recorder.deltas.count) 次")
        #expect(recorder.deltas.joined() == "最终答案正文")
        #expect(result.reply == "最终答案正文")
    }

    @Test("主 loop 显式闭包桥接主回答流式且中间工具步文本可重置")
    @ContextTreeActor
    func agentRunnerExplicitClosureStreamAndIntermediateReset() async throws {
        let context = Context.root(name: "c4-main-explicit-closure")
        let broker = await MainActor.run { AgentQuestionBroker() }
        let recorder = UpgradeLiveRecorder()
        let resetCount = LockedBox(0)

        let runner = AgentRunner(
            context: context,
            provider: StreamingMainLlm(emitIntermediateStep: true),
            sessionID: UUID(),
            questionBroker: broker,
            search: { _, _, _ in SearchBundle(hits: [SearchHit(title: "A", url: "https://a.com")], pages: []) }
        )
        let result = try await withUpgradeTimeout {
            try await runner.run(
                system: "system",
                conversation: [],
                question: "先搜再答",
                images: [],
                headers: [:],
                onEvent: { _ in },
                onLive: { _ in },
                onMainTextDelta: { recorder.recordDelta($0) },
                onMainStreamReset: { resetCount.value += 1 }
            )
        }

        #expect(result.reply == "最终答案正文")
        #expect(resetCount.value >= 1, "中间步骤的工具前文本后应发 reset 清掉草稿")
        #expect(recorder.deltas.contains("最终"))
    }

    // MARK: - ChatStore 流式落库与停止/恢复/压缩

    @Test("ChatStore 子代理模式流式更新 streamingText 且最终落库 content 只出现一次")
    @MainActor
    func chatStoreAgentStreamingPersistsOnce() async throws {
        let context = try makeIsolatedContext()
        let defaults = isolatedDefaults()
        let box = LockedBox("")
        var storeRef: ChatStore?
        let store = ChatStore(
            modelContext: context,
            runtime: RuntimeStore(),
            defaults: defaults,
            agentRunner: { _, _, _, _, _, callbacks in
                callbacks.onMainTextDelta("最终")
                callbacks.onMainTextDelta("完整")
                callbacks.onMainTextDelta("回答")
                // 模拟流式发布节流窗口，验证落库前 UI 已看到流式文本
                for _ in 0..<40 {
                    if storeRef?.streamingText == "最终完整回答" { break }
                    try? await _Concurrency.Task.sleep(for: .milliseconds(10))
                }
                box.value = storeRef?.streamingText ?? ""
                return AgentRunResult(
                    reply: "最终完整回答",
                    subagents: [SubAgentRun(task: "子任务", status: "success", output: "简报", rounds: 1, tools: ["web_search"])],
                    steps: 2
                )
            }
        )
        storeRef = store
        store.setAgentEnabled(true)
        store.reload()
        defer { cleanUpConversation(store.conversationID, in: context, defaults: defaults) }

        try await withUpgradeTimeout(seconds: 6) {
            await store.send("请调研", searchEnabled: false)
        }

        #expect(box.value == "最终完整回答", "落库前 streamingText 应已流式显示，实际 \(box.value)")
        let assistantMessages = store.messages.filter { $0.role == .assistant }
        #expect(assistantMessages.count == 1)
        let reply = try #require(assistantMessages.last)
        #expect(reply.content == "最终完整回答")
        #expect(reply.content.components(separatedBy: "最终完整回答").count - 1 == 1, "最终文本只出现一次不重复拼接")
        #expect(reply.wasStopped == false)
        #expect(store.streamingText.isEmpty)
        #expect(!store.isSending)
    }

    @Test("流式中间草稿与最终返回不一致时以 loop.run 最终文本覆盖")
    @MainActor
    func chatStoreFinalReplyOverridesMismatchedStream() async throws {
        let context = try makeIsolatedContext()
        let defaults = isolatedDefaults()
        let store = ChatStore(
            modelContext: context,
            runtime: RuntimeStore(),
            defaults: defaults,
            agentRunner: { _, _, _, _, _, callbacks in
                callbacks.onMainTextDelta("我先查一下")
                callbacks.onMainStreamReset()
                callbacks.onMainTextDelta("临时草稿")
                return AgentRunResult(reply: "覆盖后的定稿", subagents: [], steps: 2)
            }
        )
        store.setAgentEnabled(true)
        store.reload()
        defer { cleanUpConversation(store.conversationID, in: context, defaults: defaults) }

        try await withUpgradeTimeout(seconds: 6) {
            await store.send("测试覆盖", searchEnabled: false)
        }
        let reply = try #require(store.messages.last(where: { $0.role == .assistant }))
        #expect(reply.content == "覆盖后的定稿")
        #expect(!reply.content.contains("临时草稿"))
        #expect(!reply.content.contains("我先查一下"))
    }

    @Test("用户手动停止子代理流式保留已流出部分并标 wasStopped，不拼已停止后缀")
    @MainActor
    func chatStoreAgentManualStopKeepsPartialStream() async throws {
        let context = try makeIsolatedContext()
        let defaults = isolatedDefaults()
        let started = LockedBox(false)
        let store = ChatStore(
            modelContext: context,
            runtime: RuntimeStore(),
            defaults: defaults,
            agentRunner: { _, _, _, _, _, callbacks in
                callbacks.onMainTextDelta("已经流出来的部分结论")
                started.value = true
                try await _Concurrency.Task.sleep(for: .seconds(30))
                return AgentRunResult(reply: "不该返回", subagents: [], steps: 0)
            }
        )
        store.setAgentEnabled(true)
        store.reload()
        defer { cleanUpConversation(store.conversationID, in: context, defaults: defaults) }

        let sendTask = _Concurrency.Task { @MainActor in
            await store.send("停下来", searchEnabled: false)
        }
        try await waitUntil(timeout: 3) { started.value && !store.streamingText.isEmpty }
        store.stop()
        try await withUpgradeTimeout(seconds: 5) {
            await sendTask.value
        }

        let reply = try #require(store.messages.last)
        #expect(reply.role == .assistant)
        #expect(reply.content == "已经流出来的部分结论")
        #expect(reply.wasStopped)
        #expect(!reply.content.contains("已停止"))
        #expect(!store.isSending)
        #expect(store.streamingText.isEmpty)
    }

    @Test("退后台取消不落半截不报错，回前台自动重发且不重复落用户消息")
    @MainActor
    func chatStoreAgentBackgroundInterruptionResumes() async throws {
        let context = try makeIsolatedContext()
        let defaults = isolatedDefaults()
        let attempts = LockedBox(0)
        let firstStarted = LockedBox(false)
        let store = ChatStore(
            modelContext: context,
            runtime: RuntimeStore(),
            defaults: defaults,
            agentRunner: { _, _, _, _, _, callbacks in
                attempts.value += 1
                if attempts.value == 1 {
                    callbacks.onMainTextDelta("后台前的半截")
                    firstStarted.value = true
                    try await _Concurrency.Task.sleep(for: .seconds(30))
                    return AgentRunResult(reply: "不应到达", subagents: [], steps: 0)
                }
                callbacks.onMainTextDelta("恢复后的")
                return AgentRunResult(reply: "恢复后的完整答案", subagents: [], steps: 1)
            }
        )
        store.setAgentEnabled(true)
        store.reload()
        defer { cleanUpConversation(store.conversationID, in: context, defaults: defaults) }

        let sendTask = _Concurrency.Task { @MainActor in
            await store.send("后台恢复测试", searchEnabled: false)
        }
        try await waitUntil(timeout: 3) { firstStarted.value }
        store.setAppActive(false)
        try await withUpgradeTimeout(seconds: 5) { await sendTask.value }

        #expect(store.messages.filter { $0.role == .assistant }.isEmpty, "退后台中断不留半截回答")
        #expect(store.messages.filter { $0.role == .failure }.isEmpty, "退后台中断不报错误气泡")

        store.setAppActive(true)
        try await waitUntil(timeout: 5) {
            store.messages.contains { $0.role == .assistant && $0.content == "恢复后的完整答案" }
        }
        #expect(attempts.value == 2)
        #expect(store.messages.filter { $0.role == .user }.count == 1, "恢复重发不重复落用户消息")
    }

    @Test("receiveAgent 溢出错误触发 C1 压缩重试且不混入上次失败残片")
    @MainActor
    func chatStoreAgentOverflowCompactionRetry() async throws {
        let context = try makeIsolatedContext()
        let defaults = isolatedDefaults()
        let compactionCalls = LockedBox(0)
        let agentCalls = LockedBox(0)
        let priorCid = KimiConversationStore.current(in: defaults)
        context.insert(KimiChatMessage(role: .user, content: "更早的未覆盖调研背景问题", createdAt: Date(timeIntervalSince1970: 100), conversationID: priorCid))
        context.insert(KimiChatMessage(role: .assistant, content: "更早的未覆盖调研背景回答", createdAt: Date(timeIntervalSince1970: 101), conversationID: priorCid))
        try context.save()
        let store = ChatStore(
            modelContext: context,
            runtime: RuntimeStore(),
            defaults: defaults,
            compactionRunner: { _, _, _ in
                compactionCalls.value += 1
                return "压缩后的接棒摘要"
            },
            agentRunner: { _, _, _, _, _, callbacks in
                agentCalls.value += 1
                if agentCalls.value == 1 {
                    callbacks.onMainTextDelta("失败尝试残片")
                    throw LlmException("test", "maximum context length exceeded", statusCode: 413)
                }
                return AgentRunResult(reply: "压缩重试后的答案", subagents: [], steps: 1)
            }
        )
        store.setAgentEnabled(true)
        store.reload()
        defer { cleanUpConversation(store.conversationID, in: context, defaults: defaults) }

        try await withUpgradeTimeout(seconds: 8) {
            await store.send("长对话调研", searchEnabled: false)
        }

        #expect(agentCalls.value == 2, "溢出后应重试一次子代理主循环，实际 \(agentCalls.value) 次")
        #expect(compactionCalls.value >= 1, "溢出重试前应触发压缩")
        let reply = try #require(store.messages.last(where: { $0.role == .assistant }))
        #expect(reply.content == "压缩重试后的答案")
        #expect(!reply.content.contains("失败尝试残片"))
    }

    @Test("真实子 loop 批量并发：每个子代理独立去重缓存、结果快照按序展开")
    @ContextTreeActor
    func realChildLoopsHaveIndependentDedupeCaches() async throws {
        let context = Context.root(name: "c4-real-batch-children")
        let broker = await MainActor.run { AgentQuestionBroker() }
        let searchCount = LockedBox(0)
        let llm = BatchRealChildLlm()
        let runner = AgentRunner(
            context: context,
            provider: llm,
            sessionID: UUID(),
            questionBroker: broker,
            search: { query, _, _ in
                searchCount.value += 1
                try? await _Concurrency.Task.sleep(for: .milliseconds(10))
                return SearchBundle(
                    hits: [SearchHit(title: "命中-\(query)", url: "https://example.com/batch")],
                    pages: []
                )
            }
        )
        let live = UpgradeLiveRecorder()
        let result = try await withUpgradeTimeout {
            try await runner.run(
                system: "system",
                conversation: [],
                question: "并行调研三个方向",
                images: [],
                headers: [:]
            ) { _ in } onLive: { live.recordLive($0) }
        }

        #expect(result.reply == "整合最终回答")
        #expect(result.subagents.count == 3, "批量 tasks 的 3 个子代理都应进入 SubAgentRun 快照，实际 \(result.subagents.count)")
        #expect(result.subagents.map(\.name) == ["甲", "乙", "丙"])
        #expect(result.subagents.map(\.status) == ["success", "success", "success"])
        for sub in result.subagents {
            #expect(sub.output.contains(sub.task))
            #expect(sub.tools.contains("web_search"))
        }
        // 每个子代理内部第二次同规范化 query 命中自身缓存（3 个子代理共 6 次工具调用只打 3 次底层），
        // 但子代理之间缓存互不共享（若跨子代理共享缓存则只会打 1 次）。
        #expect(searchCount.value == 3, "3 个子代理各自独立去重：预期底层搜索 3 次，实际 \(searchCount.value) 次")
        let startedIDs = live.events.compactMap { event -> Int? in
            if case .started(let id, _, _, _) = event { return id }
            return nil
        }.sorted()
        #expect(startedIDs == [0, 1, 2])
    }

    @Test("parentInstruction 写明快搜边界、简报写法与不重复子代理搜索")
    @ContextTreeActor
    func parentInstructionCoversBriefingRules() async throws {
        let context = Context.root(name: "c4-parent-instruction")
        let broker = await MainActor.run { AgentQuestionBroker() }
        let llm = ChildCaptureLlm()
        let runner = AgentRunner(
            context: context,
            provider: llm,
            sessionID: UUID(),
            questionBroker: broker
        )
        _ = try await withUpgradeTimeout {
            try await runner.run(
                system: "基础系统提示",
                conversation: [],
                question: "测试主提示词",
                images: [],
                headers: [:]
            ) { _ in } onLive: { _ in }
        }
        // ChildCaptureLlm 第二轮主请求的系统消息包含 parentInstruction
        let systemText = llm.lastParentSystem ?? ""
        #expect(systemText.contains("直接调 web_search"))
        #expect(systemText.contains("spawn_agent"))
        #expect(systemText.contains("刚进屋"))
        #expect(systemText.contains("来源链接"))
        #expect(systemText.contains("只有你看得到"))
    }

    // MARK: - 测试辅助

    @MainActor
    private func waitUntil(
        timeout: TimeInterval = 3,
        _ condition: @escaping @MainActor () -> Bool
    ) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition(), Date() < deadline {
            try await _Concurrency.Task.sleep(for: .milliseconds(20))
        }
        #expect(condition(), "等待条件超时")
    }

    @MainActor
    private func makeIsolatedContext() throws -> ModelContext {
        // 共享 TestStore 容器 mainContext（避免每用例新建磁盘容器与跨 actor ModelContext）；
        // 每个测试用独立 conversationID，测试结束只删自己 conversationID 的行。
        return TestStore.container.mainContext
    }

    @MainActor
    private func cleanUpConversation(_ cid: UUID, in context: ModelContext, defaults: UserDefaults) {
        let p = #Predicate<KimiChatMessage> { $0.conversationID == cid }
        if let messages = try? context.fetch(FetchDescriptor<KimiChatMessage>(predicate: p)) {
            for message in messages {
                for attachment in message.attachments { context.delete(attachment) }
                context.delete(message)
            }
        }
        let sp = #Predicate<ChatContextSummary> { $0.conversationID == cid }
        if let summaries = try? context.fetch(FetchDescriptor<ChatContextSummary>(predicate: sp)) {
            for summary in summaries { context.delete(summary) }
        }
        try? context.save()
        if let suite = defaults.string(forKey: "__testSuiteName") {
            defaults.removeObject(forKey: "__testSuiteName")
            defaults.removePersistentDomain(forName: suite)
        }
    }

    @MainActor
    private func isolatedDefaults() -> UserDefaults {
        let suite = "c4-chat-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.set(suite, forKey: "__testSuiteName")
        KimiConversationStore.startNew(in: defaults)
        return defaults
    }
}
