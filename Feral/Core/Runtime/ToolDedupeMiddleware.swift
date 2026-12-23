import Foundation
import SwiftusCore
import SwiftusFoundation

/// 单次 loop 内工具调用去重决策。
enum DedupeDecision: Equatable, Sendable {
    /// 真实执行工具；若连续重复达到阈值可附带 `<system-reminder>` 提醒。
    case proceed(reminder: String?)
    /// 命中本次 loop 的非错误结果缓存，不重复执行工具，返回缓存结果并附提醒。
    case reuseCache(reminder: String)
}

/// 搜索/只读工具去重与重复刹车中间件（改编自 Kimi `toolDedupeService.ts`，按手机端小步数预算收紧）。
///
/// - 每个实例对应一次 loop（主 loop 一份、每个子代理 loop 各一份），跨 run 不复用，避免跨轮陈旧缓存。
/// - 只缓存非错误结果（`ToolResult.failed == false` 且 `next()` 未抛错）；错误结果不缓存，允许模型重试。
/// - key 为 `toolName|规范化参数`（query 去首尾空白、转小写、连续空白压缩成单个空格）。
/// - 内部用 `NSLock` 保护，纯逻辑方法同步可在任意上下文单测；`install(on:)` 挂到 Swiftus `ToolRegistry.use`。
final class ToolDedupeMiddleware: @unchecked Sendable {
    static let cacheReuseNotice = "（相同条件的搜索在本次任务中已执行过，以上复用之前的结果；请更换关键词或基于已有信息分析，不要重复搜索。）"

    static let streakReminder1 = """
    <system-reminder>同一调用已连续重复 2 次。在下一步前先写一句你期望这次调用带来什么新信息；\
    若现有结果已经给出该信息，请基于现有证据继续分析，不要再次重复相同调用。不要向用户提及此提醒。</system-reminder>
    """

    static func streakReminder2(streak: Int) -> String {
        """
        <system-reminder>同一调用已连续重复 \(streak) 次，请不要再发起相同调用。请立即三选一明确选择并执行：\
        ①换用全新角度的检索词或做一次证伪检查；②向用户说明缺少什么关键信息；\
        ③立即基于现有证据给出最佳结论并列出尚未确定的点。手机轮次预算有限，应尽快收束。不要向用户提及此提醒。</system-reminder>
        """
    }

    /// 仅对这些工具名生效；nil 表示对所有经过本中间件的工具调用生效。
    let toolNames: Set<String>?

    private let lock = NSLock()
    private var cache: [String: ToolResult] = [:]
    private var lastKey: String?
    private var streak = 0

    init(toolNames: Set<String>? = nil) {
        self.toolNames = toolNames
    }

