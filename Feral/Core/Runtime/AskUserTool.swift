import Foundation
import SwiftusCore
import SwiftusFoundation

/// 主代理向用户提一个澄清问题。只给主代理，子代理不能反问用户。
@ContextTreeActor
final class AskUserTool: Tool {
    let name = "ask_user"
    let description = "向用户提出一个澄清问题并等待回答。能从上下文推断的不要问，一次只问一个关键问题。"
    let riskLevel: ToolRisk = .low

    let params: [ParamSpec] = [
        .string("question", description: "要问用户的问题", required: true),
        .array("options", items: .string("item"), description: "可选答案；不给就让用户自由输入"),
    ]

    private let broker: AgentQuestionBroker

    init(broker: AgentQuestionBroker) {
        self.broker = broker
    }

    func call(_ context: ToolContext) async throws -> ToolResult {
        let question = try context.requireString("question")
        let options = (try context.array("options"))?.compactMap(\.stringValue) ?? []
        do {
            let answer = try await broker.ask(question: question, options: options)
            return .success(answer)
        } catch AgentQuestionError.cancelled {
            return .failure("用户取消了提问。")
        } catch {
            return .failure("提问失败：\(error.localizedDescription)")
        }
    }
}
