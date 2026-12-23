import Foundation
import Testing
import KimiKit

@Suite("K6 KimiTranscriptMapper 转录映射")
struct KimiTranscriptMapperTests {
    private func decodeTurn(_ json: String) throws -> KimiTurn {
        try JSONDecoder().decode(KimiTurn.self, from: Data(json.utf8))
    }

    @Test("6 类 item 映射与按 step 聚合 assistant，插入 system/notification/user 正确切分")
    func sixTypesAndStepGrouping() throws {
        let turn = try decodeTurn(#"""
        {
          "turn_id":"turn-1","ordinal":4,"turn_number":9,"kind":"agent","status":"running","outcome":"running_now",
          "usage":{"input_other":120,"output":30,"input_cache_read":80,"input_cache_creation":10},
          "items":[
            {"type":"user_message","item_id":"u1","step_index":0,"text":"帮我改 bug","placement":"opener","origin":{"kind":"user"}},
            {"type":"reasoning","item_id":"r1","step_index":0,"text":"先定位原因","duration_ms":1450},
            {"type":"tool_call","item_id":"tc1","step_index":0,"name":"Grep","status":"ended","outcome":"completed",
             "input":{"pattern":"bug"},"output":"found"},
            {"type":"assistant_message","item_id":"a1","step_index":0,"text":"定位到了","debug":{"model":"kimi-k2-thinking"}},
            {"type":"assistant_message","item_id":"a2","step_index":1,"text":"第一步回复","debug":{"model":"kimi-k2-thinking"}},
            {"type":"system","item_id":"s1","kind":"notice_text","text":"系统提示","step_index":2},
            {"type":"assistant_message","item_id":"a3","step_index":3,"text":"继续回答"},
            {"type":"notification","item_id":"n1","title":"后台完成","body":"任务结束","severity":"info"},
            {"type":"user_message","item_id":"u2","step_index":4,"text":"再补充一点","placement":"steer","origin":{"kind":"user"}}
          ]
        }
        """#)
        let messages = KimiTranscriptMapper.messages(from: [turn])
        #expect(messages.map(\.role) == ["user", "assistant", "assistant", "system", "assistant", "system", "user"])

        let step0 = messages[1]
        #expect(step0.id == "turn-1:step:0")
        #expect(step0.reasoning == ["先定位原因"])
        #expect(step0.reasoningDurationMs == 1450)
        #expect(step0.text == "定位到了")
        #expect(step0.toolCalls.count == 1)
        #expect(step0.toolCalls.first?.inputSummary.contains("bug") == true)
        #expect(step0.modelName == "kimi-k2-thinking")
        #expect(step0.usage == turn.usage)
        #expect(step0.isStreaming)
        #expect(step0.itemIDs.contains("r1") && step0.itemIDs.contains("tc1") && step0.itemIDs.contains("a1"))

        let step1 = messages[2]
        #expect(step1.text == "第一步回复")
        #expect(step1.modelName == "kimi-k2-thinking")
        #expect(step1.id != step0.id)

        let sys = messages[3]
        #expect(sys.kindHint == "normal" || sys.kindHint == "system")
        #expect(sys.text == "系统提示")

        let afterSys = messages[4]
        #expect(afterSys.text == "继续回答")
        #expect(afterSys.modelName == nil, "无 debug.model 时应为 nil 而不是伪造")

        let notif = messages[5]
        #expect(notif.kindHint == "notification")
        #expect(notif.progressTitle == "后台完成")
        #expect(notif.text == "任务结束")

        let steer = messages[6]
        #expect(steer.text == "再补充一点")
        #expect(steer.badges.contains("插话"))
        #expect(!steer.canUndo)

        for m in messages {
            #expect(m.turnID == "turn-1")
            #expect(m.turnNumber == 9)
            #expect(m.ordinal == 4)
            #expect(m.outcome == "running_now")
            #expect(m.turnTurnIDForAction == "turn-1")
        }
        #expect(Set(messages.map(\.id)).count == messages.count)
    }

    @Test("turns 乱序输入按 ordinal 升序输出")
    func turnsSortedByOrdinal() {
        let t2 = KimiTurn(turnId: "t2", ordinal: 2, items: [
            KimiItem(type: "user_message", itemId: "u2", text: "第二条", origin: KimiOrigin(kind: "user"), placement: "opener"),
        ])
        let t0 = KimiTurn(turnId: "t0", ordinal: 0, items: [
            KimiItem(type: "user_message", itemId: "u0", text: "第一条", origin: KimiOrigin(kind: "user"), placement: "opener"),
        ])
        let messages = KimiTranscriptMapper.messages(from: [t2, t0])
        #expect(messages.map(\.text) == ["第一条", "第二条"])
        #expect(messages.map(\.ordinal) == [0, 2])
    }

    @Test("origin 8 种 kind 展示规则：skill/goal/cron/plugin_command/hook/retry/system/user")
    func originEightKinds() throws {
        let turn = try decodeTurn(#"""
        {
          "turn_id":"orig","ordinal":1,"kind":"agent","status":"ended",
          "items":[
            {"type":"user_message","item_id":"o-user","text":"正常提问","placement":"opener","origin":{"kind":"user"}},
            {"type":"user_message","item_id":"o-skill","text":"---\nname: pdf\n完整 SKILL.md 几千字正文绝不能露出\n---","placement":"opener",
             "origin":{"kind":"skill","name":"pdf","path":"/skills/pdf/SKILL.md","args":"合并 report.pdf"}},
            {"type":"user_message","item_id":"o-skill-noargs","text":"SKILL.md body","placement":"opener",
             "origin":{"kind":"skill","name":"commit"}},
            {"type":"user_message","item_id":"o-plugin","text":"展开后的插件命令模板全文","placement":"opener",
             "origin":{"kind":"plugin_command","plugin_id":"p1","command":"review","args":"PR-42"}},
            {"type":"user_message","item_id":"o-cron","text":"请检查今日构建状态","origin":
             {"kind":"cron","job_id":"j1","schedule":"0 9 * * *","recurring":true,"coalesced_count":4,"stale":true}},
            {"type":"user_message","item_id":"o-hook","text":"Hook 注入提示","placement":"opener","origin":{"kind":"hook","hook_event":"UserPromptSubmit"}},
            {"type":"user_message","item_id":"o-goal-empty","text":"  \n ","origin":{"kind":"goal"}},
            {"type":"user_message","item_id":"o-goal-text","text":"继续完成目标剩余部分","origin":{"kind":"goal"}},
            {"type":"user_message","item_id":"o-retry","text":"重试上一次请求","origin":{"kind":"retry"}},
            {"type":"user_message","item_id":"o-sys","text":"系统自动注入","origin":{"kind":"system"}}
          ]
        }
        """#)
        let messages = KimiTranscriptMapper.messages(from: [turn])
        #expect(messages.count == 10)
        #expect(Set(messages.map(\.id)).count == messages.count)

        let user = messages[0]
        #expect(user.role == "user" && user.kindHint == "normal" && user.canUndo)
        #expect(user.text == "正常提问")

        let skill = messages[1]
        #expect(skill.text == "合并 report.pdf")
        #expect(!skill.text.contains("SKILL.md"))
        #expect(!skill.text.contains("几千字正文"))
        #expect(skill.skillBadge == "pdf")
        #expect(!skill.badges.isEmpty)
        #expect(skill.canUndo)

        let skillNoArgs = messages[2]
        #expect(skillNoArgs.text == "/commit")
        #expect(skillNoArgs.skillBadge == "commit")

        let plugin = messages[3]
        #expect(plugin.text == "PR-42")
        #expect(plugin.badges.contains("/review"))
        #expect(!plugin.text.contains("模板全文"))
        #expect(plugin.canUndo)

        let cron = messages[4]
        #expect(cron.role == "system")
        #expect(cron.kindHint == "cron")
        #expect(cron.text == "请检查今日构建状态")
        let cronBadges = cron.badges.joined(separator: " ")
        #expect(cronBadges.contains("0 9 * * *"), "cron badge 应含 schedule：\(cron.badges)")
        #expect(cronBadges.contains("4"), "cron badge 应含 coalesced_count 提示：\(cron.badges)")
        #expect(cronBadges.contains("7") || cronBadges.contains("到期") || cronBadges.contains("过期"), "cron badge 应含 stale 提示：\(cron.badges)")
        #expect(cron.badges.contains { $0.contains("定时") })
        #expect(!cron.canUndo)

        let hook = messages[5]
        #expect(hook.badges.contains("Hook"))
        #expect(hook.text == "Hook 注入提示")
        #expect(!hook.canUndo)

        let goalEmpty = messages[6]
        #expect(goalEmpty.role == "system")
        #expect(goalEmpty.kindHint == "goal_continuation")
        #expect(!goalEmpty.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        #expect(goalEmpty.text.contains("目标续跑"))
        #expect(!goalEmpty.canUndo)

        let goalText = messages[7]
        #expect(goalText.text == "继续完成目标剩余部分")
        #expect(!goalText.canUndo)

        let retry = messages[8]
        #expect(retry.text == "重试上一次请求")
        #expect(!retry.canUndo)

        let sysOrigin = messages[9]
        #expect(sysOrigin.text == "系统自动注入")
        #expect(!sysOrigin.canUndo)
    }

    @Test("skills 数组胶囊与 canUndo 严格条件")
    func skillsArrayAndCanUndo() {
        let agentTurn = KimiTurn(
            turnId: "ta", ordinal: 0, kind: "agent", status: "ended",
            items: [
                KimiItem(
                    type: "user_message", itemId: "with-skills", text: "处理一下", origin: KimiOrigin(kind: "user"), placement: "opener",
                    skills: [KimiSkillRef(name: "pdf", args: "a.pdf"), KimiSkillRef(name: "review")]
                ),
                KimiItem(type: "user_message", itemId: "no-place", text: "无 placement", origin: KimiOrigin(kind: "user")),
                KimiItem(type: "user_message", itemId: "skill-steer", text: "skill 插话", origin: KimiOrigin(kind: "skill", name: "pdf"), placement: "steer"),
            ]
        )
        let sysTurn = KimiTurn(
            turnId: "ts", ordinal: 1, kind: "system", status: "ended",
            items: [
                KimiItem(type: "user_message", itemId: "sys-u", text: "系统轮里的 user", origin: KimiOrigin(kind: "user"), placement: "opener"),
            ]
        )
        let messages = KimiTranscriptMapper.messages(from: [agentTurn, sysTurn])
        let first = messages[0]
        #expect(first.skillBadge == "pdf")
        #expect(first.badges.contains { $0.contains("pdf") })
        #expect(first.badges.contains { $0.contains("review") })
        #expect(first.canUndo)
        #expect(!messages[1].canUndo)
        #expect(!messages[2].canUndo)
        #expect(!messages[3].canUndo)
    }

    @Test("附件分离与 MIME 推断（png/mp4/data URL 不写死 jpeg）")
    func attachmentsAndMIME() throws {
        let turn = try decodeTurn(#"""
        {
          "turn_id":"att","ordinal":0,"kind":"agent","status":"ended",
          "items":[{
            "type":"user_message","item_id":"u-att","text":"附件如下","placement":"opener","origin":{"kind":"user"},
            "attachments":[
              {"kind":"image","file_id":"img-1","name":"photo.png","size":100},
              {"kind":"image","file_id":null,"url":"data:image/webp;base64,AQID","name":"inline"},
              {"kind":"video","file_id":"vid-1","name":"movie.mp4","size":2048},
              {"kind":"file","name":"说明书.pdf","size":4096},
              {"kind":"audio","name":"voice.m4a"},
              {"kind":"video","file_id":"vid-2","name":"clip"}
            ]
          }]
        }
        """#)
        let msg = try #require(KimiTranscriptMapper.messages(from: [turn]).first)
        #expect(msg.attachments.count == 2)
        #expect(msg.attachments[0].fileId == "img-1")
        #expect(msg.attachments[0].mediaType == "image/png")
        #expect(msg.attachments[1].mediaType == "image/webp")
        #expect(msg.attachments[1].url == "data:image/webp;base64,AQID")

        #expect(msg.attachmentFiles.count == 4)
        let video = msg.attachmentFiles.first { $0.fileID == "vid-1" }
        #expect(video?.mime == "video/mp4")
        #expect(video?.kind == "video")
        #expect(video?.size == 2048)

        let pdf = msg.attachmentFiles.first { $0.name == "说明书.pdf" }
        #expect(pdf != nil, "没有 file_id 的文件也必须保留 chip")
        #expect(pdf?.mime == "application/pdf")
        #expect(pdf?.size == 4096)
        #expect(pdf?.kind == "file")

        let audio = msg.attachmentFiles.first { $0.name == "voice.m4a" }
        #expect(audio?.kind == "audio")
        #expect(audio?.mime != "application/octet-stream")
        #expect(audio?.mime != "image/jpeg")

        let noExtVideo = msg.attachmentFiles.first { $0.fileID == "vid-2" }
        #expect(noExtVideo?.mime == "video/mp4")

        #expect(Set(msg.attachmentFiles.map(\.id)).count == msg.attachmentFiles.count)
    }

    @Test("空 items 失败轮与非空 failed turn 合成错误卡")
    func failedTurnErrorCards() {
        let blocked = KimiTurn(
            turnId: "f1", ordinal: 0, kind: "agent", status: "ended",
            outcome: "failed", endReason: "blocked",
            error: KimiErrorInfo(message: "安全 Hook 拒绝执行"), items: []
        )
        let msgs1 = KimiTranscriptMapper.messages(from: [blocked])
        #expect(msgs1.count == 1)
        let m1 = msgs1.first
        #expect(m1?.role == "error")
        #expect(m1?.kindHint == "error")
        #expect(m1?.isFailed == true)
        #expect(m1?.severity == "error")
        #expect(m1?.text.contains("安全 Hook 拒绝执行") == true)
        #expect(m1?.badges.contains("已被 Hook 拦截") == true || m1?.text.contains("已被 Hook 拦截") == true)

        let noErrObj = KimiTurn(turnId: "f2", ordinal: 1, status: "ended", outcome: "failed", items: [])
        let msgs2 = KimiTranscriptMapper.messages(from: [noErrObj])
        #expect(msgs2.count == 1)
        #expect(msgs2.first?.role == "error")
        #expect(msgs2.first?.text.contains("本轮执行失败") == true || msgs2.first?.text.isEmpty == false)

        let partialTurn = KimiTurn(
            turnId: "f3", ordinal: 2, kind: "agent", status: "ended",
            outcome: "failed", error: KimiErrorInfo(message: "Provider 503 overloaded"),
            items: [
                KimiItem(type: "assistant_message", itemId: "a-part", stepIndex: 0, text: "我已经生成了半截"),
            ]
        )
        let msgs3 = KimiTranscriptMapper.messages(from: [partialTurn])
        #expect(msgs3.count == 2)
        #expect(msgs3[0].role == "assistant")
        #expect(msgs3[0].text == "我已经生成了半截")
        #expect(msgs3[1].role == "error")
        #expect(msgs3[1].isFailed)
        #expect(msgs3[1].text.contains("Provider 503 overloaded"))
        #expect(msgs3[0].id != msgs3[1].id)
    }

    @Test("compaction 成败区分与 tokens/summary/error")
    func compactionCards() throws {
        let turn = try decodeTurn(#"""
        {
          "turn_id":"comp","ordinal":3,"kind":"system","status":"ended",
          "items":[
            {"type":"system","item_id":"c-ok-auto","kind":"compaction","trigger":"auto","outcome":"completed",
             "tokens_before":120000,"tokens_after":18000,"summary":"## 摘要内容\n保留了关键决策"},
            {"type":"system","item_id":"c-ok-manual","kind":"compaction","trigger":"manual","outcome":"completed",
             "tokens_before":5000,"tokens_after":1200},
            {"type":"system","item_id":"c-fail","kind":"compaction","trigger":"auto","outcome":"failed",
             "error":"模型上下文不足导致压缩失败"}
          ]
        }
        """#)
        let messages = KimiTranscriptMapper.messages(from: [turn])
        #expect(messages.count == 3)

        let okAuto = messages[0]
        #expect(okAuto.role == "system")
        #expect(okAuto.kindHint == "compaction")
        #expect(!okAuto.isFailed)
        #expect(okAuto.severity != "error")
        #expect(okAuto.text.contains("自动"))
        #expect(okAuto.text.contains("120000"))
        #expect(okAuto.text.contains("18000"))
        #expect(okAuto.text.contains("→"))
        #expect(okAuto.summaryMarkdown == "## 摘要内容\n保留了关键决策")

        let okManual = messages[1]
        #expect(okManual.text.contains("手动"))
        #expect(!okManual.isFailed)

        let fail = messages[2]
        #expect(fail.kindHint == "compaction")
        #expect(fail.isFailed)
        #expect(fail.severity == "error")
        #expect(fail.text.contains("上下文压缩失败"))
        #expect(fail.text.contains("模型上下文不足导致压缩失败"))
        #expect(fail.summaryMarkdown == nil)
    }

    @Test("fork_boundary 文案与来源")
    func forkBoundary() throws {
        let turn = try decodeTurn(#"""
        {
          "turn_id":"fb","ordinal":5,"kind":"system","status":"ended",
          "items":[
            {"type":"system","item_id":"fb1","kind":"fork_boundary","source":"btw"},
            {"type":"system","item_id":"fb2","kind":"fork_boundary","source":"fork"}
          ]
        }
        """#)
        let messages = KimiTranscriptMapper.messages(from: [turn])
        #expect(messages.count == 2)
        #expect(messages[0].kindHint == "fork_boundary")
        #expect(messages[0].role == "system")
        #expect(messages[0].text == "旁路对话起点")
        #expect(messages[1].kindHint == "fork_boundary")
        #expect(messages[1].text == "分叉对话起点")
    }

    @Test("notification 富卡字段：progressTitle/body/severity/preview/file 提示/answer/source 徽章")
    func notificationCard() throws {
        let turn = try decodeTurn(#"""
        {
          "turn_id":"nt","ordinal":0,"kind":"agent","status":"ended",
          "items":[{
            "type":"notification","item_id":"ntf-1","notification_id":"n-uuid",
            "title":"后台任务已完成","body":"编译通过，耗时 12 秒","severity":"warning",
            "notification_type":"task_completed",
            "source":{"kind":"task","id":"task-42"},
            "output":{"file":"/tmp/kimi/task-42.log","preview":"[1/3] Compiling FeralKit\nBuild complete!","bytes":8192,"truncated":true},
            "answer":{"answers":{"approve":"yes"},"note":"用户已确认"}
          }]
        }
        """#)
        let msg = try #require(KimiTranscriptMapper.messages(from: [turn]).first)
        #expect(msg.role == "system")
        #expect(msg.kindHint == "notification")
        #expect(msg.progressTitle == "后台任务已完成")
        #expect(msg.text == "编译通过，耗时 12 秒")
        #expect(msg.severity == "warning")
        #expect(msg.previewText == "[1/3] Compiling FeralKit\nBuild complete!")
        #expect(msg.summaryMarkdown?.contains("/tmp/kimi/task-42.log") == true || msg.text.contains("/tmp/kimi/task-42.log"))
        #expect(msg.answerText?.contains("yes") == true)
        #expect(msg.answerText?.contains("用户已确认") == true || msg.summaryMarkdown?.contains("用户已确认") == true)
        #expect(!msg.badges.isEmpty)
        #expect(msg.id == "ntf-1")
    }

    @Test("NotifyUser 生成 notify_user 进展卡且不显示英文回执、不重复进普通工具列表")
    func notifyUserProgressCards() {
        let turn = KimiTurn(
            turnId: "nu", ordinal: 0, status: "running",
            items: [
                KimiItem(type: "assistant_message", itemId: "a-nu", stepIndex: 0, text: "我先汇报一下进度"),
                KimiItem(
                    type: "tool_call", itemId: "nu-tool", stepIndex: 0, name: "NotifyUser",
                    outcome: "completed", status: "ended",
                    input: .object(["title": .string("进度更新"), "message": .string("数据库迁移已完成")]),
                    output: "Update shown to the user."
                ),
                KimiItem(type: "tool_call", itemId: "bash-1", stepIndex: 0, name: "Bash", status: "ended", input: .object(["command": .string("ls")])),
            ]
        )
        let messages = KimiTranscriptMapper.messages(from: [turn])
        for m in messages {
            #expect(!m.text.contains("Update shown to the user."))
            #expect(!m.toolCalls.contains { $0.name == "NotifyUser" && $0.outputText == "Update shown to the user." })
        }
        let cards = messages.filter { $0.kindHint == "notify_user" }
        #expect(cards.count == 1)
        #expect(cards.first?.role == "assistant")
        #expect(cards.first?.progressTitle == "进度更新")
        #expect(cards.first?.text == "数据库迁移已完成")
        #expect(messages.flatMap(\.toolCalls).contains { $0.name == "Bash" })
        #expect(Set(messages.map(\.id)).count == messages.count)

        let onlyNotify = KimiTurn(
            turnId: "nu-only", ordinal: 1, status: "ended",
            items: [
                KimiItem(
                    type: "tool_call", itemId: "nu-only-tool", stepIndex: 0, name: "NotifyUser",
                    status: "ended",
                    input: .object(["title": .string("完成"), "message": .string("全部搞定")]),
                    output: "Update shown to the user."
                ),
            ]
        )
        let onlyMsgs = KimiTranscriptMapper.messages(from: [onlyNotify])
        #expect(onlyMsgs.count == 1)
        #expect(onlyMsgs.first?.kindHint == "notify_user")
        #expect(onlyMsgs.first?.text == "全部搞定")
    }

    @Test("消息 id 全局唯一且 assistant id 不随流式临时 itemId 切换而变")
    func stableAndUniqueIDs() {
        let turnStreaming = KimiTurn(
            turnId: "t-stable", ordinal: 2, status: "running",
            items: [
                KimiItem(type: "assistant_message", itemId: "0:0", stepIndex: 0, text: "流式内容"),
                KimiItem(type: "assistant_message", itemId: nil, stepIndex: 1, text: "无 id 块"),
            ]
        )
        let turnPersisted = KimiTurn(
            turnId: "t-stable", ordinal: 2, status: "ended",
            items: [
                KimiItem(type: "assistant_message", itemId: "persist-uuid-1", stepIndex: 0, text: "流式内容"),
                KimiItem(type: "assistant_message", itemId: "persist-uuid-2", stepIndex: 1, text: "无 id 块"),
            ]
        )
        let ids1 = KimiTranscriptMapper.messages(from: [turnStreaming]).map(\.id)
        let ids2 = KimiTranscriptMapper.messages(from: [turnPersisted]).map(\.id)
        #expect(ids1 == ids2)
        #expect(ids1.count == 2)

        // 同一 turn 内重复 item_id 或 nil item_id 仍保证全局唯一
        let weird = KimiTurn(
            turnId: "t-weird", ordinal: 3, status: "ended",
            items: [
                KimiItem(type: "notification", itemId: "dup", title: "A", body: "1"),
                KimiItem(type: "notification", itemId: "dup", title: "B", body: "2"),
                KimiItem(type: "system", itemId: nil, kind: "other", text: "sys1"),
                KimiItem(type: "system", itemId: nil, kind: "other", text: "sys2"),
            ]
        )
        let ids = KimiTranscriptMapper.messages(from: [weird]).map(\.id)
        #expect(Set(ids).count == ids.count)
    }
}
