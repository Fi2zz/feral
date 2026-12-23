import Foundation
import Testing
@testable import KimiKit

@Suite("KimiApprovalAction 与 KimiToolDisplayHelper")
struct KimiApprovalAndDisplayTests {
    private func expectDict(_ actual: [String: Any], _ expected: [String: Any]) {
        #expect(NSDictionary(dictionary: actual).isEqual(NSDictionary(dictionary: expected)))
    }

    @Test("普通审批四种动作 body（scope 仅 approveSession，feedback trim 非空才带）")
    func approvalActionBodies() {
        expectDict(KimiApprovalAction.approveOnce().bodyObject(), [
            "kind": "approval", "decision": "approved",
        ])
        expectDict(KimiApprovalAction.approveOnce(feedback: "  同意执行  ").bodyObject(), [
            "kind": "approval", "decision": "approved", "feedback": "同意执行",
        ])
        expectDict(KimiApprovalAction.approveOnce(feedback: "   ").bodyObject(), [
            "kind": "approval", "decision": "approved",
        ])
        expectDict(KimiApprovalAction.approveSession(feedback: nil).bodyObject(), [
            "kind": "approval", "decision": "approved", "scope": "session",
        ])
        expectDict(KimiApprovalAction.approveSession(feedback: "本会话放行").bodyObject(), [
            "kind": "approval", "decision": "approved", "scope": "session", "feedback": "本会话放行",
        ])
        expectDict(KimiApprovalAction.reject().bodyObject(), [
            "kind": "approval", "decision": "rejected",
        ])
        expectDict(KimiApprovalAction.reject(feedback: "风险太大").bodyObject(), [
            "kind": "approval", "decision": "rejected", "feedback": "风险太大",
        ])
        expectDict(KimiApprovalAction.cancel.bodyObject(), [
            "kind": "approval", "decision": "cancelled",
        ])
        expectDict(KimiApprovalAction.approveSession().body, [
            "kind": "approval", "decision": "approved", "scope": "session",
        ])
        for action: KimiApprovalAction in [
            KimiApprovalAction.approveOnce(), KimiApprovalAction.approveSession(),
            KimiApprovalAction.reject(), KimiApprovalAction.cancel,
        ] {
            #expect(action.bodyData != nil)
            if case .approveSession = action {
                #expect(action.bodyObject()["scope"] as? String == "session")
            } else {
                #expect(action.bodyObject()["scope"] == nil)
            }
        }
    }

