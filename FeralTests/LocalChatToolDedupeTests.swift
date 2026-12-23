import Foundation
import SwiftusAgent
import SwiftusCore
import SwiftusFoundation
import Testing

@testable import Feral

private final class DedupeSearchCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var countStorage = 0
    private var failuresRemaining: Int

    init(failuresRemaining: Int = 0) {
        self.failuresRemaining = failuresRemaining
    }

    var count: Int {
        lock.lock()
        defer { lock.unlock() }
        return countStorage
    }

    func search(query: String, limit: Int, sessionID: UUID) throws -> SearchBundle {
        lock.lock()
        countStorage += 1
        let shouldFail = failuresRemaining > 0
        if shouldFail { failuresRemaining -= 1 }
        lock.unlock()
        if shouldFail {
            throw NSError(
                domain: "dedupe-test",
                code: 503,
                userInfo: [NSLocalizedDescriptionKey: "搜索网关暂不可用"]
            )
        }
        return SearchBundle(
            hits: [SearchHit(title: "结果-\(query)", url: "https://example.com/hit", snippet: "摘要")],
            pages: []
        )
    }
}

@ContextTreeActor
private final class DummyCountingTool: Tool {
    let name: String
    let description = "测试工具"
    let params: [ParamSpec] = [.string("query", description: "q")]
    private var calls = 0

    init(name: String) {
        self.name = name
    }

    func call(_ context: ToolContext) async throws -> ToolResult {
        calls += 1
        return .success("dummy-output-\(calls)")
    }
}

private final class DedupeTimeoutBox<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<T, Error>?
    private var child: _Concurrency.Task<Void, Never>?
    private var timer: _Concurrency.Task<Void, Never>?
    private var settled = false

    func attach(continuation: CheckedContinuation<T, Error>, child: _Concurrency.Task<Void, Never>, timer: _Concurrency.Task<Void, Never>) {
        lock.lock()
        if settled {
            lock.unlock()
            timer.cancel(); child.cancel()
            continuation.resume(throwing: NSError(domain: "dedupe-timeout", code: 1))
            return
        }
        self.continuation = continuation
        self.child = child
        self.timer = timer
        lock.unlock()
    }

    func finish(with result: Result<T, Error>) {
        lock.lock()
        guard !settled else { lock.unlock(); return }
        settled = true
        let cont = continuation; continuation = nil
        let c = child; child = nil
        let t = timer; timer = nil
        lock.unlock()
        t?.cancel(); c?.cancel()
        cont?.resume(with: result)
    }
}

private func withDedupeTimeout<T: Sendable>(
    seconds: Double = 5,
    _ operation: @escaping @Sendable () async throws -> T
) async throws -> T {
    let box = DedupeTimeoutBox<T>()
    return try await withCheckedThrowingContinuation { (cont: CheckedContinuation<T, Error>) in
        let child = _Concurrency.Task {
            do { box.finish(with: .success(try await operation())) }
            catch { box.finish(with: .failure(error)) }
        }
        let timer = _Concurrency.Task {
            try? await _Concurrency.Task.sleep(for: .milliseconds(Int(seconds * 1000)))
            if !_Concurrency.Task.isCancelled {
                box.finish(with: .failure(NSError(domain: "dedupe-timeout", code: 1, userInfo: [NSLocalizedDescriptionKey: "测试超时"])))
            }
        }
        box.attach(continuation: cont, child: child, timer: timer)
    }
}

@Suite("工具去重刹车", .serialized)
struct LocalChatToolDedupeTests {
    @Test("query 规范化去首尾空白转小写并压缩连续空格")
    func normalizesQuery() {
        #expect(ToolDedupeMiddleware.normalizeQuery("  Swift   并发\n\t编程 ") == "swift 并发 编程")
        #expect(ToolDedupeMiddleware.normalizeQuery("OpenAI   GPT-5") == "openai gpt-5")

        let call = ToolCall(name: "web_search", arguments: ["query": .string("  DeepSeek   官网 ")])
        #expect(ToolDedupeMiddleware.canonicalArguments(for: call) == "deepseek 官网|limit=5")
    }

