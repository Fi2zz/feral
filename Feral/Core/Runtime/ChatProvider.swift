import Foundation
import SwiftusLLM

/// 对话可用的 LLM 提供商。OpenCode Go 是 OpenAI 兼容协议，运行时统一走
/// `OpenAiCompatibleProvider`，差异全部收敛在 `profile` 这张表里。
enum ChatProvider: String, CaseIterable, Identifiable, Sendable {
    case openCodeGo = "opencode-go"

    var id: String { rawValue }

    static let defaultModelID = "deepseek-v4.1-flash"

    // REASON: 静态映射表 —— 提供商元数据天然是一张表，一处说清差异，比散开的 switch 易读。
    var profile: ChatProviderProfile {
        switch self {
        case .openCodeGo: .openCodeGo
        }
    }

    var title: String { profile.title }
    var defaultBaseUrl: String { profile.defaultBaseUrl }
    var credentialKey: String { profile.credentialKey }
    var keychainService: String { profile.keychainService }
    var modelDefaultsKey: String { profile.modelDefaultsKey }
    var models: [ChatModel] { ChatModelSnapshot.shared.models }
    var fallbackModels: [ChatModel] { profile.models }
    var fallbackModel: ChatModel { resolvedModel(id: nil, in: models) }

    /// 按 id 从当前目录取模型；找不到时退回默认模型。
    func resolvedModel(id: String?, in models: [ChatModel]) -> ChatModel {
        if let id, let match = models.first(where: { $0.id == id }) {
            return match
        }
        if let fallback = models.first(where: { $0.id == Self.defaultModelID }) {
            return fallback
        }
        return models.first ?? profile.models[0]
    }

    /// 每次请求要带的自定义头。OpenCode Go 要求每个会话一个稳定的会话标识。
    func sessionHeaders(sessionID: UUID) -> [String: String] {
        guard self == .openCodeGo else { return [:] }
        return ["x-opencode-session": sessionID.uuidString]
    }

    /// 联调环境变量前缀：`OPENCODE_GO_*`。
    var environmentPrefix: String? {
        switch self {
        case .openCodeGo: "OPENCODE_GO"
        }
    }

    /// 环境变量覆盖（联调 mock）只对配了前缀的提供商开放。
    var honorsEnvironmentOverride: Bool { environmentPrefix != nil }
}

/// 一家提供商的全部差异：界面标题、端点、凭据键名、钥匙串 service、模型清单。
struct ChatProviderProfile: Sendable {
    let title: String
    /// 设置页 Key 区的 footer：去哪个控制台拿 Key。
    let keyConsoleHint: String
    let defaultBaseUrl: String
    /// 凭据源（钥匙串快照）里的键名。
    let credentialKey: String
    /// 钥匙串 service。
    let keychainService: String
    /// 各自记住各自选过的模型。
    let modelDefaultsKey: String
    let models: [ChatModel]
}

