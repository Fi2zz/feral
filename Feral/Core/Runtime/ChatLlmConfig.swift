import Foundation
import SwiftusCore
import SwiftusLLM

/// 对话 LLM 的端点与模型配置，全部按当前选中的提供商取值。
/// 环境变量覆盖是 OpenCode Go 的联调通道（`make run-mock`）。
enum ChatLlmConfig {
    static var provider: ChatProvider {
        ChatProviderStore.selected()
    }

    /// 设置页当前点选的模型（不跟随联调环境变量，界面能力位以用户点选为准）。
    static var selectedModel: ChatModel {
        ChatModelStore.selected(provider: provider)
    }

    static var baseUrl: String {
        overridden("BASE_URL") ?? provider.defaultBaseUrl
    }

    /// 模型：联调可用环境变量顶掉 > 设置页点选的 > 默认。
    static var model: String {
        overridden("MODEL") ?? ChatModelStore.selected(provider: provider).id
    }

    /// 推理档位：联调用环境变量顶掉 > 设置页选过的 > 默认 high。
    /// 当前模型不认这个档位时退回它自己的默认档（比如 Kimi K3 只有 max）。
    static var reasoningEffort: ReasoningEffort {
        let candidate: ReasoningEffort
        if let raw = overridden("REASONING_EFFORT"),
           let effort = ReasoningEffort(rawValue: raw) {
            candidate = effort
        } else {
            candidate = ReasoningEffortStore.selected()
        }
        return resolvedEffort(candidate)
    }

    /// 档位被环境变量钉住时设置页的选择器不生效，界面上只显示值，免得以为改了有用。
    static var isEffortOverridden: Bool {
        overridden("REASONING_EFFORT") != nil
    }

    /// 端点或模型被环境变量改过：界面上要能看出来，免得以为在跟真服务说话。
    static var isOverridden: Bool {
        isBaseUrlOverridden || isModelOverridden
    }

    static var isBaseUrlOverridden: Bool {
        overridden("BASE_URL") != nil
    }

    static var isModelOverridden: Bool {
        overridden("MODEL") != nil
    }

    /// 要并进请求体顶层的字段。按当前模型的能力位组，一个多余字段都不发。
    static var requestOptions: [String: JSONValue]? { options(effort: reasoningEffort, thinking: true) }

    /// 意图判断这类轻量请求用低档，且不主动打开思考：只要一个词，不值得多等。
    static var lightRequestOptions: [String: JSONValue]? { options(effort: .low, thinking: false) }

    private static func options(effort: ReasoningEffort, thinking: Bool) -> [String: JSONValue]? {
        guard let current = currentModel else {
            return nil
        }
        var options: [String: JSONValue] = [:]
        if thinking, current.acceptsThinkingToggle, current.apiStyle == .chat {
            options["thinking"] = .object(["type": .string("enabled")])
        }
        if current.reasoningEfforts.contains(effort) {
            switch current.apiStyle {
            case .chat:
                options["reasoning_effort"] = .string(effort.rawValue)
            case .responses:
                // Responses API 把档位放在 reasoning.effort，顶层 reasoning_effort 会 400。
                options["reasoning"] = .object(["effort": .string(effort.rawValue)])
            }
        }
        return options.isEmpty ? nil : options
    }

    static func openAi() -> OpenAiConfig {
        var config = OpenAiConfig(name: provider.rawValue, baseUrl: baseUrl, model: model)
        config.credentialKey = provider.credentialKey
        config.apiStyle = currentModel?.apiStyle ?? .chat
        config.userAgent = "Feral/0.1.0"
        return config
    }

    private static var currentModel: ChatModel? {
        provider.models.first { $0.id == model }
    }

    private static func resolvedEffort(_ candidate: ReasoningEffort) -> ReasoningEffort {
        guard let currentModel else { return candidate }
        if currentModel.reasoningEfforts.contains(candidate) { return candidate }
        return currentModel.defaultReasoningEffort
    }

    /// 空串当作没设，免得 `OPENCODE_GO_BASE_URL=` 反而把默认端点顶掉。
    /// 键名按提供商前缀拼：OpenCode Go 是 `OPENCODE_GO_*`。
    private static func overridden(_ suffix: String) -> String? {
        guard let prefix = provider.environmentPrefix,
              let value = ProcessInfo.processInfo.environment["\(prefix)_\(suffix)"], !value.isEmpty else { return nil }
        return value
    }
}

/// 推理档位。各模型支持的范围不同，见 `ChatModel.reasoningEfforts`。
///
/// 这里的默认取 `high`：日常对话满档推理收益有限，却要等更久、花更多 token。
/// 模型不认存下来的档位时会退回它自己的默认档。
enum ReasoningEffort: String, CaseIterable, Sendable, Codable {
    case low
    case high
    case max

    static let fallback: ReasoningEffort = .high
}

/// 设置页选过的推理档位。不是秘密，放 UserDefaults；具体模型不认这个档位时
/// 由 `ChatLlmConfig.reasoningEffort` 退回模型自己的默认档。
enum ReasoningEffortStore {
    static let defaultsKey = "feral.chat.reasoning.effort"

    static func selected(in defaults: UserDefaults = .standard) -> ReasoningEffort {
        let raw = defaults.string(forKey: defaultsKey)
        guard let raw,
              let effort = ReasoningEffort(rawValue: raw) else {
            return .fallback
        }
        return effort
    }

    static func save(_ effort: ReasoningEffort, to defaults: UserDefaults = .standard) {
        defaults.set(effort.rawValue, forKey: defaultsKey)
    }
}
