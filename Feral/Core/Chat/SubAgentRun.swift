import Foundation

/// 一次子代理委托的可见记录。存最终简报，以及（如果有）紧凑的思考/工具轨迹。
struct SubAgentRun: Codable, Equatable, Sendable, Identifiable {
    let id: UUID
    let task: String
    let status: String
    let output: String
    let rounds: Int
    let tools: [String]
    /// 模型给这个子代理起的名字/人设；老消息没有时为 nil。
    let name: String?
    /// 模型给的 emoji 头像；老消息没有时为 nil。
    let avatar: String?
    /// 实时过程的历史快照；老消息没有这个字段时为 nil。
    let trace: [SubAgentLiveStep]?

    init(
        id: UUID = UUID(),
        task: String,
        status: String,
        output: String,
        rounds: Int,
        tools: [String],
        name: String? = nil,
        avatar: String? = nil,
        trace: [SubAgentLiveStep]? = nil
    ) {
        self.id = id
        self.task = task
        self.status = status
        self.output = output
        self.rounds = rounds
        self.tools = tools
        self.name = name
        self.avatar = avatar
        self.trace = trace
    }

    var traceSteps: [SubAgentLiveStep] { trace ?? [] }

    private enum CodingKeys: String, CodingKey {
        case id, task, status, output, rounds, tools, name, avatar, trace
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        task = try container.decode(String.self, forKey: .task)
        status = try container.decode(String.self, forKey: .status)
        output = try container.decode(String.self, forKey: .output)
        rounds = try container.decode(Int.self, forKey: .rounds)
        tools = try container.decode([String].self, forKey: .tools)
        name = try container.decodeIfPresent(String.self, forKey: .name)
        avatar = try container.decodeIfPresent(String.self, forKey: .avatar)
        trace = try container.decodeIfPresent([SubAgentLiveStep].self, forKey: .trace)
    }
}

enum SubAgentSnapshotCodec {
    static func encode(_ runs: [SubAgentRun]) -> String {
        guard !runs.isEmpty, let data = try? JSONEncoder().encode(runs) else { return "" }
        return String(decoding: data, as: UTF8.self)
    }

    static func decode(_ raw: String) -> [SubAgentRun] {
        guard !raw.isEmpty, let data = raw.data(using: .utf8) else { return [] }
        return (try? JSONDecoder().decode([SubAgentRun].self, from: data)) ?? []
    }
}
