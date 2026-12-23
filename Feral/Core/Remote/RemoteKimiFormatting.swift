import Foundation
import KimiKit

/// 一轮 token 用量的紧凑展示文案（纯函数，K12 轮次底部小字与未来详情共用）。
nonisolated enum RemoteTokenUsageFormatter {
    static func compact(_ value: Double) -> String {
        let v = max(0, value)
        if v >= 1_000_000 {
            return String(
                format: "%.1fM", locale: Locale(identifier: "en_US_POSIX"), v / 1_000_000
            )
        }
        if v >= 1_000 {
            return String(
                format: "%.1fk", locale: Locale(identifier: "en_US_POSIX"), v / 1_000
            )
        }
        return String(Int(v.rounded()))
    }

    static func text(for usage: KimiTokenUsage?) -> String? {
        guard let usage else { return nil }
        return text(
            inputOther: usage.inputOther,
            output: usage.output,
            inputCacheRead: usage.inputCacheRead,
            inputCacheCreation: usage.inputCacheCreation
        )
    }

    static func text(
        inputOther: Double,
        output: Double,
        inputCacheRead: Double,
        inputCacheCreation: Double
    ) -> String? {
        let other = max(0, inputOther)
        let out = max(0, output)
        let cacheRead = max(0, inputCacheRead)
        let cacheCreation = max(0, inputCacheCreation)
        let totalInput = other + cacheRead + cacheCreation
        guard totalInput + out > 0 else { return nil }
        var inputPart = "↑ 入 \(compact(totalInput))"
        if totalInput > 0 {
            let percent = Int((cacheRead / totalInput * 100).rounded())
            inputPart += "（缓存 \(percent)%）"
        }
        return "\(inputPart) · ↓ 出 \(compact(out))"
    }
}

/// Goal 展示文案：中文状态、时长与 token 缩写（纯函数）。
nonisolated enum RemoteGoalFormatting {
    static func statusLabel(_ status: String) -> String {
        switch status.lowercased() {
        case "active": return "进行中"
        case "paused": return "已暂停"
        case "blocked": return "已阻塞"
        case "complete": return "已完成"
        default:
            let trimmed = status.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? "未知" : trimmed
        }
    }

    static func duration(_ milliseconds: Int) -> String {
        let seconds = max(0, milliseconds / 1_000)
        if seconds < 60 { return "\(seconds)s" }
        let minutes = seconds / 60
        if minutes < 60 {
            let rest = seconds % 60
            return rest == 0 ? "\(minutes)分" : "\(minutes)分 \(rest)秒"
        }
        let hours = minutes / 60
        let restMinutes = minutes % 60
        return restMinutes == 0 ? "\(hours)小时" : "\(hours)小时 \(restMinutes)分"
    }

    static func tokens(_ value: Int) -> String {
        RemoteTokenUsageFormatter.compact(Double(max(0, value)))
    }
}

/// Todo 进度胶囊与清单标题文案（纯函数）。
nonisolated enum RemoteTodoFormatting {
    static func isDone(_ item: KimiTodoItem) -> Bool {
        let status = item.status.lowercased()
        return status == "done" || status == "completed"
    }

    static func isInProgress(_ item: KimiTodoItem) -> Bool {
        switch item.status.lowercased() {
        case "in_progress", "in-progress", "inprogress", "running":
            return true
        default:
            return false
        }
    }

    static func doneCount(_ items: [KimiTodoItem]) -> Int {
        items.filter(isDone).count
    }

    static func progressText(_ items: [KimiTodoItem]) -> String? {
        guard !items.isEmpty else { return nil }
        let base = "\(doneCount(items))/\(items.count) 已完成"
        if let current = items.first(where: isInProgress) {
            let title = current.title.trimmingCharacters(in: .whitespacesAndNewlines)
            if !title.isEmpty { return "\(base) · \(title)" }
        }
        return base
    }

    static func listTitle(_ items: [KimiTodoItem]) -> String {
        "任务清单（\(doneCount(items))/\(items.count)）"
    }
}

/// Spec §9.9 上下文构成的角色中文映射、百分比与去重纯逻辑。
nonisolated enum RemoteContextFormatting {
    static func roleLabel(_ role: String) -> String {
        switch role.lowercased() {
        case "system": return "系统提示"
        case "definition": return "工具定义"
        case "user": return "用户消息"
        case "skill": return "技能指令"
        case "reminder": return "系统提醒"
        case "compaction": return "压缩摘要"
        case "tool": return "工具输出"
        case "assistant": return "助手回复"
        default:
            let trimmed = role.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? "其他" : trimmed
        }
    }

    static func percent(used: Int, limit: Int?) -> Int? {
        guard let limit, limit > 0 else { return nil }
        return Int((Double(max(0, used)) / Double(limit) * 100).rounded())
    }

    static func compactTokens(_ value: Int) -> String {
        RemoteTokenUsageFormatter.compact(Double(max(0, value)))
    }

    static func chipTitle(used: Int, limit: Int?) -> String {
        if let percent = percent(used: used, limit: limit) {
            return "上下文 \(percent)%"
        }
        return "上下文 \(compactTokens(used))"
    }

    /// 按 id 去重并保留首次出现顺序（`items` 优先，防 items/tools 重叠重复展示）。
    static func dedupeItems(_ items: [KimiContextItemSummary]) -> [KimiContextItemSummary] {
        var seen: Set<String> = []
        var result: [KimiContextItemSummary] = []
        result.reserveCapacity(items.count)
        for item in items where seen.insert(item.id).inserted {
            result.append(item)
        }
        return result
    }
}

