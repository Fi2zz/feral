import Foundation

/// `/meta` 的 `capabilities`（11 个 flag 全部按 Bool? 解码，2.7 等老版本缺失即为 nil）。
public struct KimiCapabilities: Codable, Equatable, Sendable {
    public var websocket: Bool? = nil
    public var fileUpload: Bool? = nil
    public var feedback: Bool? = nil
    public var fsQuery: Bool? = nil
    public var mcp: Bool? = nil
    public var tasks: Bool? = nil
    public var interactionsList: Bool? = nil
    public var sessionWait: Bool? = nil
    public var agentClose: Bool? = nil
    public var sessionContinue: Bool? = nil
    public var promptSubmitAck: Bool? = nil

    public init(
        websocket: Bool? = nil,
        fileUpload: Bool? = nil,
        feedback: Bool? = nil,
        fsQuery: Bool? = nil,
        mcp: Bool? = nil,
        tasks: Bool? = nil,
        interactionsList: Bool? = nil,
        sessionWait: Bool? = nil,
        agentClose: Bool? = nil,
        sessionContinue: Bool? = nil,
        promptSubmitAck: Bool? = nil
    ) {
        self.websocket = websocket
        self.fileUpload = fileUpload
        self.feedback = feedback
        self.fsQuery = fsQuery
        self.mcp = mcp
        self.tasks = tasks
        self.interactionsList = interactionsList
        self.sessionWait = sessionWait
        self.agentClose = agentClose
        self.sessionContinue = sessionContinue
        self.promptSubmitAck = promptSubmitAck
    }

    private enum CodingKeys: String, CodingKey {
        case websocket
        case fileUpload = "file_upload"
        case feedback
        case fsQuery = "fs_query"
        case mcp
        case tasks
        case interactionsList = "interactions_list"
        case sessionWait = "session_wait"
        case agentClose = "agent_close"
        case sessionContinue = "session_continue"
        case promptSubmitAck = "prompt_submit_ack"
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            websocket: c.decodeLenientBool(forKey: .websocket),
            fileUpload: c.decodeLenientBool(forKey: .fileUpload),
            feedback: c.decodeLenientBool(forKey: .feedback),
            fsQuery: c.decodeLenientBool(forKey: .fsQuery),
            mcp: c.decodeLenientBool(forKey: .mcp),
            tasks: c.decodeLenientBool(forKey: .tasks),
            interactionsList: c.decodeLenientBool(forKey: .interactionsList),
            sessionWait: c.decodeLenientBool(forKey: .sessionWait),
            agentClose: c.decodeLenientBool(forKey: .agentClose),
            sessionContinue: c.decodeLenientBool(forKey: .sessionContinue),
            promptSubmitAck: c.decodeLenientBool(forKey: .promptSubmitAck)
        )
    }
}
