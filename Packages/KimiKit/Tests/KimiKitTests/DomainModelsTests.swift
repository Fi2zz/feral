import Foundation
import Testing
@testable import KimiKit

@Suite("KimiKit 领域与 Wire 模型")
struct DomainModelsTests {
    @Test("KimiSession 2.11 完整字段、cwd 优先 directory、activity 状态派生")
    func sessionFullAndDerived() throws {
        let json = #"""
        {
          "id": "s-1", "workspace_id": "wd_1", "workspace_root": "/repo",
          "cwd": "/repo/.worktrees/feature-x", "title": "修复登录",
          "created_at": "2026-12-23T08:00:00Z", "updated_at": "2026-12-23T08:01:02.345Z",
          "activity": "background", "pending_interaction": "approval", "last_turn_outcome": "completed",
          "archived": false, "archived_at": "2026-12-24T00:00:00Z", "last_prompt": "跑一下测试",
          "git": {"branch": "feat/x", "pull_request": {"number": 42, "state": "open", "url": "https://github.com/a/b/pull/42"}},
          "client_kind": "cli/rc", "visibility": ["cli", "desktop"]
        }
        """#
        let s = try JSONDecoder().decode(KimiSession.self, from: Data(json.utf8))
        #expect(s.id == "s-1")
        #expect(s.workspaceId == "wd_1")
        #expect(s.workspaceRoot == "/repo")
        #expect(s.cwd == "/repo/.worktrees/feature-x")
        #expect(s.directory == "/repo/.worktrees/feature-x")
        #expect(s.title == "修复登录")
        #expect(s.createdAt == KimiDate.parse("2026-12-23T08:00:00Z"))
        #expect(s.updatedAt == KimiDate.parse("2026-12-23T08:01:02.345Z"))
        #expect(s.isBusy)
        #expect(!s.isMainTurnActive)
        #expect(s.pendingInteraction == "approval")
        #expect(s.lastTurnOutcome == "completed")
        #expect(s.archived == false)
        #expect(s.archivedAt == KimiDate.parse("2026-12-24T00:00:00Z"))
        #expect(s.lastPrompt == "跑一下测试")
        #expect(s.git?.branch == "feat/x")
        #expect(s.git?.pullRequest?.number == 42)
        #expect(s.git?.pullRequest?.state == "open")
        #expect(s.git?.pullRequest?.url == "https://github.com/a/b/pull/42")
        #expect(s.clientKind == "cli/rc")
        #expect(s.visibility == ["cli", "desktop"])

        let turnSession = KimiSession(id: "s2", activity: "turn")
        #expect(turnSession.isBusy)
        #expect(turnSession.isMainTurnActive)

        let idle = KimiSession(id: "s3", activity: "idle")
        #expect(!idle.isBusy)
        #expect(!idle.isMainTurnActive)

        #expect(KimiSession(id: "s", workspaceRoot: "/root", cwd: "").directory == "/root")
        #expect(KimiSession(id: "s", workspaceRoot: "/root", cwd: nil).directory == "/root")
        #expect(KimiSession(id: "s", workspaceRoot: "/root", cwd: "  ").directory == "/root")
        #expect(KimiSession(id: "s").directory == "")
    }

    @Test("KimiSession 2.7 精简字段/坏日期/非字符串 cwd 不抛错")
    func sessionLegacyTolerant() throws {
        let json = Data(#"{"id":"old-1","workspace_id":"w","cwd":123,"created_at":"broken","title":null}"#.utf8)
        let s = try JSONDecoder().decode(KimiSession.self, from: json)
        #expect(s.id == "old-1")
        #expect(s.title == "")
        #expect(s.createdAt == nil)
        #expect(s.updatedAt == nil)
        #expect(s.directory == "")
        #expect(s.workspaceRoot == nil)
        #expect(s.worktree == nil)
    }

    @Test("Worktree 嵌套状态、setup 步骤/失败与 held_prompt 解码")
    func worktreeDecoding() throws {
        let json = #"""
        {
          "path": "/wt/x", "branch": "kimi/1223-abcd", "missing": false, "branch_missing": true,
          "setup": {
            "status": "failed", "purpose": "create",
            "steps": [{"kind": "fetch", "state": "failed", "ref": "origin/main", "command": "git fetch", "output": "boom"}],
            "failure": {"kind": "conflict", "conflict_files": ["a.swift"], "remote_ref": "origin/main", "timeout_seconds": 60}
          },
          "held_prompt": {
            "prompt_id": "p-held", "kind": "skill", "created_at": "2026-12-23T09:00:00Z",
            "skills": [{"name": "tdd", "args": "x"}],
            "failure": {"code": 40943, "msg": "held failed"}
          }
        }
        """#
        let w = try JSONDecoder().decode(KimiWorktreeState.self, from: Data(json.utf8))
        #expect(w.path == "/wt/x")
        #expect(w.branch == "kimi/1223-abcd")
        #expect(w.missing == false)
        #expect(w.branchMissing == true)
        #expect(w.setup?.status == "failed")
        #expect(w.setup?.purpose == "create")
        #expect(w.setup?.steps?.first?.kind == "fetch")
        #expect(w.setup?.steps?.first?.state == "failed")
        #expect(w.setup?.steps?.first?.ref == "origin/main")
        #expect(w.setup?.steps?.first?.command == "git fetch")
        #expect(w.setup?.steps?.first?.output == "boom")
        #expect(w.setup?.failure?.kind == "conflict")
        #expect(w.setup?.failure?.conflictFiles == ["a.swift"])
        #expect(w.setup?.failure?.remoteRef == "origin/main")
        #expect(w.setup?.failure?.timeoutSeconds == 60)
        #expect(w.heldPrompt?.promptId == "p-held")
        #expect(w.heldPrompt?.kind == "skill")
        #expect(w.heldPrompt?.failure?.code == 40943)
        #expect(w.heldPrompt?.failure?.msg == "held failed")
        #expect(w.heldPrompt?.skills?.first?.name == "tdd")
    }

    @Test("KimiErrorInfo code 兼容 Int 与 String，KimiRetryState 展平嵌套 error")
    func errorInfoAndRetry() throws {
        let intCode = try JSONDecoder().decode(KimiErrorInfo.self, from: Data(#"{"code":429,"message":"rate","status_code":429}"#.utf8))
        #expect(intCode.code == 429)
        #expect(intCode.statusCode == 429)

        let strCode = try JSONDecoder().decode(KimiErrorInfo.self, from: Data(#"{"code":"429","message":"rate"}"#.utf8))
        #expect(strCode.code == 429)

        let nonNumeric = try JSONDecoder().decode(
            KimiErrorInfo.self,
            from: Data(#"{"code":"provider.rate_limit","status_code":"503","provider_error_code":12345}"#.utf8)
        )
        #expect(nonNumeric.code == nil)
        #expect(nonNumeric.message == "")
        #expect(nonNumeric.statusCode == 503)
        #expect(nonNumeric.providerErrorCode == "12345")

        let emptyMsg = try JSONDecoder().decode(KimiErrorInfo.self, from: Data("{}".utf8))
        #expect(emptyMsg.message == "")

        let retryJSON = #"""
        {"attempt":2,"next_attempt":3,"max_attempts":5,"delay_ms":1500,
         "error":{"name":"RateLimitError","message":"429 too many requests","status_code":429}}
        """#
        let retry = try JSONDecoder().decode(KimiRetryState.self, from: Data(retryJSON.utf8))
        #expect(retry.attempt == 2)
        #expect(retry.nextAttempt == 3)
        #expect(retry.maxAttempts == 5)
        #expect(retry.delayMs == 1500)
        #expect(retry.errorMessage == "429 too many requests")
        #expect(retry.errorName == "RateLimitError")
        #expect(retry.errorStatus == 429)
        let roundTrip = try JSONDecoder().decode(KimiRetryState.self, from: JSONEncoder().encode(retry))
        #expect(roundTrip == retry)
    }

    @Test("KimiTokenUsage Int/Double/缺省 0、totalInput 与 cacheHitRatio")
    func tokenUsage() throws {
        let u = try JSONDecoder().decode(
            KimiTokenUsage.self,
            from: Data(#"{"input_other":20,"output":10.5,"input_cache_read":80}"#.utf8)
        )
        #expect(u.inputOther == 20)
        #expect(u.output == 10.5)
        #expect(u.inputCacheRead == 80)
        #expect(u.inputCacheCreation == 0)
        #expect(u.totalInput == 100)
        #expect(u.cacheHitRatio == 0.8)

        let empty = KimiTokenUsage()
        #expect(empty.totalInput == 0)
        #expect(empty.cacheHitRatio == nil)
    }

    @Test("KimiTurn 2.11 完整 header 与 2.7 缺省默认")
    func turnDecodingAndDefaults() throws {
        let full = #"""
        {
          "turn_id": "turn-9", "ordinal": 3, "turn_number": 7, "kind": "agent", "status": "ended",
          "outcome": "failed", "end_reason": "error", "continuation": "none",
          "error": {"code": "40111", "message": "token missing"},
          "retry": {"attempt": 1, "next_attempt": 2, "max_attempts": 3, "delay_ms": 500},
          "usage": {"input_other": 10, "output": 5, "input_cache_read": 2, "input_cache_creation": 1},
          "prompt_ids": ["p1"], "started_at": "2026-12-23T10:00:00Z", "ended_at": "2026-12-23T10:00:05Z",
          "duration_ms": 5000.5, "steps": [{"index": 1, "status": "ended", "outcome": "failed"}]
        }
        """#
        let t = try JSONDecoder().decode(KimiTurn.self, from: Data(full.utf8))
        #expect(t.turnId == "turn-9")
        #expect(t.ordinal == 3)
        #expect(t.turnNumber == 7)
        #expect(t.kind == "agent")
        #expect(t.status == "ended")
        #expect(t.outcome == "failed")
        #expect(t.endReason == "error")
        #expect(t.continuation == "none")
        #expect(t.error?.code == 40111)
        #expect(t.retry?.delayMs == 500)
        #expect(t.usage?.totalInput == 13)
        #expect(t.promptIds == ["p1"])
        #expect(t.durationMs == 5000.5)
        #expect(t.steps.first?.status == "ended")
        #expect(t.items.isEmpty)

        let minimal = try JSONDecoder().decode(KimiTurn.self, from: Data(#"{"turn_id":"t-min","ordinal":0}"#.utf8))
        #expect(minimal.kind == "agent")
        #expect(minimal.status == "running")
        #expect(minimal.turnNumber == nil)
        #expect(minimal.steps.isEmpty)
        #expect(minimal.items.isEmpty)

        let roundTrip = try JSONDecoder().decode(KimiTurn.self, from: JSONEncoder().encode(t))
        #expect(roundTrip == t)
    }

    @Test("KimiInteraction approval/question 请求与子代理 scopedSessionKey")
    func interactionDecoding() throws {
        let approvalJSON = #"""
        {
          "interaction_id": "ia-1", "session_id": "root-s", "agent_id": "child-9", "tool_call_id": "tc-1",
          "kind": "approval", "status": "pending", "created_at": "2026-12-23T11:00:00Z",
          "request": {
            "tool_name": "ExitPlanMode", "action": "执行计划",
            "tool_input_display": {"kind": "plan_review", "plan": "# P"},
            "approval_detail": {"outcome": "escalated", "risk": "high", "reason": "涉及删除"},
            "expires_at": "2026-12-23T11:05:00Z"
          }
        }
        """#
        let approval = try JSONDecoder().decode(KimiInteraction.self, from: Data(approvalJSON.utf8))
        #expect(approval.interactionId == "ia-1")
        #expect(approval.sessionId == "root-s")
        #expect(approval.agentId == "child-9")
        #expect(approval.toolCallId == "tc-1")
        #expect(approval.kind == "approval")
        #expect(approval.status == "pending")
        #expect(approval.isPending)
        #expect(approval.scopedSessionKey == "root-s::child-9")
        #expect(approval.request?.toolName == "ExitPlanMode")
        #expect(approval.request?.action == "执行计划")
        #expect(approval.request?.toolInputDisplay?.kind == "plan_review")
        #expect(approval.request?.approvalDetail?.outcome == "escalated")
        #expect(approval.request?.approvalDetail?.risk == "high")
        #expect(approval.request?.approvalDetail?.reason == "涉及删除")
        #expect(approval.request?.expiresAt == KimiDate.parse("2026-12-23T11:05:00Z"))
        #expect(approval.request?.questions.isEmpty == true)

        #expect(KimiInteraction(sessionId: "root-s", agentId: "main").scopedSessionKey == "root-s")
        #expect(KimiInteraction(sessionId: "root-s", agentId: nil).scopedSessionKey == "root-s")

        let questionJSON = #"""
        {
          "interaction_id": "ia-2", "session_id": "root-s", "kind": "question", "status": "ended",
          "outcome": "answered", "ended_at": "2026-12-23T11:03:00.500Z",
          "request": {
            "questions": [{
              "id": "q1", "question": "选哪个?", "header": "选择", "body": "说明",
              "options": [{"id":"o1","label":"A","description":"详细A"},{"id":"o2","label":"B"}],
              "multi_select": true, "allow_other": true, "other_label": "自定义", "other_description": "输入其它"
            }]
          }
        }
        """#
        let question = try JSONDecoder().decode(KimiInteraction.self, from: Data(questionJSON.utf8))
        #expect(question.status == "ended")
        #expect(!question.isPending)
        #expect(question.outcome == "answered")
        #expect(question.endedAt == KimiDate.parse("2026-12-23T11:03:00.500Z"))
        #expect(question.scopedSessionKey == "root-s")
        let q = try #require(question.request?.questions.first)
        #expect(q.id == "q1")
        #expect(q.question == "选哪个?")
        #expect(q.header == "选择")
        #expect(q.body == "说明")
        #expect(q.options.count == 2)
        #expect(q.options[0].description == "详细A")
        #expect(q.options[1].description == nil)
        #expect(q.multiSelect == true)
        #expect(q.allowOther == true)
        #expect(q.otherLabel == "自定义")
        #expect(q.otherDescription == "输入其它")

        let noRequest = try JSONDecoder().decode(
            KimiInteraction.self,
            from: Data(#"{"interaction_id":"x","session_id":"s","kind":"approval"}"#.utf8)
        )
        #expect(noRequest.request == nil)
    }

    @Test("KimiModel 字段与 thinkingSegments / defaultThinkingSegment 规则（§9.3）")
    func modelThinkingSegments() throws {
        func model(caps: [String]?, efforts: [String]? = nil, defaultEffort: String? = nil) -> KimiModel {
            KimiModel(
                provider: "managed:kimi-code",
                model: "kimi-code/k3",
                displayName: "K3",
                maxContextSize: 262144,
                capabilities: caps,
                supportEfforts: efforts,
                defaultEffort: defaultEffort
            )
        }

        let always = model(caps: ["always_thinking"], efforts: ["low", "medium", "high"])
        #expect(always.thinkingSegments == ["low", "medium", "high"])
        #expect(!always.thinkingSegments.contains("off"))
        #expect(always.defaultThinkingSegment == "medium")

        let alwaysAndThinking = model(caps: ["thinking", "always_thinking"], efforts: ["low", "high"])
        #expect(!alwaysAndThinking.thinkingSegments.contains("off"))

        let thinking = model(caps: ["thinking"], efforts: ["low", "medium", "high", "max"])
        #expect(thinking.thinkingSegments == ["off", "low", "medium", "high", "max"])
        #expect(thinking.defaultThinkingSegment == "high") // supportEfforts[4/2]

        let withDefault = model(caps: ["thinking"], efforts: ["low", "high"], defaultEffort: "high")
        #expect(withDefault.defaultThinkingSegment == "high")

        let thinkingNoEfforts = model(caps: ["thinking"])
        #expect(thinkingNoEfforts.thinkingSegments == ["off"])
        #expect(thinkingNoEfforts.defaultThinkingSegment == "off")

        let plain = model(caps: ["image_in"], efforts: ["low", "high"])
        #expect(plain.thinkingSegments.isEmpty)
        #expect(!plain.supportsEffortSwitching)
        #expect(plain.supportsEffortSwitching == false)
        #expect(model(caps: nil).thinkingSegments.isEmpty)

        let decoded = try JSONDecoder().decode(
            KimiModel.self,
            from: Data(#"{"provider":"kimi-code","model":"kimi-code/k3","display_name":"K3","max_context_size":262144,"capabilities":["thinking"],"support_efforts":["low","high"],"default_effort":"low"}"#.utf8)
        )
        #expect(decoded.provider == "kimi-code")
        #expect(decoded.model == "kimi-code/k3")
        #expect(decoded.displayName == "K3")
        #expect(decoded.maxContextSize == 262144)
        #expect(decoded.supportEfforts == ["low", "high"])
        #expect(decoded.defaultEffort == "low")
        #expect(decoded.thinkingSegments == ["off", "low", "high"])
        #expect(decoded.defaultThinkingSegment == "low")
        #expect(decoded.supportsEffortSwitching)
    }

    @Test("KimiAgentState 与 pending_compaction 解码")
    func agentStateDecoding() throws {
        let json = #"""
        {
          "status": "running", "compacting": true, "compacting_started_at": "2026-12-23T12:00:00Z",
          "pending_compaction": {"prompt_id": "p-c", "instruction": "总结"},
          "model": "m1", "missing_model": "missing-m", "thinking": "high",
          "permission_mode": "yolo", "plan_mode": true, "swarm_mode": false, "tower_mode": false,
          "profile_revision": 1780000000001
        }
        """#
        let s = try JSONDecoder().decode(KimiAgentState.self, from: Data(json.utf8))
        #expect(s.status == "running")
        #expect(s.compacting == true)
        #expect(s.compactingStartedAt == KimiDate.parse("2026-12-23T12:00:00Z"))
        #expect(s.pendingCompaction?.promptId == "p-c")
        #expect(s.pendingCompaction?.instruction == "总结")
        #expect(s.model == "m1")
        #expect(s.missingModel == "missing-m")
        #expect(s.thinking == "high")
        #expect(s.permissionMode == "yolo")
        #expect(s.planMode == true)
        #expect(s.swarmMode == false)
        #expect(s.towerMode == false)
        #expect(s.profileRevision == 1780000000001)

        let minimal = try JSONDecoder().decode(KimiAgentState.self, from: Data("{}".utf8))
        #expect(minimal.status == nil)
        #expect(minimal.planMode == nil)
    }

    @Test("KimiTask 外层 agent_id 存 ownerAgentId，与 childAgentId 区分")
    func taskDecoding() throws {
        let json = #"""
        {
          "type": "task", "task_id": "task-7", "kind": "subagent", "status": "running",
          "session_id": "sess-1", "agent_id": "parent-agent", "child_agent_id": "child-agent",
          "parent_tool_call_id": "tc-9", "swarm_index": 2, "phase": "working", "detached": false,
          "description": "调研", "command": null, "started_at": "2026-12-23T13:00:00Z",
          "model": "k3", "thinking": "high", "error": "some err"
        }
        """#
        let t = try JSONDecoder().decode(KimiTask.self, from: Data(json.utf8))
        #expect(t.taskId == "task-7")
        #expect(t.kind == "subagent")
        #expect(t.status == "running")
        #expect(t.sessionId == "sess-1")
        #expect(t.ownerAgentId == "parent-agent")
        #expect(t.childAgentId == "child-agent")
        #expect(t.effectiveAgentID == "parent-agent")
        #expect(t.parentToolCallId == "tc-9")
        #expect(t.swarmIndex == 2)
        #expect(t.phase == "working")
        #expect(t.detached == false)
        #expect(t.description == "调研")
        #expect(t.startedAt == KimiDate.parse("2026-12-23T13:00:00Z"))
        #expect(t.model == "k3")
        #expect(t.thinking == "high")
        #expect(t.errorText == "some err")

        let noOwner = KimiTask(taskId: "x")
        #expect(noOwner.effectiveAgentID == "main")

        let listItem = try JSONDecoder().decode(
            KimiTask.self,
            from: Data(#"{"task_id":"task-8","kind":"shell","status":"ended","outcome":"completed","detached":true,"result_summary":"done","state_reason":"ok","ended_at":"2026-12-23T13:05:00Z"}"#.utf8)
        )
        #expect(listItem.outcome == "completed")
        #expect(listItem.resultSummary == "done")
        #expect(listItem.stateReason == "ok")
        #expect(listItem.endedAt == KimiDate.parse("2026-12-23T13:05:00Z"))

        let roundTrip = try JSONDecoder().decode(KimiTask.self, from: JSONEncoder().encode(t))
        #expect(roundTrip == t)
    }

    @Test("KimiGoal 字段与中文 statusText")
    func goalModel() throws {
        let json = #"{"objective":"写完 K1","status":"active","completion_criterion":"全绿","turns_used":3,"tokens_used":12000,"wall_clock_ms":65000}"#
        let g = try JSONDecoder().decode(KimiGoal.self, from: Data(json.utf8))
        #expect(g.objective == "写完 K1")
        #expect(g.status == "active")
        #expect(g.completionCriterion == "全绿")
        #expect(g.turnsUsed == 3)
        #expect(g.tokensUsed == 12000)
        #expect(g.wallClockMs == 65000)
        #expect(g.statusText == "进行中")

        #expect(KimiGoal(objective: "o", status: "paused").statusText == "已暂停")
        #expect(KimiGoal(objective: "o", status: "blocked").statusText == "已阻塞")
        #expect(KimiGoal(objective: "o", status: "complete").statusText == "已完成")
        #expect(KimiGoal().turnsUsed == 0)
    }

    @Test("KimiQueueItem content 文本提取与 skills")
    func queueItemText() throws {
        let json = #"""
        {
          "prompt_id": "p-q1", "user_message_id": "um-1",
          "content": [{"type":"text","text":"你好"},{"type":"image","source":{"kind":"file","file_id":"f1"}},{"type":"text","text":"世界"}],
          "skills": [{"name":"tdd","args":"a"}], "created_at": "2026-12-23T14:00:00Z"
        }
        """#
        let q = try JSONDecoder().decode(KimiQueueItem.self, from: Data(json.utf8))
        #expect(q.promptId == "p-q1")
        #expect(q.userMessageId == "um-1")
        #expect(q.content?.count == 3)
        #expect(q.text == "你好世界")
        #expect(q.skills?.first?.name == "tdd")
        #expect(q.createdAt == KimiDate.parse("2026-12-23T14:00:00Z"))

        let onlyImage = try JSONDecoder().decode(
            KimiQueueItem.self,
            from: Data(#"{"prompt_id":"p2","content":[{"type":"image"}]}"#.utf8)
        )
        #expect(onlyImage.text == nil)

        let noContent = try JSONDecoder().decode(KimiQueueItem.self, from: Data(#"{"prompt_id":"p3"}"#.utf8))
        #expect(noContent.content == nil)
        #expect(noContent.text == nil)
    }

    @Test("KimiSkill isUserActivatableForWeb 过滤规则")
    func skillActivationFilter() throws {
        let decoded = try JSONDecoder().decode(
            KimiSkill.self,
            from: Data(#"{"name":"tdd","description":"测试驱动","path":"/s/tdd","source":"project","workspace_dir":"/w","disable_model_invocation":true,"scopes":["web"]}"#.utf8)
        )
        #expect(decoded.name == "tdd")
        #expect(decoded.description == "测试驱动")
        #expect(decoded.source == "project")
        #expect(decoded.workspaceDir == "/w")
        #expect(decoded.disableModelInvocation == true)
        #expect(decoded.isUserActivatableForWeb)

        #expect(KimiSkill(name: "a", description: "", path: "", source: "user").isUserActivatableForWeb)
        #expect(KimiSkill(name: "a", description: "", path: "", source: "user", scopes: ["tui", "web"]).isUserActivatableForWeb)
        #expect(!KimiSkill(name: "a", description: "", path: "", source: "user", scopes: ["tui"]).isUserActivatableForWeb)
        #expect(KimiSkill(name: "a", description: "", path: "", source: "user", type: "flow").isUserActivatableForWeb)
        #expect(KimiSkill(name: "a", description: "", path: "", source: "user", type: "inline").isUserActivatableForWeb)
        #expect(!KimiSkill(name: "a", description: "", path: "", source: "user", type: "reference").isUserActivatableForWeb)
        #expect(!KimiSkill(name: "a", description: "", path: "", source: "user", type: "reference", scopes: ["web"]).isUserActivatableForWeb)
    }

    @Test("主要复合模型 Codable 往返相等且蛇形键稳定")
    func compositeModelRoundTrips() throws {
        let session = KimiSession(
            id: "s-rt", workspaceId: "w1", workspaceRoot: "/root", cwd: "/root/sub", title: "标题",
            createdAt: KimiDate.parse("2026-12-23T08:00:00.123Z"),
            updatedAt: KimiDate.parse("2026-12-23T08:10:00.456Z"),
            activity: "turn", lastPrompt: "hi",
            git: KimiSessionGit(branch: "main", pullRequest: KimiPullRequest(number: 3, state: "open", url: "https://u")),
            worktree: KimiWorktreeState(path: "/root/sub", branch: "b", missing: false),
            clientKind: "cli/rc", visibility: ["cli"]
        )
        let sessionData = try JSONEncoder().encode(session)
        let sessionObject = try #require(try JSONSerialization.jsonObject(with: sessionData) as? [String: Any])
        #expect(sessionObject["workspace_root"] as? String == "/root")
        #expect(sessionObject["workspaceRoot"] == nil)
        #expect(try JSONDecoder().decode(KimiSession.self, from: sessionData) == session)

        let interaction = KimiInteraction(
            interactionId: "i-rt", sessionId: "s-rt", agentId: "child", toolCallId: "tc",
            kind: "question", status: "pending",
            request: KimiInteractionRequest(questions: [
                KimiQuestion(id: "q", question: "Q?", options: [KimiQuestionOption(id: "a", label: "A")], allowOther: true)
            ])
        )
        #expect(try JSONDecoder().decode(KimiInteraction.self, from: JSONEncoder().encode(interaction)) == interaction)

        let goalDisplay = KimiToolDisplay(kind: "goal_start", objective: "O", completionCriterion: "C", mode: "yolo")
        let displayData = try JSONEncoder().encode(goalDisplay)
        let displayObject = try #require(try JSONSerialization.jsonObject(with: displayData) as? [String: Any])
        #expect(displayObject["completionCriterion"] as? String == "C")
        #expect(try JSONDecoder().decode(KimiToolDisplay.self, from: displayData) == goalDisplay)
    }
}