/// 工具详情文本截断结果 + 提示文案（>64,000 字符保护，避免 SwiftUI Text 渲染卡死）。
nonisolated struct RemoteTextPreview: Equatable, Sendable {
    var text: String
    var isTruncated: Bool
    var totalCount: Int
    var limit: Int

    var notice: String? {
        guard isTruncated else { return nil }
        return "内容过长，仅显示前 \(Self.grouped(limit)) 字符（共 \(totalCount) 字符）"
    }

    static func grouped(_ value: Int) -> String {
        let digits = String(max(0, value))
        var out = ""
        for (index, character) in digits.reversed().enumerated() {
            if index > 0 && index % 3 == 0 { out.append(",") }
            out.append(character)
        }
        return String(out.reversed())
    }
}

/// 工具展示纯逻辑：状态标签、64k 截断、reasoning 标题、diff/链接判定、media 映射。
nonisolated enum RemoteToolPresentation {
    static let maxDisplayCharacters = 64_000
    static let longUserTextThreshold = 500
    static let longUserTextLineThreshold = 10

    static func truncate(
        _ text: String,
        limit: Int = maxDisplayCharacters
    ) -> RemoteTextPreview {
        let safeLimit = max(0, limit)
        let total = text.count
        guard total > safeLimit else {
            return RemoteTextPreview(
                text: text, isTruncated: false, totalCount: total, limit: safeLimit
            )
        }
        return RemoteTextPreview(
            text: String(text.prefix(safeLimit)),
            isTruncated: true,
            totalCount: total,
            limit: safeLimit
        )
    }

    static func isInterrupted(_ tool: RemoteTool) -> Bool {
        tool.isInterrupted || (tool.status == .failed && tool.note == "已中断")
    }

    static func isAwaitingApproval(_ tool: RemoteTool) -> Bool {
        tool.stage?.lowercased() == "awaiting_approval"
    }

    static func statusLabel(_ tool: RemoteTool) -> String {
        if isInterrupted(tool) { return "已中断" }
        if isAwaitingApproval(tool) { return "等待审批" }
        switch tool.status {
        case .running: return "运行中"
        case .succeeded: return "完成"
        case .failed: return "失败"
        }
    }

    static func reasoningTitle(durationMilliseconds: Int64?) -> String {
        guard let ms = durationMilliseconds, ms > 0 else { return "思考过程" }
        let seconds = max(1, Int((Double(ms) / 1_000).rounded()))
        return "思考过程（思考了 \(seconds) 秒）"
    }

    static func isLongUserText(
        _ text: String,
        characterThreshold: Int = longUserTextThreshold,
        lineThreshold: Int = longUserTextLineThreshold
    ) -> Bool {
        text.count > characterThreshold || text.components(separatedBy: "\n").count > lineThreshold
    }

    static func isDiffLike(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        if trimmed.contains("@@") { return true }
        guard trimmed.contains("\n") else { return false }
        return trimmed.components(separatedBy: "\n").contains { line in
            line.hasPrefix("+") || line.hasPrefix("-") || line.hasPrefix(" ")
        }
    }

    static func isPublicHTTPSURL(_ raw: String) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let components = URLComponents(string: trimmed),
              components.scheme?.lowercased() == "https",
              let host = components.host?.lowercased(), !host.isEmpty
        else { return false }
        if host == "localhost" || host == "127.0.0.1" || host == "::1" || host == "0.0.0.0" {
            return false
        }
        if host.hasSuffix(".localhost") { return false }
        return true
    }

    static func isImageMedia(_ item: KimiToolMediaItem) -> Bool {
        if item.kind.lowercased() == "image" { return true }
        if let type = item.mediaType?.lowercased(), type.hasPrefix("image/") { return true }
        if let url = item.url?.lowercased(), url.hasPrefix("data:image/") { return true }
        return item.decodedBase64Data != nil
    }

    static func isVideoMedia(_ item: KimiToolMediaItem) -> Bool {
        if item.kind.lowercased() == "video" { return true }
        return item.mediaType?.lowercased().hasPrefix("video/") == true
    }

    /// 工具 media → 可展示 RemoteImage 列表：内联 base64 直接带 data；fileID 走带鉴权 RemoteImageRef 懒加载。
    static func mediaImages(
        _ media: [KimiToolMediaItem],
        toolID: String,
        rootSessionID: String?
    ) -> [RemoteImage] {
        var images: [RemoteImage] = []
        for (index, item) in media.enumerated() where isImageMedia(item) {
            let id = "\(toolID):media:\(index)"
            let mime = item.mediaType
                ?? KimiAttachmentMIME.infer(kind: "image", url: item.url)
            if let data = item.decodedBase64Data, !data.isEmpty {
                images.append(RemoteImage(id: id, data: data, mime: mime, name: nil))
            } else if let fileID = item.fileID?.trimmingCharacters(in: .whitespacesAndNewlines),
                      !fileID.isEmpty,
                      let rootSessionID = rootSessionID?.trimmingCharacters(in: .whitespacesAndNewlines),
                      !rootSessionID.isEmpty {
                images.append(RemoteImage(
                    id: id,
                    remote: RemoteImageRef(
                        sessionID: rootSessionID, fileID: fileID, mime: mime, name: nil
                    )
                ))
            }
        }
        return images
    }
}

/// Goal 操作（创建/暂停/恢复/编辑/取消）统一结果，UI 可按 code 精确展示官方文案。
nonisolated enum KimiGoalActionResult: Equatable, Sendable {
    case success
    case failure(message: String, code: Int?)

    var isSuccess: Bool {
        if case .success = self { return true }
        return false
    }

    var message: String? {
        if case let .failure(message, _) = self { return message }
        return nil
    }

    var code: Int? {
        if case let .failure(_, code) = self { return code }
        return nil
    }
}