    @Test("summaryText 覆盖 13 类 kind 与关键兜底规则")
    func summaryTextKinds() {
        let skillDisplay = KimiToolDisplay(kind: "skill_call", skillName: "commit", args: "-m \"fix bug\"", summary: nil)
        #expect(KimiToolDisplayHelper.summaryText(for: skillDisplay, toolName: "Skill", input: .object(["x": .number(1)]))
            == "commit -m \"fix bug\"")
        let skillNoArgs = KimiToolDisplay(kind: "skill_call", skillName: "review", summary: nil)
        #expect(KimiToolDisplayHelper.summaryText(for: skillNoArgs, toolName: "Skill", input: .object(["prompt": .string("raw")]))
            == "review")
        // skillName 为 nil 也不回退成 JSON 字符串
        let skillNilName = KimiToolDisplay(kind: "skill_call", summary: nil)
        let skillNilText = KimiToolDisplayHelper.summaryText(for: skillNilName, toolName: "Skill", input: .object(["a": .string("b")]))
        #expect(!skillNilText.contains("{") && !skillNilText.contains("\"a\""))

        let todos = KimiToolDisplay(kind: "todo_list", items: [
            KimiTodoItem(title: "A", status: "done"),
            KimiTodoItem(title: "B", status: "in_progress"),
            KimiTodoItem(title: "C", status: "pending"),
        ])
        #expect(KimiToolDisplayHelper.summaryText(for: todos, toolName: "TodoList", input: nil) == "Todo 清单（1/3）")

        let todosFromInput = KimiToolDisplay(kind: "todo_list")
        let inputTodos: JSONValue = .object([
            "todos": .array([
                .object(["title": .string("x"), "status": .string("done")]),
                .object(["title": .string("y"), "status": .string("pending")]),
            ]),
        ])
        #expect(KimiToolDisplayHelper.summaryText(for: todosFromInput, toolName: "TodoList", input: inputTodos)
            == "Todo 清单（1/2）")

        #expect(KimiToolDisplayHelper.summaryText(for: KimiToolDisplay(kind: "plan_review", plan: "p")) == "计划审阅")
        #expect(KimiToolDisplayHelper.summaryText(for: KimiToolDisplay(kind: "goal_start", objective: "重构支付")) == "重构支付")
        #expect(KimiToolDisplayHelper.summaryText(for: KimiToolDisplay(kind: "command", command: "swift test")) == "swift test")
        #expect(KimiToolDisplayHelper.summaryText(for: KimiToolDisplay(kind: "file_io", operation: "edit", path: "A.swift"))
            == "edit A.swift")
        #expect(KimiToolDisplayHelper.summaryText(
            for: KimiToolDisplay(kind: "file_io", operation: "glob", path: ""),
            toolName: "Glob",
            input: .object(["pattern": .string("**/*.swift")])
        ) == "glob **/*.swift")

        #expect(KimiToolDisplayHelper.summaryText(for: KimiToolDisplay(kind: "generic", summary: "读取文件")) == "读取文件")
        let genericFallback = KimiToolDisplayHelper.summaryText(
            for: KimiToolDisplay(kind: "generic"),
            toolName: "Custom",
            input: .object(["b": .number(2), "a": .string("x")])
        )
        #expect(genericFallback.contains("\"a\":\"x\"") && genericFallback.contains("\"b\":2"))
        #expect(genericFallback.count <= 201)

        // NotifyUser 特判 input.title / input.message
        let notify = KimiToolDisplayHelper.summaryText(
            for: KimiToolDisplay(kind: "generic"),
            toolName: "NotifyUser",
            input: .object(["title": .string("进展"), "message": .string("已完成一半")])
        )
        #expect(notify == "进展：已完成一半" || notify == "进展" || notify == "已完成一半")

        // search / Grep pattern
        #expect(KimiToolDisplayHelper.summaryText(for: KimiToolDisplay(kind: "search", query: "needle")) == "needle")
        #expect(KimiToolDisplayHelper.summaryText(for: KimiToolDisplay(kind: "generic"), toolName: "Grep", input: .object(["pattern": .string("TODO")]))
            .contains("TODO"))

        // Agent 短标题优先 input.description 而非长 prompt
        let agentInput: JSONValue = .object([
            "description": .string("梳理登录流程"),
            "prompt": .string("这是一段非常非常长的完整任务提示词……"),
        ])
        let agentSummary = KimiToolDisplayHelper.summaryText(
            for: KimiToolDisplay(kind: "agent_call", agentName: "explore", prompt: "这是一段非常非常长的完整任务提示词……"),
            toolName: "Agent",
            input: agentInput
        )
        #expect(agentSummary == "梳理登录流程")

        // url_fetch / task / task_stop 不为空
        #expect(KimiToolDisplayHelper.summaryText(for: KimiToolDisplay(kind: "url_fetch", url: "https://example.com")).contains("https://example.com"))
        #expect(!KimiToolDisplayHelper.summaryText(for: KimiToolDisplay(kind: "task", description: "后台编译", taskId: "t1", status: "running")).isEmpty)
        #expect(!KimiToolDisplayHelper.summaryText(for: KimiToolDisplay(kind: "task_stop", taskId: "t1", taskDescription: "后台编译")).isEmpty)
    }

    @Test("editDiff 返回真 LCS diff 而非全删全加伪 diff")
    func editDiffs() throws {
        let edit = KimiToolDisplay(kind: "file_io", operation: "edit", path: "a.txt", before: "a\nb\nc", after: "a\nB\nc")
        #expect(KimiToolDisplayHelper.editDiff(for: edit) == " a\n-b\n+B\n c")
        let lines = try #require(KimiToolDisplayHelper.editDiffLines(for: edit))
        #expect(lines.map(\.kind) == [.context, .delete, .add, .context])

        let editFromNil = KimiToolDisplay(kind: "file_io", operation: "edit", before: nil, after: "x")
        #expect(KimiToolDisplayHelper.editDiff(for: editFromNil) == "+x")

        let editNilBoth = KimiToolDisplay(kind: "file_io", operation: "edit")
        #expect(KimiToolDisplayHelper.editDiff(for: editNilBoth) == nil)

        let editOldNewText = KimiToolDisplay(kind: "file_io", operation: "edit", oldText: "old", newText: "new")
        #expect(KimiToolDisplayHelper.editDiff(for: editOldNewText) == "-old\n+new")

        let diffKind = KimiToolDisplay(kind: "diff", path: "a", before: "1\n2", after: "1\n3")
        #expect(KimiToolDisplayHelper.editDiff(for: diffKind) == " 1\n-2\n+3")
        let diffOldNew = KimiToolDisplay(kind: "diff", oldText: "p", newText: "q")
        #expect(KimiToolDisplayHelper.editDiff(for: diffOldNew) == "-p\n+q")

        let writeExisting = KimiToolDisplay(kind: "file_io", operation: "write", content: "a\nB\nc", before: "a\nb\nc")
        #expect(KimiToolDisplayHelper.editDiff(for: writeExisting) == " a\n-b\n+B\n c")

        let writeNew = KimiToolDisplay(kind: "file_io", operation: "write", content: "hello\nworld", before: nil)
        #expect(KimiToolDisplayHelper.editDiff(for: writeNew) == "+hello\n+world")

        #expect(KimiToolDisplayHelper.editDiff(for: KimiToolDisplay(kind: "file_io", operation: "read", path: "a")) == nil)
        #expect(KimiToolDisplayHelper.editDiff(for: KimiToolDisplay(kind: "command", command: "ls")) == nil)
    }
}
