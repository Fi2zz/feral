import Foundation

/// 版本 + capability flag + experimental_flags 门控（纯值类型，无负缓存可变状态）。
public struct KimiGates: Sendable, Equatable {
    public let capabilities: KimiCapabilities?
    /// 解析后的 `server_version` 数值版本（解析失败为 nil）。
    public let serverVersion: KimiVersion?
    public let experimentalFlags: [String: Bool]

    public init(
        capabilities: KimiCapabilities?,
        serverVersion: String?,
        experimentalFlags: [String: Bool] = [:]
    ) {
        self.capabilities = capabilities
        self.serverVersion = serverVersion.flatMap { KimiVersion($0) }
        self.experimentalFlags = experimentalFlags
    }

    public init(meta: KimiMeta) {
        self.init(
            capabilities: meta.capabilities,
            serverVersion: meta.serverVersion,
            experimentalFlags: meta.experimentalFlags ?? [:]
        )
    }

    /// 带 capability flag 的特性门统一规则：
    /// - flag 非 nil：须 `flag == true`，且 version 存在时须满足最低版本（version 缺失/解析不出时 flag 说了算）；
    /// - flag 为 nil：仅看 version（version 缺失则 false）。
    private func flagGate(_ flag: Bool?, minMajor: Int, minMinor: Int, minPatch: Int = 0) -> Bool {
        let versionOK = serverVersion?.atLeast(minMajor, minMinor, minPatch)
        if let flag {
            return flag && (versionOK ?? true)
        }
        return versionOK ?? false
    }

    private func versionGate(_ major: Int, _ minor: Int, _ patch: Int = 0) -> Bool {
        serverVersion?.atLeast(major, minor, patch) ?? false
    }

    public var canUseContinue: Bool { flagGate(capabilities?.sessionContinue, minMajor: 2, minMinor: 8) }
    public var canUseAgentClose: Bool { flagGate(capabilities?.agentClose, minMajor: 2, minMinor: 8) }
    public var canUseServerQuery: Bool { versionGate(2, 8) }
    public var canUseWorkspaceRoot: Bool { versionGate(2, 8) }
    public var canUseContextSummary: Bool { versionGate(2, 8) }
    public var canUseUIPreferences: Bool { versionGate(2, 9) }
    public var canUseProfileRevision: Bool { versionGate(2, 9) }
    public var canUseWorktree: Bool { versionGate(2, 9) }
    public var canUsePutPrompt: Bool { versionGate(2, 10, 1) }
    public var canUseQueueFrames: Bool { versionGate(2, 10, 1) }
    public var canUseCompactionSchedule: Bool { versionGate(2, 10, 1) }
    public var canUsePromptBody8MiB: Bool { versionGate(2, 10, 2) }

    public var maxPromptBodyBytes: Int {
        canUsePromptBody8MiB ? 8 * 1024 * 1024 : 1024 * 1024
    }

    /// `prompt_submit_ack` 严格看 flag `== true`；version 存在时须 >=2.11，version 缺失时由 flag 决定。
    public var canUsePromptSubmitAck: Bool {
        guard capabilities?.promptSubmitAck == true else { return false }
        return serverVersion?.atLeast(2, 11) ?? true
    }

    public var canUseURLMetadata: Bool { versionGate(2, 11) }
    public var canUseQuotaResetCards: Bool { versionGate(2, 11) }
    public var canUseSessionImport: Bool { versionGate(2, 10) }
    public var canUseMCPEntries: Bool { versionGate(2, 10, 1) }
    public var canUseSkills: Bool { versionGate(2, 7) }

    public var canPredictPrompt: Bool { experimentalFlags["prompt_prediction"] == true }
    public var canUseTower: Bool { experimentalFlags["tower"] == true }

    // 纯 capability flag 透传便利属性（Spec §3.1 速查表里的 capability 门）
    public var canUseWebSocket: Bool { capabilities?.websocket == true }
    public var canUseFileUpload: Bool { capabilities?.fileUpload == true }
    public var canUseFeedback: Bool { capabilities?.feedback == true }
    public var canUseFSQuery: Bool { capabilities?.fsQuery == true }
    public var canUseMCP: Bool { capabilities?.mcp == true }
    public var canUseTasks: Bool { capabilities?.tasks == true }
    public var canUseInteractionsList: Bool { capabilities?.interactionsList == true }
    public var canUseSessionWait: Bool { capabilities?.sessionWait == true }
}