extension ChatProviderProfile {
    static let openCodeGo = ChatProviderProfile(
        title: "OpenCode Go",
        keyConsoleHint: "也可以切到「账号登录」用 OpenCode 登录；或去 opencode.ai/console 订阅 Go 后复制 API Key。",
        defaultBaseUrl: "https://opencode.ai/zen/go/v1",
        credentialKey: "OPENCODE_API_KEY",
        keychainService: "com.fi2zz.feral.opencode-go",
        modelDefaultsKey: "feral.opencode-go.model",
        // contextLimit 取自 models.dev `opencode-go` 各模型 `limit.context` 实测值，作为静态表兜底，
        // 避免老缓存缺字段或 304 未更新时把长窗口模型误当 48k。
        models: [
            // 只列 Go 上走 Chat Completions 或 Responses 的模型；Messages / Interactions
            // / SystemOne 协议当前不接，Claude、Qwen、Gemini 暂时不出现。
            ChatModel(
                id: "deepseek-v4.1-flash",
                title: "DeepSeek V4.1 Flash",
                note: "默认，快且省，支持图片",
                reasoningEfforts: [.low, .high, .max],
                acceptsImages: true,
                contextLimit: 1_000_000
            ),
            ChatModel(
                id: "deepseek-v4-pro",
                title: "DeepSeek V4 Pro",
                note: "旗舰推理，纯文本",
                reasoningEfforts: [.high, .max],
                contextLimit: 1_000_000
            ),
            ChatModel(
                id: "glm-5.3",
                title: "GLM-5.3",
                note: "通用，纯文本",
                reasoningEfforts: [.low, .high, .max],
                contextLimit: 1_000_000
            ),
            ChatModel(
                id: "glm-5.3-flash",
                title: "GLM-5.3 Flash",
                note: "轻量，支持图片",
                reasoningEfforts: [.low, .high, .max],
                acceptsImages: true,
                contextLimit: 1_000_000
            ),
            ChatModel(
                id: "glm-5.4",
                title: "GLM-5.4",
                note: "GLM 新旗舰，支持图片",
                reasoningEfforts: [.low, .high, .max],
                acceptsImages: true,
                contextLimit: 1_000_000
            ),
            ChatModel(
                id: "grok-4.7",
                title: "Grok 4.7",
                note: "xAI 前沿，Responses",
                apiStyle: .responses,
                reasoningEfforts: [.low, .high],
                acceptsImages: true,
                contextLimit: 500_000
            ),
            ChatModel(
                id: "gpt-5.6-luna",
                title: "GPT-5.6 Luna",
                note: "OpenAI 低成本，Responses",
                apiStyle: .responses,
                reasoningEfforts: [.low, .high, .max],
                acceptsImages: true,
                contextLimit: 1_050_000
            ),
            ChatModel(
                id: "gpt-6-luna",
                title: "GPT-6 Luna",
                note: "OpenAI 新一代轻量，Responses",
                apiStyle: .responses,
                reasoningEfforts: [.low, .high, .max],
                acceptsImages: true,
                contextLimit: 1_050_000
            ),
            ChatModel(
                id: "hy4",
                title: "Hy4",
                note: "Hy4 多模态",
                reasoningEfforts: [.high],
                acceptsImages: true,
                contextLimit: 1_048_576
            ),
            ChatModel(
                id: "hy4-flash",
                title: "Hy4 Flash",
                note: "Hy4 轻量，多模态",
                reasoningEfforts: [.high],
                acceptsImages: true,
                contextLimit: 1_048_576
            ),
            ChatModel(
                id: "kimi-k3",
                title: "Kimi K3",
                note: "Kimi 旗舰，1M 上下文，仅 max 推理",
                reasoningEfforts: [.max],
                acceptsImages: true,
                contextLimit: 1_048_576
            ),
            ChatModel(
                id: "kimi-k3.1-pro",
                title: "Kimi K3.1 Pro",
                note: "Kimi 新旗舰，支持图片",
                reasoningEfforts: [.low, .high, .max],
                acceptsImages: true,
                contextLimit: 1_048_576
            ),
            ChatModel(
                id: "longcat-2.5",
                title: "LongCat-2.5",
                note: "美团多模态，长上下文",
                acceptsImages: true,
                contextLimit: 1_000_000
            ),
            ChatModel(
                id: "mimo-v2.6-flash",
                title: "MiMo-V2.6-Flash",
                note: "极低成本，多模态",
                acceptsImages: true,
                contextLimit: 1_048_576
            ),
            ChatModel(
                id: "mimo-v2.6-pro",
                title: "MiMo-V2.6-Pro",
                note: "MiMo 增强版，多模态",
                acceptsImages: true,
                contextLimit: 1_048_576
            ),
            ChatModel(
                id: "minimax-m3.1-flash",
                title: "MiniMax M3.1 Flash",
                note: "性价比，多模态",
                reasoningEfforts: [.low, .high, .max],
                acceptsImages: true,
                contextLimit: 1_000_000
            ),
            ChatModel(
                id: "minimax-m4",
                title: "MiniMax M4",
                note: "MiniMax 旗舰，多模态",
                reasoningEfforts: [.low, .high, .max],
                acceptsImages: true,
                contextLimit: 1_000_000
            ),
            ChatModel(
                id: "step-5",
                title: "Step 5",
                note: "阶跃旗舰，多模态",
                acceptsImages: true,
                contextLimit: 1_000_000
            ),
        ]
    )
}

/// 一个可选模型。`id` 就是发给服务端的模型名。
struct ChatModel: Hashable, Identifiable, Sendable {
    let id: String
    let title: String
    /// 选模型时那句人话，标明上下文量级或开通前提。
    let note: String
    /// Go 上这家模型走哪种 OpenAI 兼容形态；Claude 的 Messages 不在这里。
    var apiStyle: LlmApiStyle = .chat
    /// 这个模型认的 `reasoning_effort` 档位；空数组表示不发这个字段。
    /// 不同模型支持的范围不一样，比如 Kimi K3 只认 max，Grok 不认 max。
    var reasoningEfforts: [ReasoningEffort] = []
    /// 要不要发请求顶层的 `thinking: {"type": "enabled"}`（DeepSeek 思考模式开关）。
    var acceptsThinkingToggle = false
    /// 能不能收图片（多模态）。不确定的模型一律 false，避免把图片发给纯文本端点。
    var acceptsImages = false
    /// 模型上下文窗口 token 上限（来自 models.dev `limit.context`）。未知时 nil，走保守默认预算。
    var contextLimit: Int? = nil

