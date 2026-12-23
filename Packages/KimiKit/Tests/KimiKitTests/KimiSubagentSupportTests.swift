import Testing
@testable import KimiKit

@Suite("KimiSubagentSupport 子代理成员展开与摘要")
struct KimiSubagentSupportTests {
    @Test("工具名判别与 positionalItems")
    func namesAndPositionalItems() {
        #expect(KimiSubagentSupport.subagentToolName("Agent"))
        #expect(KimiSubagentSupport.subagentToolName("task"))
        #expect(KimiSubagentSupport.subagentToolName("SubAgent"))
        #expect(KimiSubagentSupport.subagentToolName("AgentSwarm"))
        #expect(!KimiSubagentSupport.subagentToolName("Bash"))
        #expect(!KimiSubagentSupport.subagentToolName(nil))

        let input: JSONValue = .object(["items": .array([.string("任务A"), .string("任务B"), .number(3)])])
        #expect(KimiSubagentSupport.positionalItems(from: input) == ["任务A", "任务B", ""])
        #expect(KimiSubagentSupport.positionalItems(from: nil) == [])
        #expect(KimiSubagentSupport.nonEmpty("  x  ") == "x")
        #expect(KimiSubagentSupport.nonEmpty("   ") == nil)
    }

    @Test("refs 乱序按 1-based swarm_index 对齐 items，过滤 main 与重复并生成 scoped key")
    func alignsSummariesBySwarmIndex() {
        let refs = [
            KimiAgentRef(agentId: "m2", role: "member", swarmIndex: 2),
            KimiAgentRef(agentId: "m1", role: "member", swarmIndex: 1),
            KimiAgentRef(agentId: "main", role: "parent", swarmIndex: 0),
            KimiAgentRef(agentId: "m2", role: "member", swarmIndex: 2),
        ]
        let layout = KimiSubagentSupport.swarmLayout(
            refs: refs,
            sessionID: "s1",
            input: .object(["items": .array([.string("任务A"), .string("任务B")])])
        )
        #expect(layout.ids == ["s1::m2", "s1::m1"])
        #expect(layout.summaries == ["任务B", "任务A"])

        #expect(KimiSubagentSupport.swarmLayout(refs: refs, sessionID: nil, input: nil).ids.isEmpty)
    }

    @Test("resume_agent_ids 字典非空时生成非空摘要（修复摘要为空 bug）")
    func resumeAgentIDsSummaries() throws {
        // 1) resume + 新 items 混合（官方 swarm_index 1 起连续编号：resume 为 1，新 item 为 2）
        let refs = [
            KimiAgentRef(agentId: "old-1", role: "member", swarmIndex: 1),
            KimiAgentRef(agentId: "new-1", role: "member", swarmIndex: 2),
        ]
        let input: JSONValue = .object([
            "items": .array([.string("新任务 B")]),
            "resume_agent_ids": .object(["old-1": .string("继续修复登录")]),
        ])
        let layout = KimiSubagentSupport.swarmLayout(refs: refs, sessionID: "s1", input: input)
        #expect(layout.ids == ["s1::old-1", "s1::new-1"])
        #expect(layout.summaries == ["继续修复登录", "新任务 B"])
        #expect(layout.summaries.allSatisfy { !$0.isEmpty })

        // 1b) refs 乱序且缺 swarmIndex 时，resume 成员不会挤偏新 spawn 成员的 positional 回退
        let mixedNoIndex = [
            KimiAgentRef(agentId: "old-1", swarmIndex: nil),
            KimiAgentRef(agentId: "new-2", swarmIndex: nil),
            KimiAgentRef(agentId: "new-1", swarmIndex: nil),
        ]
        let twoItemsInput: JSONValue = .object([
            "items": .array([.string("任务一"), .string("任务二")]),
            "resume_agent_ids": .object(["old-1": .string("继续旧任务")]),
        ])
        let mixedLayout = KimiSubagentSupport.swarmLayout(refs: mixedNoIndex, sessionID: "s1", input: twoItemsInput)
        #expect(mixedLayout.summaries == ["继续旧任务", "任务一", "任务二"])

        // 1c) 有 swarmIndex 且乱序：按 swarm_index - 1 - resumeCount 精确映射回 items
        let outOfOrderWithIndex = [
            KimiAgentRef(agentId: "new-2", swarmIndex: 3),
            KimiAgentRef(agentId: "old-1", swarmIndex: 1),
            KimiAgentRef(agentId: "new-1", swarmIndex: 2),
        ]
        let orderedLayout = KimiSubagentSupport.swarmLayout(refs: outOfOrderWithIndex, sessionID: "s1", input: twoItemsInput)
        #expect(orderedLayout.summaries == ["任务二", "继续旧任务", "任务一"])

        // 2) 只有 resume_agent_ids（无 refs 或 refs 不全）也能生成成员项
        let resumeOnlyItem = KimiItem(
            type: "tool_call",
            name: "AgentSwarm",
            input: .object([
                "resume_agent_ids": .object([
                    "r2": .string("继续第二个任务"),
                    "r1": .string("继续第一个任务"),
                ]),
            ])
        )
        let members = KimiSubagentSupport.members(from: resumeOnlyItem, sessionID: "s1")
        #expect(members.map(\.agentID) == ["r1", "r2"], "字典 resume 成员按 key 排序保证确定性")
        #expect(members.map(\.summary) == ["继续第一个任务", "继续第二个任务"])
        #expect(members.map(\.scopedKey) == ["s1::r1", "s1::r2"])

        let info = KimiSubagentSupport.info(for: resumeOnlyItem, sessionID: "s1")
        #expect(info.isSubagentCall)
        #expect(info.agentIDs == ["r1", "r2"])
        #expect(info.sessionIDs == ["s1::r1", "s1::r2"])
        #expect(info.itemSummaries == ["继续第一个任务", "继续第二个任务"])
        #expect(info.itemSummaries.count == info.sessionIDs.count)
    }

