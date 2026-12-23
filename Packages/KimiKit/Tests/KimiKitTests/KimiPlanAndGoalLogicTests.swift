import Foundation
import Testing
@testable import KimiKit

private func expectDictEqual(_ actual: [String: Any], _ expected: [String: Any]) {
    #expect(JSONSerialization.isValidJSONObject(actual))
    #expect(NSDictionary(dictionary: actual).isEqual(NSDictionary(dictionary: expected)))
}

@Suite("KimiPlanReview 与 KimiPlanAction")
struct KimiPlanReviewTests {
    @Test("Plan 五种动作 body 精确且无 scope 键")
    func planActionBodies() throws {
        let all: [KimiPlanAction] = [
            .approve,
            .approveOption("方案 A"),
            .revise("补充测试"),
            .revise("  \n"),
            .rejectAndExit,
            .dismiss,
        ]
        for action in all {
            let body = action.bodyObject()
            #expect(body["kind"] as? String == "approval")
            #expect(body["scope"] == nil, "\(action) 绝不能带 scope")
            #expect(JSONSerialization.isValidJSONObject(body))
            let data = try JSONSerialization.data(withJSONObject: body)
            let roundTrip = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
            #expect(NSDictionary(dictionary: roundTrip).isEqual(NSDictionary(dictionary: body)))
            if let dataProp = action.bodyData {
                #expect(!dataProp.isEmpty)
            }
        }

        expectDictEqual(KimiPlanAction.approve.bodyObject(), ["kind": "approval", "decision": "approved"])
        expectDictEqual(KimiPlanAction.approveOption("方案 A").bodyObject(), [
            "kind": "approval", "decision": "approved", "selected_label": "方案 A",
        ])
        expectDictEqual(KimiPlanAction.revise("  补充测试  ").bodyObject(), [
            "kind": "approval", "decision": "rejected", "selected_label": "Revise", "feedback": "补充测试",
        ])
        expectDictEqual(KimiPlanAction.revise("   ").bodyObject(), [
            "kind": "approval", "decision": "rejected", "selected_label": "Revise",
        ])
        expectDictEqual(KimiPlanAction.rejectAndExit.bodyObject(), [
            "kind": "approval", "decision": "rejected", "selected_label": "Reject and Exit",
        ])
        expectDictEqual(KimiPlanAction.dismiss.bodyObject(), ["kind": "approval", "decision": "cancelled"])

        #expect(KimiPlanAction.approve == .approve)
        #expect(KimiPlanAction.approveOption("A") != KimiPlanAction.approveOption("B"))
        expectDictEqual(KimiPlanAction.approve.body, KimiPlanAction.approve.bodyObject())
    }

    @Test("isPlanReview 与 options 提取")
    func planDetectionAndOptions() {
        #expect(KimiPlanReview.isPlanReview(toolName: "ExitPlanMode", display: nil))
        #expect(KimiPlanReview.isPlanReview(toolName: "ExitPlanMode", display: KimiToolDisplay(kind: "generic")))
        #expect(KimiPlanReview.isPlanReview(toolName: "Other", display: KimiToolDisplay(kind: "plan_review")))
        #expect(!KimiPlanReview.isPlanReview(toolName: "Bash", display: nil))
        #expect(!KimiPlanReview.isPlanReview(toolName: nil, display: KimiToolDisplay(kind: "command")))
        #expect(!KimiPlanReview.isPlanReview(toolName: nil, display: nil))

        let opts = [KimiPlanOption(label: "A", description: "方案A"), KimiPlanOption(label: "B", description: nil)]
        let display = KimiToolDisplay(kind: "plan_review", plan: "p", options: opts)
        #expect(KimiPlanReview.options(from: display) == opts)
        #expect(KimiPlanReview.options(from: nil) == [])
        #expect(KimiPlanReview.options(from: KimiToolDisplay(kind: "plan_review")) == [])
    }
}

@Suite("KimiGoalLogic Goal 配置与错误文案")
struct KimiGoalLogicTests {
    @Test("createProfileBody / editProfileBody / controlProfileBody 精确字段")
    func profileBodies() throws {
        expectDictEqual(try KimiGoalLogic.createProfileBody(objective: "  实现登录闭环  "), [
            "agent_config": [
                "goal_objective": "实现登录闭环",
                "plan_mode": false,
                "tower_mode": false,
            ],
        ])
        expectDictEqual(try KimiGoalLogic.editProfileBody(objective: "新目标"), [
            "agent_config": [
                "goal_objective": "新目标",
                "goal_control": "edit",
                "plan_mode": false,
                "tower_mode": false,
            ],
        ])
        expectDictEqual(KimiGoalLogic.controlProfileBody("pause"), [
            "agent_config": ["goal_control": "pause"],
        ])
        expectDictEqual(KimiGoalLogic.controlProfileBody("cancel"), [
            "agent_config": ["goal_control": "cancel"],
        ])
        expectDictEqual(KimiGoalLogic.controlProfileBody("resume"), [
            "agent_config": ["goal_control": "resume", "tower_mode": false],
        ])
    }

