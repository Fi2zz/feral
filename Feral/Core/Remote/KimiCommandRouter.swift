import Foundation
import KimiKit

/// Kimi 本地斜杠命令（KAP `/prompts` 不解析斜杠文本，必须由客户端拦截并转成 REST/profile 操作）。
nonisolated enum KimiSlashAction: Equatable, Sendable {
    case newSession
    case togglePlan(Bool?)
    case swarm(Bool?)
    case tower(Bool?)
    case goalControl(String)
    case goalCreate(String)
    case btw(String)
    case compact(instruction: String?)
    case undoLatest
    case fork
    case reload
    case shareMarkdown
    case feedback
    case activateSkill(skill: KimiSkill, args: String)
}

nonisolated struct ParsedSlash: Equatable, Sendable {
    var action: KimiSlashAction
    var command: String
    var args: String
}

nonisolated struct KimiCommandMenuItem: Equatable, Identifiable, Sendable {
    nonisolated enum Category: String, Equatable, Sendable {
        case builtin
        case skill
    }

    var id: String
    var title: String
    var subtitle: String
    var category: Category
    var sourceLabel: String? = nil
    var skill: KimiSkill? = nil
    var action: KimiSlashAction? = nil
    var acceptsInput: Bool = false

    init(
        id: String? = nil,
        title: String,
        subtitle: String,
        category: Category,
        sourceLabel: String? = nil,
        skill: KimiSkill? = nil,
        action: KimiSlashAction? = nil,
        acceptsInput: Bool = false
    ) {
        self.id = id ?? "\(category.rawValue):\(title)"
        self.title = title
        self.subtitle = subtitle
        self.category = category
        self.sourceLabel = sourceLabel
        self.skill = skill
        self.action = action
        self.acceptsInput = acceptsInput
    }
}

nonisolated struct KimiCommandMenuSection: Equatable, Sendable {
    var title: String
    var items: [KimiCommandMenuItem]
}

/// 权限三档官方中文标签与说明（Spec §9.3；直接硬编码，不依赖 i18n）。
nonisolated struct KimiPermissionModeOption: Equatable, Identifiable, Sendable {
    var id: String
    var title: String
    var subtitle: String
    var requiresStrongConfirmation: Bool

    static let autoStrongConfirmationMessage =
        "完全自动模式下 Kimi 不会向你询问工具和敏感操作，也不会向你提问，只有计划审阅仍会等你确认"

    static let all: [KimiPermissionModeOption] = [
        KimiPermissionModeOption(
            id: "manual", title: "始终询问",
            subtitle: "仅自动读取，其余操作逐一向你确认",
            requiresStrongConfirmation: false
        ),
        KimiPermissionModeOption(
            id: "yolo", title: "必要时询问",
            subtitle: "自动完成常规修改和命令；高危操作、提问和计划仍会问你",
            requiresStrongConfirmation: false
        ),
        KimiPermissionModeOption(
            id: "auto", title: "完全自动",
            subtitle: "所有操作和判断自动完成；只有计划模式下的计划仍会等你审阅",
            requiresStrongConfirmation: true
        ),
    ]

    static func option(for mode: String?) -> KimiPermissionModeOption? {
        guard let clean = mode?.trimmingCharacters(in: .whitespacesAndNewlines),
              !clean.isEmpty
        else { return nil }
        return all.first { $0.id == clean.lowercased() }
    }

    static func title(for mode: String?) -> String {
        if let option = option(for: mode) { return option.title }
        let trimmed = mode?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? "始终询问" : trimmed
    }
}

/// skill 激活分支纯决策：无参走 `:activate`；带参数/文字走带 `skills` 的 prompt。
nonisolated enum KimiSkillInvocationPlan: Equatable, Sendable {
    case activate(skill: KimiSkill)
    case prompt(skill: KimiSkill, args: String, text: String)
}