    @Test("Agent 短标题取 input.description，subagent_type 与长 prompt 分离")
    func singleAgentInfo() {
        let item = KimiItem(
            type: "tool_call",
            name: "Agent",
            input: .object([
                "description": .string("梳理登录流程"),
                "prompt": .string("请详细阅读所有认证相关源码并输出调用链……"),
                "subagent_type": .string("explore"),
            ]),
            display: KimiToolDisplay(kind: "agent_call", agentName: "explore", prompt: "请详细阅读所有认证相关源码并输出调用链……")
        )
        let info = KimiSubagentSupport.info(for: item, sessionID: "root-s")
        #expect(info.isSubagentCall)
        #expect(info.description == "梳理登录流程")
        #expect(info.agent == "explore")
        #expect(info.prompt == "请详细阅读所有认证相关源码并输出调用链……")
        #expect(info.sessionID == nil && info.sessionIDs.isEmpty)

        // 子 agent 的 agent_id 可在外层 item.agentId 或 fields.task 中
        let childTool = KimiItem(
            type: "tool_call",
            name: "Agent",
            fields: [
                "task": .object([
                    "kind": .string("agent"),
                    "agentId": .string("child-from-task"),
                    "description": .string("修复单测"),
                    "subagentType": .string("coder"),
                ]),
            ],
            agentId: "child-from-top"
        )
        let childInfo = KimiSubagentSupport.info(for: childTool, sessionID: "s-root")
        #expect(childInfo.agentIDs == ["child-from-task"])
        #expect(childInfo.sessionIDs == ["s-root::child-from-task"])
        #expect(childInfo.sessionID == "s-root::child-from-task")
        #expect(childInfo.agent == "coder")
        #expect(childInfo.description == "修复单测")
        #expect(childInfo.itemSummaries.count == 1 && !childInfo.itemSummaries[0].isEmpty)
    }

    @Test("tool_call.fields.task 的 {agentId, description, subagentType} 完整提取")
    func fieldsTaskExtraction() {
        let item = KimiItem(
            type: "tool_call",
            name: "Agent",
            fields: [
                "task": .object([
                    "kind": .string("agent"),
                    "agentId": .string("agent-xyz"),
                    "description": .string("编写文档"),
                    "subagentType": .string("general"),
                ]),
            ]
        )
        let info = KimiSubagentSupport.info(for: item, sessionID: "s1")
        #expect(info.agentIDs == ["agent-xyz"])
        #expect(info.sessionID == "s1::agent-xyz")
        #expect(info.agent == "general")
        #expect(info.description == "编写文档")

        // input.resume 恢复已有 agent 也能提取 id
        let resumed = KimiItem(
            type: "tool_call",
            name: "Agent",
            input: .object([
                "resume": .string("existing-agent"),
                "prompt": .string("继续刚才的工作"),
            ])
        )
        let rInfo = KimiSubagentSupport.info(for: resumed, sessionID: "s1")
        #expect(rInfo.agentIDs.contains("existing-agent"))
        #expect(rInfo.sessionID == "s1::existing-agent")
    }

    @Test("非子代理工具不误报")
    func nonSubagentItem() {
        let bash = KimiItem(
            type: "tool_call",
            name: "Bash",
            input: .object(["command": .string("ls")])
        )
        let info = KimiSubagentSupport.info(for: bash, sessionID: "s1")
        #expect(!info.isSubagentCall)
        #expect(info.sessionIDs.isEmpty && info.agentIDs.isEmpty)
        #expect(KimiSubagentSupport.members(from: bash, sessionID: "s1").isEmpty)
    }
}
