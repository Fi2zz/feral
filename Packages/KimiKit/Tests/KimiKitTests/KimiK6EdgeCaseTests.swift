import Foundation
import Testing
import KimiKit

@Suite("K6 边界补充测试")
struct KimiK6EdgeCaseTests {
    @Test("PlanReview display 缺失时从 input.plan / input.options 兜底")
    func planReviewInputFallback() {
        let item = KimiItem(
            type: "tool_call", itemId: "p-in", name: "ExitPlanMode",
            input: .object([
                "plan": .string("# 输入中的计划"),
                "options": .array([
                    .object(["label": .string("甲"), "description": .string("方案甲")]),
                    .object(["label": .string("乙")]),
                ]),
            ])
        )
        let vm = KimiToolPresenter.viewModel(from: item)
        #expect(vm.planMarkdown == "# 输入中的计划")
        #expect(vm.planOptions?.count == 2)
        #expect(vm.planOptions?.first?.label == "甲")
        #expect(vm.planOptions?.first?.description == "方案甲")
        #expect(vm.planOptions?.last?.label == "乙")
    }

    @Test("notification 的 answer 同时出现在 answerText 与 summaryMarkdown 便于桥接/降级展示")
    func notificationAnswerInSummaryToo() throws {
        let json = #"""
        {"turn_id":"t","ordinal":0,"kind":"agent","status":"ended","items":[
          {"type":"notification","item_id":"n1","title":"提问回答","body":"已收到回答","severity":"info",
           "answer":{"answers":{"color":"blue"}}}
        ]}
        """#
        let turn = try JSONDecoder().decode(KimiTurn.self, from: Data(json.utf8))
        let msg = try #require(KimiTranscriptMapper.messages(from: [turn]).first)
        #expect(msg.answerText?.contains("blue") == true)
        #expect(msg.summaryMarkdown?.contains("blue") == true)
    }

    @Test("Write inputSummary 含路径、TodoList display.items 空数组回退 input.todos")
    func writeSummaryAndTodoFallback() {
        let write = KimiItem(
            type: "tool_call", name: "Write",
            input: .object(["path": .string("Sources/NewFile.swift"), "content": .string("let a = 1")]),
            display: KimiToolDisplay(kind: "file_io", operation: "write", path: "Sources/NewFile.swift", content: "let a = 1")
        )
        let vmWrite = KimiToolPresenter.viewModel(from: write)
        #expect(vmWrite.inputSummary.contains("Sources/NewFile.swift"))
        #expect(vmWrite.writeContent == "let a = 1")

        let todo = KimiItem(
            type: "tool_call", name: "TodoList",
            input: .object(["todos": .array([.object(["title": .string("回退项"), "status": .string("done")])])]),
            display: KimiToolDisplay(kind: "todo_list", items: [])
        )
        let vmTodo = KimiToolPresenter.viewModel(from: todo)
        #expect(vmTodo.todoItems?.count == 1)
        #expect(vmTodo.todoItems?.first?.title == "回退项")
    }

    @Test("interrupted 与 failed 的 errorText/outputText 边界，以及 cron 单次触发不显示合并 badge")
    func interruptedAndCronSingle() throws {
        let interruptedErr = KimiItem(
            type: "tool_call", name: "Bash", outcome: "interrupted", status: "ended",
            errorText: "用户取消", output: "partial stdout"
        )
        let vm = KimiToolPresenter.viewModel(from: interruptedErr)
        #expect(vm.status == "interrupted")
        #expect(vm.isFailed)
        #expect(vm.errorText == "用户取消")

        let cronJSON = #"""
        {"turn_id":"tc","ordinal":0,"kind":"agent","status":"ended","items":[
          {"type":"user_message","item_id":"c1","text":"定时正文","origin":{"kind":"cron","job_id":"j","schedule":"*/5 * * * *","coalesced_count":1,"stale":false}}
        ]}
        """#
        let turn = try JSONDecoder().decode(KimiTurn.self, from: Data(cronJSON.utf8))
        let msg = try #require(KimiTranscriptMapper.messages(from: [turn]).first)
        #expect(!msg.badges.joined().contains("合并"))
        #expect(!msg.badges.joined().contains("到期"))
        #expect(msg.badges.joined().contains("*/5 * * * *"))
    }
}