/// Kimi 斜杠命令解析与菜单构建（纯逻辑，可单测）。
nonisolated enum KimiCommandRouter {
    static let cacheInvalidationNotice =
        "切换模型或思考程度会使已有的提示词缓存失效，建议新建会话以避免额外 token 消耗。"
    static let permissionPolicyFallbackNotice = "电脑端策略已限制该模式"
    static let skillHeldNotice = "已暂存，等待工作树就绪后执行"

    // MARK: - Parse

    static func parseSlashInput(_ text: String, skills: [KimiSkill] = []) -> ParsedSlash? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("/") else { return nil }
        let body = trimmed.dropFirst()
        guard !body.isEmpty else { return nil }

        let token: String
        let args: String
        if let split = body.firstIndex(where: { $0.isWhitespace }) {
            token = "/" + String(body[..<split])
            args = String(body[split...]).trimmingCharacters(in: .whitespacesAndNewlines)
        } else {
            token = "/" + String(body)
            args = ""
        }
        guard token.count > 1 else { return nil }
        let lower = token.lowercased()

        // /skill:<name> <args>（不要求 skills 已加载，path 可由后续 bridge 省略）
        if lower.hasPrefix("/skill:") {
            let rawName = String(token.dropFirst("/skill:".count))
            guard !rawName.isEmpty else { return nil }
            let matched = skills.first { $0.name.lowercased() == rawName.lowercased() }
            let skill = matched ?? KimiSkill(name: rawName, path: "")
            return ParsedSlash(
                action: .activateSkill(skill: skill, args: args), command: token, args: args
            )
        }

        switch lower {
        case "/compact":
            return ParsedSlash(
                action: .compact(instruction: args.isEmpty ? nil : args),
                command: token, args: args
            )
        case "/plan":
            let mode = args.lowercased()
            let value: Bool? = mode == "on" ? true : (mode == "off" ? false : nil)
            return ParsedSlash(action: .togglePlan(value), command: token, args: args)
        case "/undo":
            return ParsedSlash(action: .undoLatest, command: token, args: args)
        case "/fork":
            return ParsedSlash(action: .fork, command: token, args: args)
        case "/reload":
            return ParsedSlash(action: .reload, command: token, args: args)
        case "/new":
            return ParsedSlash(action: .newSession, command: token, args: args)
        case "/export":
            return ParsedSlash(action: .shareMarkdown, command: token, args: args)
        case "/feedback":
            return ParsedSlash(action: .feedback, command: token, args: args)
        case "/btw":
            return ParsedSlash(action: .btw(args), command: token, args: args)
        case "/swarm":
            let mode = args.lowercased()
            if mode.isEmpty {
                return ParsedSlash(action: .swarm(nil), command: token, args: args)
            }
            if mode == "on" {
                return ParsedSlash(action: .swarm(true), command: token, args: args)
            }
            if mode == "off" {
                return ParsedSlash(action: .swarm(false), command: token, args: args)
            }
            return nil
        case "/tower":
            let mode = args.lowercased()
            if mode.isEmpty {
                return ParsedSlash(action: .tower(nil), command: token, args: args)
            }
            if mode == "on" {
                return ParsedSlash(action: .tower(true), command: token, args: args)
            }
            if mode == "off" {
                return ParsedSlash(action: .tower(false), command: token, args: args)
            }
            return nil
        case "/goal":
            let lowerArgs = args.lowercased()
            if ["pause", "resume", "cancel"].contains(lowerArgs) {
                return ParsedSlash(action: .goalControl(lowerArgs), command: token, args: args)
            }
            return ParsedSlash(action: .goalCreate(args), command: token, args: args)
        default:
            break
        }

        // 裸 /<name> 匹配 skill（大小写不敏感；builtin 来源显示 /name，其它也兼容 /name）
        let bareName = String(token.dropFirst())
        if let skill = skills.first(where: { $0.name.lowercased() == bareName.lowercased() }) {
            return ParsedSlash(
                action: .activateSkill(skill: skill, args: args), command: token, args: args
            )
        }
        return nil
    }

    // MARK: - Menu

    static func commandTitle(for skill: KimiSkill) -> String {
        skill.source == "builtin" ? "/\(skill.name)" : "/skill:\(skill.name)"
    }

    static func sourceLabel(_ source: String) -> String {
        let trimmed = source.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "custom" : trimmed
    }

    static func menuSections(
        skills: [KimiSkill], experimentalTower: Bool
    ) -> [KimiCommandMenuSection] {
        var builtin: [KimiCommandMenuItem] = [
            KimiCommandMenuItem(
                title: "/compact", subtitle: "压缩上下文（可带保留重点说明）",
                category: .builtin, action: .compact(instruction: nil), acceptsInput: true
            ),
            KimiCommandMenuItem(
                title: "/plan", subtitle: "开关计划模式（/plan on|off）",
                category: .builtin, action: .togglePlan(nil)
            ),
            KimiCommandMenuItem(
                title: "/undo", subtitle: "撤销上一轮对话（不回滚代码改动）",
                category: .builtin, action: .undoLatest
            ),
            KimiCommandMenuItem(
                title: "/fork", subtitle: "从当前会话分叉出新会话",
                category: .builtin, action: .fork
            ),
            KimiCommandMenuItem(
                title: "/reload", subtitle: "重新加载会话与配置",
                category: .builtin, action: .reload
            ),
            KimiCommandMenuItem(
                title: "/new", subtitle: "新建会话",
                category: .builtin, action: .newSession
            ),
            KimiCommandMenuItem(
                title: "/swarm", subtitle: "开关 Swarm 多代理模式",
                category: .builtin, action: .swarm(nil)
            ),
            KimiCommandMenuItem(
                title: "/goal", subtitle: "设置目标，或暂停/恢复/取消目标",
                category: .builtin, action: .goalCreate(""), acceptsInput: true
            ),
            KimiCommandMenuItem(
                title: "/btw", subtitle: "旁路速问（不影响主会话上下文）",
                category: .builtin, action: .btw(""), acceptsInput: true
            ),
            KimiCommandMenuItem(
                title: "/export", subtitle: "分享会话 Markdown",
                category: .builtin, action: .shareMarkdown
            ),
            KimiCommandMenuItem(
                title: "/feedback", subtitle: "提交使用反馈",
                category: .builtin, action: .feedback
            ),
        ]
        if experimentalTower {
            builtin.insert(
                KimiCommandMenuItem(
                    title: "/tower", subtitle: "开关 Tower 实验模式（重启后生效）",
                    category: .builtin, action: .tower(nil)
                ),
                at: 3
            )
        }
        let skillItems: [KimiCommandMenuItem] = skills
            .filter { $0.isUserActivatableForWeb && !$0.name.trimmingCharacters(in: .whitespaces).isEmpty }
            .map { skill in
                KimiCommandMenuItem(
                    title: commandTitle(for: skill),
                    subtitle: skill.description.isEmpty ? "技能 · \(skill.name)" : skill.description,
                    category: .skill,
                    sourceLabel: sourceLabel(skill.source),
                    skill: skill
                )
            }
        return [
            KimiCommandMenuSection(title: "内置命令", items: builtin),
            KimiCommandMenuSection(title: "技能", items: skillItems),
        ]
    }

    // MARK: - Helpers

    static func skillInvocationPlan(skill: KimiSkill, args: String) -> KimiSkillInvocationPlan {
        let trimmed = args.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return .activate(skill: skill) }
        return .prompt(skill: skill, args: trimmed, text: trimmed)
    }

    static func thinkingTitle(_ raw: String?) -> String {
        guard let clean = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !clean.isEmpty else {
            return "默认"
        }
        if clean.lowercased() == "off" { return "关" }
        return clean.prefix(1).uppercased() + clean.dropFirst()
    }

    static func compactionNotice(acceptedAs: String?) -> String {
        acceptedAs == "queue" ? "已预约本轮结束后压缩" : "已提交压缩"
    }

    static func continueErrorNotice(forCode code: Int?) -> String? {
        switch code {
        case 40901: return "会话正忙"
        case 40940: return "当前轮次不支持继续，请直接发消息指示"
        case 40113: return "模型未配置或不可用，请先切换模型"
        default: return nil
        }
    }

    static func continueHint(for outcome: KimiTurnOutcomeState?) -> String {
        guard let outcome else { return "本轮对话已中断" }
        let reason = outcome.endReason?.lowercased()
        if reason == "user_cancelled" || reason == "user" || reason == "cancelled" {
            return "已手动终止"
        }
        if reason == "max_steps" { return "达到本轮步数上限" }
        if let error = outcome.errorMessage?.trimmingCharacters(in: .whitespacesAndNewlines),
           !error.isEmpty {
            return error
        }
        if outcome.outcome == "failed" { return "模型请求失败，本轮对话已中断" }
        return "本轮对话已中断"
    }

    static func goalErrorMessage(forCode code: Int?) -> String? {
        switch code {
        case 40913: return "当前会话已有一个进行中的目标，请先取消它再创建新目标。"
        case 40914: return "没有找到可操作的目标，可能它已经结束或被取消。"
        case 40915: return "当前目标状态不支持这个操作。"
        case 40916: return "这个目标无法恢复（可能已取消或已完成）。"
        case 40917: return "目标描述不能为空。"
        case 40918: return "目标描述太长了，请精简后重试。"
        default: return nil
        }
    }

    static func undoErrorMessage(for error: any Error) -> String {
        let code = errorCode(error)
        if code == 40911 {
            let reason = undoReason(from: error)
            switch reason {
            case "compaction_boundary":
                return "不能撤销上下文压缩点之前的消息"
            case "empty", "insufficient":
                return "这条消息没有可撤销的用户输入"
            default:
                return "当前无法撤销该轮次"
            }
        }
        if code == 40932 { return "会话已被其它进程更新，请刷新后重试" }
        if code == 40901 { return "会话正忙，请稍后重试" }
        return errorMessage(error)
    }

    /// 40911 的 `reason` 优先读错误信封 `data`（`errorDataJSON`/`dataJSON`），其次 `detailsJSON`。
    static func undoReason(from error: any Error) -> String? {
        if let kimi = error as? KimiError {
            if let reason = kimi.undoUnavailableReason { return reason }
            return reasonFromJSON(kimi.dataJSON) ?? reasonFromJSON(kimi.detailsJSON)
        }
        if let remote = error as? RemoteError {
            return reasonFromJSON(remote.errorDataJSON) ?? reasonFromJSON(remote.detailsJSON)
        }
        return nil
    }

    private static func reasonFromJSON(_ raw: String?) -> String? {
        guard let raw, let data = raw.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let reason = json["reason"] as? String,
              !reason.isEmpty
        else { return nil }
        return reason
    }

    static func forkErrorMessage(forCode code: Int?) -> String? {
        switch code {
        case 40943: return "工作树尚未就绪，暂时无法分叉，请稍后重试。"
        case 40901: return "会话正忙，请稍后重试。"
        default: return nil
        }
    }

    static func errorCode(_ error: any Error) -> Int? {
        if let remote = error as? RemoteError { return remote.code }
        if let kimi = error as? KimiError { return kimi.code }
        return nil
    }

    static func errorMessage(_ error: any Error) -> String {
        if let remote = error as? RemoteError { return remote.message }
        if let kimi = error as? KimiError { return kimi.message }
        return error.localizedDescription
    }
}

/// `@`/`＠` 提及查询提取（Spec §9.2 触发规则）。
nonisolated enum KimiMentionQuery {
    static func activeQuery(in text: String) -> String? {
        let characters = Array(text)
        guard let markerIndex = characters.lastIndex(where: { $0 == "@" || $0 == "＠" }) else {
            return nil
        }
        if markerIndex > 0 {
            let previous = characters[markerIndex - 1]
            if previous.isASCII && (previous.isLetter || previous.isNumber || previous == "_") {
                return nil
            }
        }
        let suffix = String(characters[(markerIndex + 1)...])
        if suffix.contains(where: { $0.isWhitespace || $0.isNewline }) { return nil }
        return suffix
    }
}