    var acceptsReasoningEffort: Bool { !reasoningEfforts.isEmpty }

    /// 存下来的档位不在这个模型的支持范围时，退回它最接近的默认档。
    var defaultReasoningEffort: ReasoningEffort {
        if reasoningEfforts.contains(.high) { return .high }
        if reasoningEfforts.contains(.max) { return .max }
        return reasoningEfforts.first ?? .high
    }

    /// 只比较装配 wire 配置会用到的字段；标题、备注、图片能力变化不需要重启 runtime。
    func hasSameRuntimeConfiguration(as other: ChatModel) -> Bool {
        id == other.id
            && apiStyle == other.apiStyle
            && reasoningEfforts == other.reasoningEfforts
            && acceptsThinkingToggle == other.acceptsThinkingToggle
    }
}

extension ChatModel: Codable {
    private enum CodingKeys: String, CodingKey {
        case id, title, note, apiStyle, reasoningEfforts, acceptsThinkingToggle, acceptsImages, contextLimit
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        title = try container.decode(String.self, forKey: .title)
        note = try container.decodeIfPresent(String.self, forKey: .note) ?? ""
        let apiRaw = try container.decodeIfPresent(String.self, forKey: .apiStyle) ?? "chat"
        apiStyle = LlmApiStyle(rawValue: apiRaw) ?? .chat
        reasoningEfforts = try container.decodeIfPresent([ReasoningEffort].self, forKey: .reasoningEfforts) ?? []
        acceptsThinkingToggle = try container.decodeIfPresent(Bool.self, forKey: .acceptsThinkingToggle) ?? false
        acceptsImages = try container.decodeIfPresent(Bool.self, forKey: .acceptsImages) ?? false
        contextLimit = try container.decodeIfPresent(Int.self, forKey: .contextLimit)
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(title, forKey: .title)
        try container.encode(note, forKey: .note)
        try container.encode(apiStyle.rawValue, forKey: .apiStyle)
        try container.encode(reasoningEfforts, forKey: .reasoningEfforts)
        try container.encode(acceptsThinkingToggle, forKey: .acceptsThinkingToggle)
        try container.encode(acceptsImages, forKey: .acceptsImages)
        try container.encodeIfPresent(contextLimit, forKey: .contextLimit)
    }
}

/// 提供商选择的持久化。不是秘密，放 UserDefaults 就够；API Key 仍然只在钥匙串。
enum ChatProviderStore {
    static let defaultsKey = "feral.chat.provider"

    static func selected(in defaults: UserDefaults = .standard) -> ChatProvider {
        let raw = defaults.string(forKey: defaultsKey)
        guard let raw,
              let provider = ChatProvider(rawValue: raw) else {
            return .openCodeGo
        }
        return provider
    }

    static func save(_ provider: ChatProvider, to defaults: UserDefaults = .standard) {
        defaults.set(provider.rawValue, forKey: defaultsKey)
    }
}

/// 每个提供商各自记住选中的模型；存了个不认识的名字就退回这家默认，不崩。
enum ChatModelStore {
    /// 存下来的模型 id 原始值；没有存过时才退回当前默认模型 id。
    static func savedID(provider: ChatProvider, in defaults: UserDefaults = .standard) -> String {
        guard let raw = defaults.string(forKey: provider.modelDefaultsKey), !raw.isEmpty else {
            return provider.fallbackModel.id
        }
        return raw
    }

    static func selected(provider: ChatProvider, in defaults: UserDefaults = .standard) -> ChatModel {
        selected(provider: provider, in: defaults, models: provider.models)
    }

    static func selected(
        provider: ChatProvider,
        in defaults: UserDefaults = .standard,
        models: [ChatModel]
    ) -> ChatModel {
        guard let raw = defaults.string(forKey: provider.modelDefaultsKey),
              let model = models.first(where: { $0.id == raw }) else {
            return provider.resolvedModel(id: nil, in: models)
        }
        return model
    }

    static func save(_ model: ChatModel, provider: ChatProvider, to defaults: UserDefaults = .standard) {
        defaults.set(model.id, forKey: provider.modelDefaultsKey)
    }
}