    @Test("首次执行真实搜索并缓存，第二次相同 query 复用缓存不再打底层并附提醒")
    @ContextTreeActor
    func cacheHitSkipsBackendAndAppendsReminder() async throws {
        let counter = DedupeSearchCounter()
        let registry = ToolRegistry()
        try registry.register(WebSearchTool(sessionID: UUID()) { query, limit, sessionID in
            try counter.search(query: query, limit: limit, sessionID: sessionID)
        })
        let dedupe = ToolDedupeMiddleware(toolNames: ["web_search"])
        dedupe.install(on: registry)

        let first = try await withDedupeTimeout {
            await registry.call(ToolCall(
                name: "web_search",
                arguments: ["query": .string("Feral 框架")]
            ))
        }
        #expect(!first.failed)
        #expect(first.content.contains("https://example.com/hit"))
        #expect(!first.content.contains("相同条件的搜索"))
        #expect(counter.count == 1)

        let second = try await withDedupeTimeout {
            await registry.call(ToolCall(
                name: "web_search",
                arguments: ["query": .string("  feral    框架 ")]
            ))
        }
        #expect(!second.failed)
        #expect(counter.count == 1, "相同规范化 query 第二次不得再打底层搜索闭包，实际 \(counter.count) 次")
        #expect(second.content.contains("https://example.com/hit"))
        #expect(second.content.contains("相同条件的搜索在本次任务中已执行过"))
        #expect(second.content.contains("复用之前的结果"))
    }

    @Test("连续第 2/3 次提醒升级，穿插其它 key 重置连续计数但缓存仍保留")
    @ContextTreeActor
    func streakEscalationAndInterleaveReset() async throws {
        let middleware = ToolDedupeMiddleware()

        // 纯逻辑判定路径
        let d1 = middleware.evaluate(toolName: "web_search", canonicalArgs: "swift 并发")
        guard case .proceed = d1 else {
            Issue.record("首次调用应放行执行，实际 \(d1)")
            return
        }
        middleware.recordResult(
            toolName: "web_search",
            canonicalArgs: "swift 并发",
            result: .success("缓存的搜索结果A")
        )

        let d2 = middleware.evaluate(toolName: "web_search", canonicalArgs: "Swift  并发")
        guard case .reuseCache(let r2) = d2 else {
            Issue.record("第 2 次相同 key 应复用缓存，实际 \(d2)")
            return
        }
        #expect(r2.contains("相同条件的搜索"))
        #expect(r2.contains("<system-reminder>"))
        #expect(r2.contains("新信息"))

        let d3 = middleware.evaluate(toolName: "web_search", canonicalArgs: "swift 并发")
        guard case .reuseCache(let r3) = d3 else {
            Issue.record("第 3 次相同 key 应复用缓存，实际 \(d3)")
            return
        }
        #expect(r3.contains("<system-reminder>"))
        #expect(r3.contains("三选一"))
        #expect(r3.contains("轮次"))
        #expect(r3 != r2, "第 3 次连续重复提醒必须比第 2 次更强收束")

        // 穿插不同 key：连续计数重置，但缓存保留
        let dOther = middleware.evaluate(toolName: "web_search", canonicalArgs: "其它话题")
        guard case .proceed = dOther else {
            Issue.record("新 key 应放行执行，实际 \(dOther)")
            return
        }
        middleware.recordResult(
            toolName: "web_search",
            canonicalArgs: "其它话题",
            result: .success("缓存的搜索结果B")
        )

        let dBack = middleware.evaluate(toolName: "web_search", canonicalArgs: "swift 并发")
        guard case .reuseCache(let rBack) = dBack else {
            Issue.record("缓存应保留，穿插后仍命中缓存，实际 \(dBack)")
            return
        }
        #expect(rBack.contains("相同条件的搜索"))
        #expect(!rBack.contains("<system-reminder>"), "穿插其它 key 后连续计数已重置为 1，不应再带连续重复提醒")

        // 走真实中间件管线验证内容拼接与缓存返回
        let counter = DedupeSearchCounter()
        let registry = ToolRegistry()
        try registry.register(WebSearchTool(sessionID: UUID()) { query, limit, sessionID in
            try counter.search(query: query, limit: limit, sessionID: sessionID)
        })
        let pipelineDedupe = ToolDedupeMiddleware()
        pipelineDedupe.install(on: registry)
        let call = ToolCall(name: "web_search", arguments: ["query": .string("连续刹车")])
        _ = await registry.call(call)
        let secondPipe = await registry.call(call)
        let thirdPipe = await registry.call(call)
        #expect(counter.count == 1)
        #expect(secondPipe.content.contains("<system-reminder>"))
        #expect(thirdPipe.content.contains("三选一"))
    }

