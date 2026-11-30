import Foundation
import SwiftusCore
import SwiftusLLM

/// 对话 LLM 的端点与模型配置，全部按当前选中的提供商取值。
/// 环境变量覆盖是 DeepSeek 与 OpenCode Go 的联调通道（`make run-mock`）。
enum CoachLlmConfig {
    static var provider: CoachProvider {
        CoachProviderStore.selected()
    }

    /// 设置页当前点选的模型（不跟随联调环境变量，界面能力位以用户点选为准）。
    static var selectedModel: CoachModel {
        CoachModelStore.selected(provider: provider)
    }

    static var baseUrl: String {
        overridden("BASE_URL") ?? provider.defaultBaseUrl
    }

    /// 模型：联调可用环境变量顶掉 > 设置页点选的 > 默认。
    static var model: String {
        overridden("MODEL") ?? CoachModelStore.selected(provider: provider).id
    }

    /// 推理档位：联调用环境变量顶掉 > 设置页选过的 > 默认 high。只对认这个参数的模型有意义。
    static var reasoningEffort: ReasoningEffort {
        if let raw = overridden("REASONING_EFFORT"),
           let effort = ReasoningEffort(rawValue: raw) {
            return effort
        }
        return ReasoningEffortStore.selected()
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
        guard let current = provider.models.first(where: { $0.id == model }) else {
            return nil
        }
        var options: [String: JSONValue] = [:]
        if thinking, current.acceptsThinkingToggle {
            options["thinking"] = .object(["type": .string("enabled")])
        }
        if current.acceptsReasoningEffort {
            options["reasoning_effort"] = .string(effort.rawValue)
        }
        return options.isEmpty ? nil : options
    }

    static func openAi() -> OpenAiConfig {
        var config = OpenAiConfig(name: provider.rawValue, baseUrl: baseUrl, model: model)
        config.credentialKey = provider.credentialKey
        config.userAgent = "Feral/0.1.0"
        return config
    }

    /// 空串当作没设，免得 `DEEPSEEK_BASE_URL=` 反而把默认端点顶掉。
    /// 键名按提供商前缀拼：DeepSeek 是 `DEEPSEEK_*`，OpenCode Go 是 `OPENCODE_GO_*`。
    private static func overridden(_ suffix: String) -> String? {
        guard let prefix = provider.environmentPrefix,
              let value = ProcessInfo.processInfo.environment["\(prefix)_\(suffix)"], !value.isEmpty else { return nil }
        return value
    }
}

/// 推理档位。DeepSeek 与 OpenCode Go 上认这个参数的模型都支持 `low` / `high` / `max`。
///
/// 这里的默认取 `high`：日常对话满档推理收益有限，却要等更久、花更多 token。认这个参数的模型见
/// `CoachModel.acceptsReasoningEffort`。
enum ReasoningEffort: String, CaseIterable, Sendable {
    case low
    case high
    case max

    static let fallback: ReasoningEffort = .high
}

/// 设置页选过的推理档位。不是秘密，放 UserDefaults；认 effort 的模型共用这一档，
/// 存了个认不出的值就退回默认，不崩。
enum ReasoningEffortStore {
    static let defaultsKey = "feral.coach.reasoning.effort"

    static func selected(in defaults: UserDefaults = .standard) -> ReasoningEffort {
        guard let raw = defaults.string(forKey: defaultsKey),
              let effort = ReasoningEffort(rawValue: raw) else {
            return .fallback
        }
        return effort
    }

    static func save(_ effort: ReasoningEffort, to defaults: UserDefaults = .standard) {
        defaults.set(effort.rawValue, forKey: defaultsKey)
    }
}