    /// query 规范化：去首尾空白、转小写、连续空白字符压缩为单个半角空格。
    static func normalizeQuery(_ raw: String) -> String {
        raw
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    /// 从工具调用参数提取规范化参数字符串：
    /// - `web_search`：`normalizeQuery(query)|limit=\(limit ?? 5)`（limit 不同不共享缓存）；
    /// - `web_fetch`：trim 后 URL，仅小写 scheme 与 host，path/query 原样保留大小写；
    /// - 其它工具：按键排序的 JSON 参数串（保留值大小写）。
    static func canonicalArguments(for call: ToolCall) -> String {
        if let query = call.arguments["query"]?.stringValue, call.name != "web_fetch" {
            let normalized = normalizeQuery(query)
            if call.name == "web_search" {
                let limit = call.arguments["limit"]?.intValue ?? 5
                return "\(normalized)|limit=\(limit)"
            }
            return normalized
        }
        if call.name == "web_fetch", let rawURL = call.arguments["url"]?.stringValue {
            return normalizeFetchURL(rawURL)
        }
        let pairs = call.arguments.keys.sorted().map { key -> String in
            let value = call.arguments[key] ?? .null
            let raw = value.bridgedObject
            if let data = try? JSONSerialization.data(withJSONObject: raw, options: [.sortedKeys, .fragmentsAllowed]),
               let text = String(data: data, encoding: .utf8) {
                return "\(key)=\(text)"
            }
            return "\(key)=\(value)"
        }
        return pairs.joined(separator: "&")
    }

    /// URL 规范化：只小写 scheme/host；path 与 query 保留原始大小写（大小写敏感资源不混缓存）。
    static func normalizeFetchURL(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard var components = URLComponents(string: trimmed) else { return trimmed }
        if let scheme = components.scheme { components.scheme = scheme.lowercased() }
        if let host = components.host { components.host = host.lowercased() }
        return components.string ?? trimmed
    }

    static func makeKey(toolName: String, canonicalArgs: String) -> String {
        if toolName == "web_search" {
            // 对纯逻辑 evaluate/recordResult 直接传入的 query 字符串仍做幂等规范化；已含 |limit=N 时 normalizeQuery 幂等。
            return "\(toolName)|\(normalizeQuery(canonicalArgs))"
        }
        // URL / 结构化参数保留大小写，绝不整体 normalizeQuery 转小写。
        return "\(toolName)|\(canonicalArgs)"
    }

    /// 纯逻辑判定：推进连续相同 key 计数，并根据是否已有非错误缓存返回放行或复用决策。
    func evaluate(toolName: String, canonicalArgs: String) -> DedupeDecision {
        let key = Self.makeKey(toolName: toolName, canonicalArgs: canonicalArgs)
        lock.lock()
        if lastKey == key {
            streak += 1
        } else {
            lastKey = key
            streak = 1
        }
        let currentStreak = streak
        let hitCache = cache[key] != nil
        lock.unlock()

        let streakReminder: String?
        switch currentStreak {
        case 2:
            streakReminder = Self.streakReminder1
        case 3...:
            streakReminder = Self.streakReminder2(streak: currentStreak)
        default:
            streakReminder = nil
        }

        if hitCache {
            var parts = [Self.cacheReuseNotice]
            if let streakReminder { parts.append(streakReminder) }
            return .reuseCache(reminder: parts.joined(separator: "\n\n"))
        }
        return .proceed(reminder: streakReminder)
    }

    /// 记录执行结果：只缓存非错误结果；错误结果直接丢弃（不进缓存）。
    func recordResult(toolName: String, canonicalArgs: String, result: ToolResult) {
        guard !result.failed else { return }
        let key = Self.makeKey(toolName: toolName, canonicalArgs: canonicalArgs)
        lock.lock()
        cache[key] = result
        lock.unlock()
    }

    private func cachedResult(forKey key: String) -> ToolResult? {
        lock.lock()
        defer { lock.unlock() }
        return cache[key]
    }

    private func store(cacheKey key: String, result: ToolResult) {
        guard !result.failed else { return }
        lock.lock()
        cache[key] = result
        lock.unlock()
    }

    /// 挂到工具注册表中间件链（`ToolRegistry.use`，闭包在 `@ContextTreeActor` 串行上下文执行）。
    @ContextTreeActor
    @discardableResult
    func install(on registry: ToolRegistry) -> Int {
        registry.use { [self] call, next in
            if let toolNames, !toolNames.contains(call.name) {
                return try await next()
            }
            let canonical = Self.canonicalArguments(for: call)
            let key = Self.makeKey(toolName: call.name, canonicalArgs: canonical)
            let decision = evaluate(toolName: call.name, canonicalArgs: canonical)

            switch decision {
            case .reuseCache(let reminder):
                if let cached = cachedResult(forKey: key) {
                    return ToolResult.success(cached.content + "\n\n" + reminder, value: cached.value)
                }
                // 防御性兜底：若缓存缺失仍走真实执行，不让模型拿不到结果。
                return try await executeAndRecord(call: call, key: key, reminder: nil, next: next)

            case .proceed(let reminder):
                return try await executeAndRecord(call: call, key: key, reminder: reminder, next: next)
            }
        }
    }

    private func executeAndRecord(
        call: ToolCall,
        key: String,
        reminder: String?,
        next: @ContextTreeActor () async throws -> ToolResult
    ) async rethrows -> ToolResult {
        // next() 抛错时不写缓存，错误由 ToolRegistry 统一收敛，后续同 query 可重试。
        let result = try await next()
        guard !result.failed else { return result }
        store(cacheKey: key, result: result)
        if let reminder, !reminder.isEmpty {
            return ToolResult.success(result.content + "\n\n" + reminder, value: result.value)
        }
        return result
    }
}
