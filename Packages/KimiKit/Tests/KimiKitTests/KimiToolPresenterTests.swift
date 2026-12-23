import Foundation
import Testing
import KimiKit

@Suite("K6 KimiToolPresenter 工具视图模型")
struct KimiToolPresenterTests {
    private func decodeItem(_ json: String) throws -> KimiItem {
        try JSONDecoder().decode(KimiItem.self, from: Data(json.utf8))
    }

    @Test("status 统一语义：interrupted 非成功、失败集合、awaiting_approval、running 与 succeeded")
    func statusSemantics() {
        let interrupted = KimiItem(type: "tool_call", itemId: "t1", name: "Bash", outcome: "interrupted", status: "ended")
        let vmInterrupted = KimiToolPresenter.viewModel(from: interrupted)
        #expect(vmInterrupted.status == "interrupted")
        #expect(vmInterrupted.status != "succeeded")
        #expect(vmInterrupted.isFailed)
        #expect(!vmInterrupted.isError)

        let failedOutcomes = ["failed", "cancelled", "canceled", "denied", "killed", "timed_out", "lost"]
        for outcome in failedOutcomes {
            let item = KimiItem(type: "tool_call", name: "Bash", outcome: outcome, status: "ended", output: "bad output")
            let vm = KimiToolPresenter.viewModel(from: item)
            #expect(vm.status == "failed", "outcome \(outcome) 应为 failed")
            #expect(vm.isFailed)
            #expect(vm.isError)
            #expect(vm.errorText == "bad output")
            #expect(vm.outputText == nil, "失败输出应放 errorText 而非混入 outputText")
        }

        let explicitError = KimiItem(
            type: "tool_call", name: "Bash", outcome: "failed", status: "ended",
            errorInfo: KimiErrorInfo(message: "权限不足"), output: "partial"
        )
        let vmErr = KimiToolPresenter.viewModel(from: explicitError)
        #expect(vmErr.errorText == "权限不足")
        #expect(vmErr.status == "failed")

        let awaiting = KimiItem(type: "tool_call", name: "Bash", status: "running", stage: "awaiting_approval")
        let vmAwait = KimiToolPresenter.viewModel(from: awaiting)
        #expect(vmAwait.status == "awaiting_approval")
        #expect(!vmAwait.isFailed)

        let succeeded = KimiItem(type: "tool_call", name: "Bash", outcome: "completed", status: "ended", output: "ok")
        let vmOk = KimiToolPresenter.viewModel(from: succeeded)
        #expect(vmOk.status == "succeeded")
        #expect(!vmOk.isFailed)
        #expect(!vmOk.isError)
        #expect(vmOk.outputText == "ok")
        #expect(vmOk.errorText == nil)

        let running = KimiItem(type: "tool_call", name: "Bash", status: "running", stage: "executing")
        #expect(KimiToolPresenter.status(for: running) == "running")
        #expect(KimiToolPresenter.viewModel(from: running).status == "running")
    }

