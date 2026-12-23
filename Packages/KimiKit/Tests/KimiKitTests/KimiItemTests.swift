import Foundation
import Testing
@testable import KimiKit

@Suite("KimiItem 多态容错与 KimiToolDisplay")
struct KimiItemTests {
    @Test("混合 6 类 item 与多态 error/output/source 整页解码成功且各自归位")
    func mixedSixTypesPageDecodes() throws {
        let json = #"""
        {
          "turns": [
            {
              "turn_id": "t1", "ordinal": 0,
              "items": [
                {
                  "type": "user_message", "item_id": "u1", "created_at": "2026-12-23T08:00:00Z",
                  "text": "帮我跑测试", "placement": "opener", "status": "ended",
                  "origin": {"kind": "skill", "name": "tdd", "path": "/skills/tdd", "args": "--fast"},
                  "skills": [{"name": "tdd", "path": "/skills/tdd", "args": "--fast"}],
                  "prompt_ids": ["p1", "p2"],
                  "attachments": [{"kind": "file", "file_id": "f_1", "name": "a.txt", "size": 900719925474099, "ordinal": 1}],
                  "metadata": {"feral_file_paths": [{"name": "a.txt", "path": "/tmp/a.txt"}]}
                },
                {
                  "type": "assistant_message", "item_id": "a1", "step_index": 1, "status": "ended", "outcome": "completed",
                  "text": "开始执行", "debug": {"model": "kimi-code/k3", "finish_reason": "stop", "usage": {"output": 12, "input_other": 30}}
                },
                {
                  "type": "reasoning", "item_id": "r1", "text": "想想", "started_at": "2026-12-23T08:00:01.500Z", "duration_ms": 1200
                },
                {
                  "type": "tool_call", "item_id": "tool-ok", "name": "Bash", "stage": "executing", "status": "running",
                  "input": {"command": "swift test"}, "input_text": "{\"command\":\"swift test\"}",
                  "display": {"kind": "command", "command": "swift test", "cwd": "/repo"},
                  "fields": {"mcp.oauth.authorization_url": "https://example.com/auth"}
                },
                {
                  "type": "tool_call", "item_id": "tool-fail-str", "name": "Bash", "status": "ended", "outcome": "failed",
                  "output": "partial stdout", "error": "exit code 1",
                  "media": [{"kind": "image", "file_id": "m1", "media_type": "image/png"}],
                  "note": "见截图", "task_id": "task-1", "interaction_id": "ia-1",
                  "agent_refs": [{"agent_id": "child-1", "role": "child", "swarm_index": 1, "task_id": "task-1"}]
                },
                {
                  "type": "tool_call", "item_id": "tool-obj-output", "name": "TaskOutput",
                  "output": {"preview": "line1", "file": "/tmp/task.log", "bytes": 42, "truncated": false}
                },
                {
                  "type": "notification", "item_id": "n1", "notification_id": "ntf-1", "title": "后台完成", "body": "编译通过",
                  "severity": "info", "notification_type": "task.completed",
                  "source": {"kind": "task", "id": "task-1"},
                  "output": {"file": "/tmp/full.log", "preview": "all green", "bytes": 2048, "truncated": true},
                  "answer": {"answers": {"q1": "yes", "q2": true}, "note": "note-1"}
                },
                {
                  "type": "system", "kind": "compaction", "item_id": "sys-compact", "outcome": "failed", "status": "ended",
                  "trigger": "auto", "tokens_before": 120000, "tokens_after": 18000, "compacted_count": 14,
                  "summary": "摘要", "instruction": "保留重点",
                  "error": {"code": "41301", "message": "compaction provider error", "status_code": 400, "retryable": false}
                },
                {
                  "type": "system", "kind": "fork_boundary", "item_id": "sys-fork", "source": "btw",
                  "forked_from": {"agent_id": "main"}
                },
                {
                  "type": "system", "kind": "fork_boundary", "item_id": "sys-fork2", "source": "fork"
                }
              ]
            }
          ]
        }
        """#
        struct Envelope: Decodable { let turns: [KimiTurn] }
        let page = try JSONDecoder().decode(Envelope.self, from: Data(json.utf8))
        #expect(page.turns.count == 1)
        let items = page.turns[0].items
        #expect(items.count == 10)

        let user = items[0]
        #expect(user.type == "user_message")
        #expect(user.itemId == "u1")
        #expect(user.origin?.kind == "skill")
        #expect(user.origin?.name == "tdd")
        #expect(user.origin?.args == "--fast")
        #expect(user.skills?.first?.name == "tdd")
        #expect(user.promptIds == ["p1", "p2"])
        #expect(user.attachments?.first?.size == 900_719_925_474_099)
        #expect(user.metadata?["feral_file_paths"]?.arrayValue?.first?["name"]?.stringValue == "a.txt")
        #expect(user.createdAt == KimiDate.parse("2026-12-23T08:00:00Z"))

        let assistant = items[1]
        #expect(assistant.debug?.model == "kimi-code/k3")
        #expect(assistant.debug?.finishReason == "stop")
        #expect(assistant.debug?.usage?.output == 12)
        #expect(assistant.debug?.usage?.inputOther == 30)

        let reasoning = items[2]
        #expect(reasoning.durationMs == 1200)
        #expect(reasoning.startedAt == KimiDate.parse("2026-12-23T08:00:01.500Z"))

        let runningTool = items[3]
        #expect(runningTool.name == "Bash")
        #expect(runningTool.stage == "executing")
        #expect(runningTool.input?["command"]?.stringValue == "swift test")
        #expect(runningTool.inputText == "{\"command\":\"swift test\"}")
        #expect(runningTool.display?.command == "swift test")
        #expect(runningTool.fields?["mcp.oauth.authorization_url"]?.stringValue == "https://example.com/auth")

        let failTool = items[4]
        #expect(failTool.errorText == "exit code 1")
        #expect(failTool.errorInfo == nil)
        #expect(failTool.errorMessage == "exit code 1")
        #expect(failTool.output == "partial stdout")
        #expect(failTool.outcome == "failed")
        #expect(failTool.media?.first?.fileId == "m1")
        #expect(failTool.note == "见截图")
        #expect(failTool.agentRefs?.first?.agentId == "child-1")
        #expect(failTool.agentRefs?.first?.swarmIndex == 1)
        #expect(failTool.agentRefs?.first?.taskId == "task-1")

        let objOutputTool = items[5]
        #expect(objOutputTool.output == nil)
        #expect(objOutputTool.notificationOutput?.preview == "line1")
        #expect(objOutputTool.notificationOutput?.file == "/tmp/task.log")
        #expect(objOutputTool.notificationOutput?.bytes == 42)

        let notification = items[6]
        #expect(notification.notificationId == "ntf-1")
        #expect(notification.notificationType == "task.completed")
        #expect(notification.severity == "info")
        #expect(notification.output == nil)
        #expect(notification.notificationOutput?.preview == "all green")
        #expect(notification.notificationOutput?.truncated == true)
        #expect(notification.notificationSource?.kind == "task")
        #expect(notification.notificationSource?.id == "task-1")
        #expect(notification.notificationSourceKind == "task")
        #expect(notification.sourceKindString == "task")
        #expect(notification.sourceString == nil)
        #expect(notification.answer?.answers["q1"]?.stringValue == "yes")
        #expect(notification.answer?.answers["q2"]?.boolValue == true)
        #expect(notification.answer?.note == "note-1")

        let compact = items[7]
        #expect(compact.type == "system")
        #expect(compact.kind == "compaction")
        #expect(compact.trigger == "auto")
        #expect(compact.outcome == "failed")
        #expect(compact.tokensBefore == 120000)
        #expect(compact.tokensAfter == 18000)
        #expect(compact.compactedCount == 14)
        #expect(compact.summary == "摘要")
        #expect(compact.instruction == "保留重点")
        #expect(compact.errorText == nil)
        #expect(compact.errorInfo?.code == 41301)
        #expect(compact.errorInfo?.message == "compaction provider error")
        #expect(compact.errorInfo?.statusCode == 400)
        #expect(compact.errorInfo?.retryable == false)

        let forkBtw = items[8]
        #expect(forkBtw.kind == "fork_boundary")
        #expect(forkBtw.sourceRaw == .string("btw"))
        #expect(forkBtw.sourceString == "btw")
        #expect(forkBtw.sourceKindString == "btw")
        #expect(items[9].sourceKindString == "fork")
    }

    @Test("每个 origin kind 解码与字段映射")
    func originKinds() throws {
        let cases: [(String, String)] = [
            (#"{"kind":"user"}"#, "user"),
            (#"{"kind":"plugin_command","plugin_id":"plg","command":"review","args":"--deep"}"#, "plugin_command"),
            (#"{"kind":"cron","job_id":"j1","schedule":"0 * * * *","recurring":true,"coalesced_count":3,"stale":true}"#, "cron"),
            (#"{"kind":"hook","hook_event":"UserPromptSubmit"}"#, "hook"),
            (#"{"kind":"goal"}"#, "goal"),
            (#"{"kind":"retry"}"#, "retry"),
            (#"{"kind":"system"}"#, "system"),
        ]
        for (raw, expectedKind) in cases {
            let item = try JSONDecoder().decode(KimiItem.self, from: Data(#"{"type":"user_message","origin":\#(raw)}"#.utf8))
            #expect(item.origin?.kind == expectedKind)
            if expectedKind == "plugin_command" {
                #expect(item.origin?.pluginId == "plg")
                #expect(item.origin?.command == "review")
            }
            if expectedKind == "cron" {
                #expect(item.origin?.jobId == "j1")
                #expect(item.origin?.schedule == "0 * * * *")
                #expect(item.origin?.recurring == true)
                #expect(item.origin?.coalescedCount == 3)
                #expect(item.origin?.stale == true)
            }
            if expectedKind == "hook" {
                #expect(item.origin?.hookEvent == "UserPromptSubmit")
            }
        }
    }

    @Test("字段形态错乱 torture fixture：任何单字段异常都不会让整组 items 抛错")
    func tortureFixtureNeverThrows() throws {
        let json = #"""
        [
          {"type":"assistant_message","item_id":"good-1","text":"正常文本1","status":"ended"},
          {
            "type":"tool_call","item_id":12345,"turn_id":99,"step_index":"not-int","name":777,
            "text":["array","instead","of","string"],"status":{"weird":true},"outcome":123,
            "started_at":"not a date","duration_ms":"NaN-ish",
            "error":["unexpected"],"output":123456,"source":99,
            "input_text":{"obj":1},"display":"not an object","origin":[1,2,3],
            "skills":"bad","prompt_ids":"not-array","attachments":123,"media":{"not":"array"},
            "fields":["bad"],"task_id":null,"interaction_id":false,
            "agent_refs":[{"agent_id":"ok-agent"},{"agent_id":123,"role":["bad"]}],
            "debug":"bad","tokens_before":"abc","notificationId":12,"title":[],
            "notificationOutput":"bad","answer":42,"metadata":"bad"
          },
          "completely not an object",
          42,
          null,
          {"type":"assistant_message","item_id":"good-2","text":"正常文本2"}
        ]
        """#
        // 非对象元素直接解码 [KimiItem] 也绝不抛错（内部容错 init(from:)）
        let items = try JSONDecoder().decode([KimiItem].self, from: Data(json.utf8))
        #expect(items.count == 6)
        #expect(items[0].itemId == "good-1")
        #expect(items[0].text == "正常文本1")
        #expect(items[5].itemId == "good-2")
        #expect(items[5].text == "正常文本2")

        let weird = items[1]
        #expect(weird.type == "tool_call")
        #expect(weird.itemId == "12345")
        #expect(weird.stepIndex == nil)
        #expect(weird.text == nil)
        #expect(weird.status == nil)
        #expect(weird.outcome == nil)
        #expect(weird.startedAt == nil)
        #expect(weird.errorText == nil)
        #expect(weird.errorInfo == nil)
        #expect(weird.output == nil)
        #expect(weird.notificationOutput == nil)
        #expect(weird.display == nil)
        #expect(weird.origin == nil)
        #expect(weird.skills == nil)
        #expect(weird.fields == nil)
        #expect(weird.debug == nil)
        #expect(weird.tokensBefore == nil)
        #expect(weird.agentRefs?.first?.agentId == "ok-agent")
    }

    @Test("KimiTurn items 中含非对象/坏元素时仍保留好 item 且 turn header 不丢")
    func turnItemsLossyProtection() throws {
        let json = #"""
        {
          "turn_id": "t-ok", "ordinal": 4, "turn_number": 9, "status": "ended", "outcome": "completed",
          "items": [
            {"type":"user_message","item_id":"u1","text":"hi"},
            {"type":"unknown_future_item","item_id":"x1","brand_new_field":{"a":1}}
          ],
          "steps": [{"index":1,"outcome":"completed","usage":{"output":5}}]
        }
        """#
        let turn = try JSONDecoder().decode(KimiTurn.self, from: Data(json.utf8))
        #expect(turn.items.count == 2)
        #expect(turn.items[1].type == "unknown_future_item")
        #expect(turn.items[1].itemId == "x1")
        #expect(turn.steps.count == 1)
        #expect(turn.steps[0].index == 1)
        #expect(turn.steps[0].usage?.output == 5)
    }

    @Test("KimiItem Codable 编码往返不冲突（error/output/source 双形态）")
    func itemRoundTrip() throws {
        let tool = KimiItem(
            type: "tool_call",
            itemId: "t1",
            name: "Bash",
            text: nil,
            errorText: "boom",
            output: "stdout"
        )
        let decodedTool = try JSONDecoder().decode(KimiItem.self, from: JSONEncoder().encode(tool))
        #expect(decodedTool == tool)

        let compact = KimiItem(
            type: "system",
            kind: "compaction",
            errorInfo: KimiErrorInfo(code: 500, message: "bad"),
            trigger: "manual"
        )
        let decodedCompact = try JSONDecoder().decode(KimiItem.self, from: JSONEncoder().encode(compact))
        #expect(decodedCompact == compact)

        let notification = KimiItem(
            type: "notification",
            sourceRaw: .object(["kind": .string("task"), "id": .string("t1")]),
            notificationOutput: KimiNotificationOutput(file: "/tmp/a", preview: "p", bytes: 10, truncated: false),
            answer: KimiNotificationAnswer(answers: ["k": .bool(true)], note: "n")
        )
        let decodedNotification = try JSONDecoder().decode(KimiItem.self, from: JSONEncoder().encode(notification))
        #expect(decodedNotification == notification)
    }

    @Test("KimiToolDisplay 覆盖 13 种 kind 的所有字段及嵌套模型")
    func toolDisplay13Kinds() throws {
        func decode(_ json: String) throws -> KimiToolDisplay {
            try JSONDecoder().decode(KimiToolDisplay.self, from: Data(json.utf8))
        }

        let command = try decode(#"{"kind":"command","command":"ls -la","cwd":"/tmp","description":"list","language":"bash"}"#)
        #expect(command.kind == "command")
        #expect(command.command == "ls -la")
        #expect(command.cwd == "/tmp")
        #expect(command.description == "list")

        let fileIO = try decode(#"{"kind":"file_io","operation":"edit","path":"/a.swift","detail":"ctx","content":"all","before":"old","after":"new","old_text":"o2","new_text":"n2"}"#)
        #expect(fileIO.kind == "file_io")
        #expect(fileIO.operation == "edit")
        #expect(fileIO.path == "/a.swift")
        #expect(fileIO.detail == .string("ctx"))
        #expect(fileIO.content == "all")
        #expect(fileIO.before == "old")
        #expect(fileIO.after == "new")
        #expect(fileIO.oldText == "o2")
        #expect(fileIO.newText == "n2")

        let diff = try decode(#"{"kind":"diff","path":"/a.swift","before":"x","after":"y","hunks":[{"old":1}]}"#)
        #expect(diff.kind == "diff")
        #expect(diff.hunks?.arrayValue?.count == 1)
        let diffNumericHunks = try decode(#"{"kind":"diff","path":"/a.swift","hunks":3}"#)
        #expect(diffNumericHunks.hunks?.doubleValue == 3)

        let search = try decode(#"{"kind":"search","query":"needle","scope":"src"}"#)
        #expect(search.query == "needle")
        #expect(search.scope == "src")

        let url = try decode(#"{"kind":"url_fetch","url":"https://example.com","method":"GET"}"#)
        #expect(url.url == "https://example.com")
        #expect(url.method == "GET")

        let agent = try decode(#"{"kind":"agent_call","agent_name":"explore","prompt":"look around","background":true}"#)
        #expect(agent.agentName == "explore")
        #expect(agent.prompt == "look around")
        #expect(agent.background == true)

        let skill = try decode(#"{"kind":"skill_call","skill_name":"tdd","args":"--watch"}"#)
        #expect(skill.skillName == "tdd")
        #expect(skill.args == "--watch")

        let todo = try decode(#"{"kind":"todo_list","items":[{"title":"写测试","status":"in_progress"},{"title":"实现","status":"pending"}]}"#)
        #expect(todo.items?.count == 2)
        #expect(todo.items?.first?.title == "写测试")
        #expect(todo.items?.first?.status == "in_progress")

        let task = try decode(#"{"kind":"task","task_id":"t-1","status":"running","description":"后台任务","task_kind":"shell"}"#)
        #expect(task.taskId == "t-1")
        #expect(task.status == "running")
        #expect(task.description == "后台任务")
        #expect(task.taskKind == "shell")

        let taskStop = try decode(#"{"kind":"task_stop","task_id":"t-2","task_description":"停掉编译"}"#)
        #expect(taskStop.taskId == "t-2")
        #expect(taskStop.taskDescription == "停掉编译")

        let plan = try decode(#"""
        {"kind":"plan_review","plan":"# Plan","path":"/plan.md","options":[{"label":"A","description":"方案A"},{"label":"B"}],
         "review":{"state":"pending","selected_option":"A","feedback":"looks good"}}
        """#)
        #expect(plan.plan == "# Plan")
        #expect(plan.options?.count == 2)
        #expect(plan.options?.first?.label == "A")
        #expect(plan.options?.last?.description == nil)
        #expect(plan.review?.state == "pending")
        #expect(plan.review?.selectedOption == "A")
        #expect(plan.review?.feedback == "looks good")

        let goal = try decode(#"{"kind":"goal_start","objective":"完成重构","completionCriterion":"测试全绿","mode":"yolo"}"#)
        #expect(goal.objective == "完成重构")
        #expect(goal.completionCriterion == "测试全绿")
        #expect(goal.mode == "yolo")

        let generic = try decode(#"{"kind":"generic","summary":"自定义","detail":{"k":[1,true]}}"#)
        #expect(generic.kind == "generic")
        #expect(generic.summary == "自定义")
        #expect(generic.detail?["k"]?.arrayValue?.count == 2)
    }

    @Test("KimiToolDisplay 未知 kind / 缺 kind / 字段类型错误均不抛错")
    func toolDisplayTolerant() throws {
        let unknown = try JSONDecoder().decode(KimiToolDisplay.self, from: Data(#"{"kind":"brand_new","foo":"bar"}"#.utf8))
        #expect(unknown.kind == "brand_new")

        let missingKind = try JSONDecoder().decode(KimiToolDisplay.self, from: Data(#"{"command":"ls"}"#.utf8))
        #expect(missingKind.kind == "generic")
        #expect(missingKind.command == "ls")

        let badTypes = try JSONDecoder().decode(
            KimiToolDisplay.self,
            from: Data(#"{"kind":"todo_list","items":"oops","options":[{"label":123}],"review":5,"detail":{"ok":1},"background":"yes"}"#.utf8)
        )
        #expect(badTypes.kind == "todo_list")
        #expect(badTypes.items == nil || badTypes.items?.isEmpty == true)
        #expect(badTypes.review == nil)
        #expect(badTypes.detail == .object(["ok": .number(1)]))
    }
}