    @Test("错误结果不缓存允许重试，成功后后续重复才命中缓存")
    @ContextTreeActor
    func errorResultsNotCached() async throws {
        let counter = DedupeSearchCounter(failuresRemaining: 1)
        let registry = ToolRegistry()
        try registry.register(WebSearchTool(sessionID: UUID()) { query, limit, sessionID in
            try counter.search(query: query, limit: limit, sessionID: sessionID)
        })
        let dedupe = ToolDedupeMiddleware()
        dedupe.install(on: registry)
        let call = ToolCall(name: "web_search", arguments: ["query": .string("重试关键词")])

        let first = await registry.call(call)
        #expect(first.failed || first.content.contains("失败") || first.content.contains("错误") || first.content.contains("Error") || first.content.contains("error"))
        #expect(counter.count == 1)

        let second = await registry.call(call)
        #expect(!second.failed, "首次失败后第二次应真实重试并成功，实际 \(second.content)")
        #expect(counter.count == 2, "错误结果不得进缓存，第二次必须重新调用底层闭包")
        #expect(second.content.contains("结果-重试关键词"))

        let third = await registry.call(call)
        #expect(!third.failed)
        #expect(counter.count == 2, "重试成功后的结果应被缓存，第三次不再调用底层")
        #expect(third.content.contains("相同条件的搜索"))
    }

    @Test("纯逻辑层 ToolResult.failed 结果不写入缓存")
    func nonErrorOnlyRecorded() {
        let middleware = ToolDedupeMiddleware()
        _ = middleware.evaluate(toolName: "web_search", canonicalArgs: "q")
        middleware.recordResult(
            toolName: "web_search",
            canonicalArgs: "q",
            result: .failure("搜索失败")
        )
        let again = middleware.evaluate(toolName: "web_search", canonicalArgs: "q")
        guard case .proceed = again else {
            Issue.record("失败结果不得视为缓存命中，实际 \(again)")
            return
        }
    }

    @Test("限定工具白名单与非搜索工具透传，独立实例状态隔离")
    @ContextTreeActor
    func scopedToolsAndIndependentInstances() async throws {
        let registry = ToolRegistry()
        try registry.register(DummyCountingTool(name: "other_tool"))
        let dedupe = ToolDedupeMiddleware(toolNames: ["web_search"])
        dedupe.install(on: registry)

        let args: [String: JSONValue] = ["query": .string("同一个参数")]
        let r1 = await registry.call(ToolCall(name: "other_tool", arguments: args))
        let r2 = await registry.call(ToolCall(name: "other_tool", arguments: args))
        #expect(r1.content == "dummy-output-1")
        #expect(r2.content == "dummy-output-2", "非目标工具应原样透传，不做去重缓存")

        let m1 = ToolDedupeMiddleware()
        let m2 = ToolDedupeMiddleware()
        _ = m1.evaluate(toolName: "web_search", canonicalArgs: "隔离")
        m1.recordResult(toolName: "web_search", canonicalArgs: "隔离", result: .success("M1缓存"))
        let otherInstance = m2.evaluate(toolName: "web_search", canonicalArgs: "隔离")
        guard case .proceed = otherInstance else {
            Issue.record("不同 ToolDedupeMiddleware 实例之间缓存必须隔离")
            return
        }
    }
}