    @Test("inputSummary 覆盖 Bash/Grep pattern/Glob/WebSearch/FetchURL/Read 路径与 command/cwd")
    func inputSummaryExtraction() throws {
        let bash = KimiItem(
            type: "tool_call", name: "Bash",
            input: .object(["command": .string("git status --short"), "cwd": .string("/tmp/repo")]),
            display: KimiToolDisplay(kind: "command", command: "git status --short", cwd: "/tmp/repo")
        )
        let vmBash = KimiToolPresenter.viewModel(from: bash)
        #expect(vmBash.inputSummary.contains("git status --short"))
        #expect(vmBash.command == "git status --short")
        #expect(vmBash.commandCWD == "/tmp/repo")

        // display 尚未生成时也能从 input 提取
        let grepOnlyInput = KimiItem(
            type: "tool_call", name: "Grep",
            input: .object(["pattern": .string("kScanFolder"), "path": .string("Sources")])
        )
        #expect(KimiToolPresenter.viewModel(from: grepOnlyInput).inputSummary.contains("kScanFolder"))

        // display.path 存在时 Grep 仍必须展示 input.pattern
        let grepWithDisplay = try decodeItem(#"""
        {"type":"tool_call","item_id":"g1","name":"Grep","input":{"pattern":"needle_123","path":"src/"},
         "display":{"kind":"file_io","operation":"grep","path":"src/"}}
        """#)
        let vmGrep = KimiToolPresenter.viewModel(from: grepWithDisplay)
        #expect(vmGrep.inputSummary.contains("needle_123"), "Grep 摘要必须含 input.pattern，实际：\(vmGrep.inputSummary)")

        let glob = KimiItem(type: "tool_call", name: "Glob", input: .object(["pattern": .string("**/*.swift")]))
        #expect(KimiToolPresenter.viewModel(from: glob).inputSummary.contains("**/*.swift"))

        let search = KimiItem(type: "tool_call", name: "WebSearch", input: .object(["query": .string("kimi k2 release")]))
        #expect(KimiToolPresenter.viewModel(from: search).inputSummary.contains("kimi k2 release"))

        let fetch = KimiItem(type: "tool_call", name: "FetchURL", input: .object(["url": .string("https://example.com/doc")]))
        #expect(KimiToolPresenter.viewModel(from: fetch).inputSummary.contains("https://example.com/doc"))

        let read = KimiItem(
            type: "tool_call", name: "Read",
            input: .object(["path": .string("README.md")]),
            display: KimiToolDisplay(kind: "file_io", operation: "read", path: "README.md")
        )
        #expect(KimiToolPresenter.viewModel(from: read).inputSummary.contains("README.md"))
    }

    @Test("Agent shortTitle 优先 input.description 绝不使用长 prompt，detailPrompt 存完整 prompt")
    func agentShortTitleAndPrompt() {
        let longPrompt = "你是一个子代理，请深入阅读整个代码库并逐文件分析其中的所有细节，不要遗漏任何边界条件……（超长 prompt）"
        let item = KimiItem(
            type: "tool_call", itemId: "ag-tool", name: "Agent",
            input: .object([
                "description": .string("修复登录闪退"),
                "subagent_type": .string("general"),
                "prompt": .string(longPrompt),
            ]),
            display: KimiToolDisplay(kind: "agent_call", agentName: "general", prompt: longPrompt)
        )
        let vm = KimiToolPresenter.viewModel(from: item)
        #expect(vm.shortTitle == "修复登录闪退")
        #expect(vm.detailPrompt == longPrompt)
        #expect(vm.shortTitle != vm.detailPrompt)
        #expect(vm.inputSummary.contains("修复登录闪退"))

        let noDesc = KimiItem(
            type: "tool_call", name: "Agent",
            input: .object(["subagent_type": .string("explore"), "prompt": .string(longPrompt)]),
            display: KimiToolDisplay(kind: "agent_call", prompt: longPrompt)
        )
        let vm2 = KimiToolPresenter.viewModel(from: noDesc)
        #expect(vm2.shortTitle == "explore")
        #expect(vm2.shortTitle?.contains("深入阅读整个代码库") == false)
        #expect(vm2.detailPrompt == longPrompt)
    }

    @Test("Write writeContent 与全增 diff、Edit 真 LCS diff 保留上下文行、diff kind")
    func writeAndEditDiffs() {
        let write = KimiItem(
            type: "tool_call", name: "Write",
            display: KimiToolDisplay(kind: "file_io", operation: "write", path: "notes/a.txt", content: "hello\nworld")
        )
        let vmWrite = KimiToolPresenter.viewModel(from: write)
        #expect(vmWrite.writeContent == "hello\nworld")
        let writeDiff = vmWrite.diffText ?? ""
        #expect(writeDiff.contains("+hello"))
        #expect(writeDiff.contains("+world"))

        let edit = KimiItem(
            type: "tool_call", name: "Edit",
            display: KimiToolDisplay(
                kind: "file_io", operation: "edit", path: "src/A.swift",
                before: "func a() {\n    return 1\n}\nlet x = 10",
                after: "func a() {\n    return 2\n}\nlet x = 10"
            )
        )
        let vmEdit = KimiToolPresenter.viewModel(from: edit)
        let diff = vmEdit.diffText ?? ""
        #expect(diff.contains("-    return 1"))
        #expect(diff.contains("+    return 2"))
        let lines = diff.components(separatedBy: "\n")
        let ctx = lines.filter { !$0.hasPrefix("-") && !$0.hasPrefix("+") }
        #expect(!ctx.isEmpty, "真 LCS diff 必须保留无 +/- 前缀的 context 行：\(diff)")
        #expect(ctx.contains { $0.contains("func a() {") })
        #expect(ctx.contains { $0.contains("let x = 10") })
        #expect(vmEdit.beforeText == "func a() {\n    return 1\n}\nlet x = 10")
        #expect(vmEdit.afterText == "func a() {\n    return 2\n}\nlet x = 10")
        #expect(vmEdit.files.contains("src/A.swift"))
        #expect(vmEdit.changedFiles.contains("src/A.swift"))

        let diffKind = KimiToolDisplay(kind: "diff", path: "b.txt", oldText: "foo", newText: "bar")
        #expect(KimiToolPresenter.diffText(for: KimiItem(type: "tool_call", name: "Edit", display: diffKind))?.contains("-foo") == true)
    }

    @Test("Skill / TodoList / NotifyUser 字段提取")
    func skillTodoNotify() {
        let skill = KimiItem(
            type: "tool_call", name: "Skill",
            input: .object(["skill": .string("pdf"), "args": .string("merge a.pdf")]),
            display: KimiToolDisplay(kind: "skill_call", skillName: "pdf", args: "merge a.pdf")
        )
        let vmSkill = KimiToolPresenter.viewModel(from: skill)
        #expect(vmSkill.skillName == "pdf")
        #expect(vmSkill.skillArgs == "merge a.pdf")
        #expect(vmSkill.inputSummary.contains("pdf"))
        #expect(vmSkill.inputSummary.contains("merge a.pdf"))

        let skillNoDisplay = KimiItem(
            type: "tool_call", name: "Skill",
            input: .object(["skill_name": .string("review"), "args": .string("src")])
        )
        #expect(KimiToolPresenter.viewModel(from: skillNoDisplay).skillName == "review")

        let todoDisplay = KimiToolDisplay(
            kind: "todo_list",
            items: [KimiTodoItem(title: "第一步", status: "done"), KimiTodoItem(title: "第二步", status: "pending")]
        )
        let todo = KimiItem(type: "tool_call", name: "TodoList", display: todoDisplay)
        let vmTodo = KimiToolPresenter.viewModel(from: todo)
        #expect(vmTodo.todoItems?.count == 2)
        #expect(vmTodo.inputSummary.contains("2"))

        let todoInputOnly = KimiItem(
            type: "tool_call", name: "TodoWrite",
            input: .object(["todos": .array([
                .object(["title": .string("A"), "status": .string("pending")]),
                .object(["title": .string("B"), "status": .string("in_progress")]),
            ])])
        )
        let vmTodo2 = KimiToolPresenter.viewModel(from: todoInputOnly)
        #expect(vmTodo2.todoItems?.count == 2)
        #expect(vmTodo2.todoItems?.first?.title == "A")

        let notify = KimiItem(
            type: "tool_call", name: "NotifyUser",
            outcome: "completed",
            status: "ended",
            input: .object(["title": .string("阶段进展"), "message": .string("已完成 3/5 项")]),
            output: "Update shown to the user."
        )
        let vmNotify = KimiToolPresenter.viewModel(from: notify)
        #expect(vmNotify.notifyUserTitle == "阶段进展")
        #expect(vmNotify.notifyUserMessage == "已完成 3/5 项")
    }

    @Test("PlanReview / goal_start camelCase / Goal output / CronCreate 解析")
    func planGoalCron() throws {
        let plan = KimiItem(
            type: "tool_call", name: "ExitPlanMode",
            display: KimiToolDisplay(
                kind: "plan_review",
                plan: "# 实施计划\n1. 改模型",
                options: [KimiPlanOption(label: "方案A", description: "快速"), KimiPlanOption(label: "方案B", description: "稳妥")],
                review: KimiPlanReviewState(state: "approved", selectedOption: "方案A", feedback: "就选A")
            )
        )
        let vmPlan = KimiToolPresenter.viewModel(from: plan)
        #expect(vmPlan.planMarkdown == "# 实施计划\n1. 改模型")
        #expect(vmPlan.planOptions?.count == 2)
        #expect(vmPlan.planReviewState == "approved")
        #expect(vmPlan.planReviewSelectedOption == "方案A")
        #expect(vmPlan.planReviewFeedback == "就选A")

        let goalStart = try decodeItem(#"""
        {"type":"tool_call","item_id":"gs","name":"CreateGoal",
         "display":{"kind":"goal_start","objective":"完成重构","completionCriterion":"全部测试通过","mode":"auto"}}
        """#)
        let vmGoalStart = KimiToolPresenter.viewModel(from: goalStart)
        #expect(vmGoalStart.goalObjective == "完成重构")
        #expect(vmGoalStart.goalCompletionCriterion == "全部测试通过")

        let goalOut = KimiItem(
            type: "tool_call", name: "CreateGoal",
            output: #"{"goal":{"objective":"发布 1.0","completionCriterion":"上架 App Store","status":"active"}}"#
        )
        let vmGoalOut = KimiToolPresenter.viewModel(from: goalOut)
        #expect(vmGoalOut.goalObjective == "发布 1.0")
        #expect(vmGoalOut.goalCompletionCriterion == "上架 App Store")

        let cron = KimiItem(
            type: "tool_call", name: "CronCreate",
            output: "id: job-9\ncron: 0 9 * * *\nhumanSchedule: 每天 9 点\nrecurring: true\nprompt: \"巡检\""
        )
        let vmCron = KimiToolPresenter.viewModel(from: cron)
        #expect(vmCron.cronJobs?.count == 1)
        #expect(vmCron.cronJobs?.first?.id == "job-9")
        #expect(vmCron.cronJobs?.first?.cron == "0 9 * * *")
        #expect(vmCron.cronJobs?.first?.prompt == "巡检")

        let cronEmpty = KimiItem(type: "tool_call", name: "CronList", output: "cron_jobs: 0")
        #expect(KimiToolPresenter.viewModel(from: cronEmpty).cronJobs == [])
    }

    @Test("media base64 解码、note/fields 保留与 mcpOAuthURL 多形态提取")
    func mediaFieldsOAuth() {
        let pngData = Data([1, 2, 3])
        let b64 = pngData.base64EncodedString()
        let item = KimiItem(
            type: "tool_call", itemId: "media-tool", name: "ReadMediaFile",
            durationMs: 123.5,
            media: [
                KimiMedia(kind: "image", fileId: nil, url: "data:image/png;base64,\(b64)", mediaType: "image/png"),
                KimiMedia(kind: "image", fileId: "fid-2", url: nil, mediaType: "image/jpeg"),
            ],
            note: "已读取截图",
            fields: [
                "mcp.oauth.authorization_url": .string("https://mcp.example.com/authorize?client=feral"),
                "other": .string("keep"),
            ],
            taskId: "task-77",
            interactionId: "ia-88"
        )
        let vm = KimiToolPresenter.viewModel(from: item)
        #expect(vm.media.count == 2)
        #expect(vm.media[0].decodedBase64Data == pngData)
        #expect(vm.media[0].url == "data:image/png;base64,\(b64)")
        #expect(vm.media[1].fileID == "fid-2")
        #expect(vm.note == "已读取截图")
        #expect(vm.fieldsJSON?.contains("mcp.oauth.authorization_url") == true)
        #expect(vm.fieldsJSON?.contains("keep") == true)
        #expect(vm.mcpOAuthURL == "https://mcp.example.com/authorize?client=feral")
        #expect(vm.taskID == "task-77")
        #expect(vm.interactionID == "ia-88")
        #expect(vm.displayKind == nil)
        #expect(vm.durationMs == 123.5)
        #expect(vm.id == "media-tool")

        #expect(KimiToolPresenter.mcpOAuthURL(from: [
            "custom": .object(["authorizationUrl": .string("https://auth.example.com/start")]),
        ]) == "https://auth.example.com/start")

        #expect(KimiToolPresenter.mcpOAuthURL(from: [
            "mcp_oauth": .string("{\"authorizationUrl\":\"https://nested.example.com/oauth\"}"),
        ]) == "https://nested.example.com/oauth")

        #expect(KimiToolPresenter.mcpOAuthURL(from: ["unrelated": .string("plain text")]) == nil)
    }

    @Test("subagentRefs 与 inputJSONText/inputText 回退")
    func subagentAndInputJSON() {
        let item = KimiItem(
            type: "tool_call", itemId: nil, name: "Agent",
            input: .object(["description": .string("调研模块"), "items": .array([.string("调研模块 A")])]),
            inputText: nil,
            display: KimiToolDisplay(kind: "agent_call", agentName: "explore"),
            agentRefs: [KimiAgentRef(agentId: "sub-1", role: "worker", swarmIndex: 1, taskId: "task-1")]
        )
        let vm = KimiToolPresenter.viewModel(from: item)
        #expect(!vm.id.isEmpty)
        #expect(vm.subagentRefs.count == 1)
        #expect(vm.subagentRefs[0].agentId == "sub-1")
        #expect(vm.subagentRefs[0].role == "worker")
        #expect(vm.subagentRefs[0].swarmIndex == 1)
        #expect(vm.subagentRefs[0].taskId == "task-1")
        #expect(vm.subagentRefs[0].title == "调研模块 A")
        #expect(vm.inputJSONText?.contains("description") == true)
        #expect(vm.inputJSONText?.contains("\n") == true)

        let streamingOnly = KimiItem(type: "tool_call", name: "Bash", inputText: "{\"command\":\"ls")
        #expect(KimiToolPresenter.viewModel(from: streamingOnly).inputJSONText == "{\"command\":\"ls")
    }
}