    @Test("objective 为空或超 4000 字抛带官方文案的 KimiError")
    func objectiveValidation() throws {
        for bad in ["", "   \n "] {
            let err = try #require(throws: KimiError.self) {
                _ = try KimiGoalLogic.createProfileBody(objective: bad)
            }
            #expect(err.code == 40917)
            #expect(err.message == "目标描述不能为空。")
            let editErr = try #require(throws: KimiError.self) {
                _ = try KimiGoalLogic.editProfileBody(objective: bad)
            }
            #expect(editErr.code == 40917)
        }

        let tooLong = String(repeating: "目", count: 4001)
        let longErr = try #require(throws: KimiError.self) {
            _ = try KimiGoalLogic.createProfileBody(objective: tooLong)
        }
        #expect(longErr.code == 40918)
        #expect(longErr.message == "目标描述太长了，请精简后重试。")

        let exact4000 = String(repeating: "目", count: 4000)
        let okBody = try KimiGoalLogic.createProfileBody(objective: exact4000)
        let agentConfig = try #require(okBody["agent_config"] as? [String: Any])
        #expect(agentConfig["goal_objective"] as? String == exact4000)
    }

    @Test("errorMessage 精确覆盖 40913–40918 与 40920，40919 为 nil")
    func errorMessages() {
        let expected: [Int: String] = [
            40913: "当前会话已有一个进行中的目标，请先取消它再创建新目标。",
            40914: "没有找到可操作的目标，可能它已经结束或被取消。",
            40915: "当前目标状态不支持这个操作。",
            40916: "这个目标无法恢复（可能已取消或已完成）。",
            40917: "目标描述不能为空。",
            40918: "目标描述太长了，请精简后重试。",
        ]
        for (code, text) in expected {
            #expect(KimiGoalLogic.errorMessage(for: code) == text)
        }
        #expect(KimiGoalLogic.errorMessage(for: 40920)?.isEmpty == false)
        #expect(KimiGoalLogic.errorMessage(for: 40919) == nil)
        #expect(KimiGoalLogic.errorMessage(for: 40901) == nil)
        #expect(KimiGoalLogic.errorMessage(for: 0) == nil)
    }

    @Test("goal_start 审批 body 无 scope")
    func goalStartApprovalBodies() {
        expectDictEqual(KimiGoalLogic.goalStartApprovalBody(), [
            "kind": "approval", "decision": "approved",
        ])
        expectDictEqual(KimiGoalLogic.goalStartApprovalBody(selectedLabel: "yolo"), [
            "kind": "approval", "decision": "approved", "selected_label": "yolo",
        ])
        expectDictEqual(KimiGoalLogic.goalStartApprovalBody(selectedLabel: "auto"), [
            "kind": "approval", "decision": "approved", "selected_label": "auto",
        ])
        expectDictEqual(KimiGoalLogic.goalStartRejectBody(feedback: " 先缓缓 "), [
            "kind": "approval", "decision": "rejected", "feedback": "先缓缓",
        ])
        expectDictEqual(KimiGoalLogic.goalStartRejectBody(), [
            "kind": "approval", "decision": "rejected",
        ])
        expectDictEqual(KimiGoalLogic.goalStartAction(selectedLabel: "auto"), [
            "kind": "approval", "decision": "approved", "selected_label": "auto",
        ])
        for body in [
            KimiGoalLogic.goalStartApprovalBody(),
            KimiGoalLogic.goalStartApprovalBody(selectedLabel: "yolo", feedback: "ok"),
            KimiGoalLogic.goalStartRejectBody(feedback: "no"),
        ] {
            #expect(body["scope"] == nil)
        }
    }

    @Test("parseGoalFromToolOutput 兼容 camelCase 工具 JSON 与 snake_case，容错 goal:null")
    func parseGoalToolOutput() throws {
        let createOutput = """
        {
          "goal": {
            "objective": "完成支付模块重构",
            "completionCriterion": "所有支付测试通过",
            "status": "active",
            "turnsUsed": 3,
            "tokensUsed": 15200,
            "wallClockMs": 65000,
            "budget": {"turns": 20}
          }
        }
        """
        let g1 = try #require(KimiGoalLogic.parseGoalFromToolOutput(createOutput))
        #expect(g1 == KimiGoal(
            objective: "完成支付模块重构",
            status: "active",
            completionCriterion: "所有支付测试通过",
            turnsUsed: 3,
            tokensUsed: 15200,
            wallClockMs: 65000
        ))

        let snakeOutput = #"{"goal":{"objective":"A","status":"paused","completion_criterion":"B","turns_used":1,"tokens_used":10,"wall_clock_ms":99}}"#
        let g2 = try #require(KimiGoalLogic.parseGoalFromToolOutput(snakeOutput))
        #expect(g2.objective == "A" && g2.status == "paused" && g2.completionCriterion == "B")
        #expect(g2.turnsUsed == 1 && g2.tokensUsed == 10 && g2.wallClockMs == 99)

        let minimal = try #require(KimiGoalLogic.parseGoalFromToolOutput(#"{"goal":{"objective":"最小"}}"#))
        #expect(minimal.objective == "最小")
        #expect(minimal.status == "")
        #expect(minimal.turnsUsed == 0 && minimal.tokensUsed == 0 && minimal.wallClockMs == 0)
        #expect(minimal.completionCriterion == nil)

        #expect(KimiGoalLogic.parseGoalFromToolOutput(#"{"goal":null}"#) == nil)
        #expect(KimiGoalLogic.parseGoalFromToolOutput(#"{}"#) == nil)
        #expect(KimiGoalLogic.parseGoalFromToolOutput("not json") == nil)
        #expect(KimiGoalLogic.parseGoalFromToolOutput("") == nil)
        #expect(KimiGoalLogic.parseGoalFromToolOutput(#"{"goal":{"objective":""}}"#) == nil)
    }
}
