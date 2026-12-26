import Foundation
import KimiKit
import Testing

@testable import Feral

// MARK: - 纯逻辑：审批动作、Plan/goal_start、提问编码与 Diff 折叠

@Suite("K10 审批与提问展示逻辑")
struct RemoteKimiRequestPresentationTests {
    private func permission(
        id: String = "p1",
        sessionID: String = "s1",
        action: String = "Bash 执行命令",
        resources: [String] = ["Bash", "执行命令", "sudo rm -rf /tmp/x"],
        diff: String? = nil,
        sourceAgentID: String? = "main",
        displayKind: String? = "command",
        writeContent: String? = nil,
        commandCWD: String? = nil,
        planMarkdown: String? = nil,
        planOptions: [RemotePlanOption]? = nil,
        approvalRisk: String? = nil,
        approvalReason: String? = nil,
        expiresAt: Date? = nil,
        goalObjective: String? = nil,
        goalCriterion: String? = nil,
        isGoalStart: Bool = false,
        supportsSessionScope: Bool = true,
        dangerWarnings: [String] = [],
        originalToolInput: String? = nil
    ) -> RemotePermissionRequest {
        RemotePermissionRequest(
            id: id,
            sessionID: sessionID,
            action: action,
            resources: resources,
            save: nil,
            diff: diff,
            sourceAgentID: sourceAgentID,
            displayKind: displayKind,
            writeContent: writeContent,
            commandCWD: commandCWD,
            planMarkdown: planMarkdown,
            planOptions: planOptions,
            approvalRisk: approvalRisk,
            approvalReason: approvalReason,
            expiresAt: expiresAt,
            goalObjective: goalObjective,
            goalCriterion: goalCriterion,
            isGoalStart: isGoalStart,
            supportsSessionScope: supportsSessionScope,
            dangerWarnings: dangerWarnings,
            originalToolInput: originalToolInput
        )
    }

    private func form(
        fields: [RemoteFormField],
        metadata: [String: String]? = ["kind": "question"]
    ) -> RemoteFormRequest {
        RemoteFormRequest(
            id: "f1", sessionID: "s1", title: "需要你的回答",
            fields: fields, metadata: metadata
        )
    }

    // MARK: Plan

    @Test("Plan 审阅识别：displayKind / ExitPlanMode / planMarkdown 且不误判 goal_start")
    func planDetection() {
        #expect(RemoteRequestPresentation.isPlanReview(permission(
            action: "审阅计划", displayKind: "plan_review", planMarkdown: "# 计划"
        )))
        #expect(RemoteRequestPresentation.isPlanReview(permission(
            action: "ExitPlanMode 审阅计划", resources: [], displayKind: "generic"
        )))
        #expect(RemoteRequestPresentation.isPlanReview(permission(
            action: "任意", resources: [], displayKind: nil, planMarkdown: "# 计划"
        )))
        #expect(!RemoteRequestPresentation.isPlanReview(permission(
            action: "Bash", resources: [], displayKind: "command"
        )))
        #expect(!RemoteRequestPresentation.isGoalStart(permission(
            action: "Bash", resources: [], displayKind: "command"
        )))
        #expect(RemoteRequestPresentation.isGoalStart(permission(
            action: "启动目标", displayKind: "goal_start", isGoalStart: true, supportsSessionScope: false
        )))
        #expect(RemoteRequestPresentation.isGoalStart(permission(
            action: "启动目标", displayKind: "goal_start", isGoalStart: false, supportsSessionScope: false
        )))
        #expect(RemoteRequestPresentation.isGoalStart(permission(
            action: "启动目标", displayKind: "generic", isGoalStart: true, supportsSessionScope: false
        )))
    }

    @Test("Plan 展示模型标题、正文与方案")
    func planCardModel() {
        let model = RemoteRequestPresentation.planCardModel(for: permission(
            action: "ExitPlanMode", resources: [], displayKind: "plan_review",
            planMarkdown: "# 计划正文",
            planOptions: [
                RemotePlanOption(label: "A 方案", detail: "详细 A"),
                RemotePlanOption(label: "B 方案", detail: nil),
            ]
        ))
        #expect(model.title == "按这份 plan 开始实现?")
        #expect(model.planMarkdown == "# 计划正文")
        #expect(model.options.map(\.label) == ["A 方案", "B 方案"])
        #expect(model.options.first?.detail == "详细 A")
        #expect(model.options.last?.detail == nil)
    }

    @Test("Plan 五个动作 body 精确且绝无 scope")
    func planActionBodies() {
        let approve = RemoteRequestPresentation.planBody(for: .approve)
        #expect(approve["kind"] as? String == "approval")
        #expect(approve["decision"] as? String == "approved")
        #expect(approve["selected_label"] == nil)
        #expect(approve["feedback"] == nil)
        #expect(approve["scope"] == nil)

        let option = RemoteRequestPresentation.planBody(for: .approveOption("A 方案"))
        #expect(option["kind"] as? String == "approval")
        #expect(option["decision"] as? String == "approved")
        #expect(option["selected_label"] as? String == "A 方案")
        #expect(option["scope"] == nil)

        let reviseEmpty = RemoteRequestPresentation.planBody(for: .revise(nil))
        #expect(reviseEmpty["kind"] as? String == "approval")
        #expect(reviseEmpty["decision"] as? String == "rejected")
        #expect(reviseEmpty["selected_label"] as? String == "Revise")
        #expect(reviseEmpty["feedback"] == nil)
        #expect(reviseEmpty["scope"] == nil)

        let reviseBlank = RemoteRequestPresentation.planBody(for: .revise("  \n "))
        #expect(reviseBlank["feedback"] == nil)

        let reviseText = RemoteRequestPresentation.planBody(for: .revise("  请补充回滚方案  "))
        #expect(reviseText["decision"] as? String == "rejected")
        #expect(reviseText["selected_label"] as? String == "Revise")
        #expect(reviseText["feedback"] as? String == "请补充回滚方案")
        #expect(reviseText["scope"] == nil)

        let rejectAndExit = RemoteRequestPresentation.planBody(for: .rejectAndExit)
        #expect(rejectAndExit["kind"] as? String == "approval")
        #expect(rejectAndExit["decision"] as? String == "rejected")
        #expect(rejectAndExit["selected_label"] as? String == "Reject and Exit")
        #expect(rejectAndExit["feedback"] == nil)
        #expect(rejectAndExit["scope"] == nil)

        let dismiss = RemoteRequestPresentation.planBody(for: .dismiss)
        #expect(dismiss["kind"] as? String == "approval")
        #expect(dismiss["decision"] as? String == "cancelled")
        #expect(dismiss["selected_label"] == nil)
        #expect(dismiss["scope"] == nil)
    }

    // MARK: goal_start

    @Test("goal_start 展示模型：标题、objective 回退 action 与完成条件")
    func goalStartCardModel() {
        let model = RemoteRequestPresentation.goalStartCardModel(for: permission(
            action: "启动目标", resources: [], displayKind: "goal_start",
            goalObjective: "完成迁移", goalCriterion: "测试全绿",
            isGoalStart: true, supportsSessionScope: false
        ))
        #expect(model.title == "启动目标?")
        #expect(model.objective == "完成迁移")
        #expect(model.criterion == "测试全绿")
        #expect(model.criterionText == "完成条件：测试全绿")

        let fallback = RemoteRequestPresentation.goalStartCardModel(for: permission(
            action: "启动目标：补全文档", resources: [], displayKind: "goal_start",
            goalObjective: nil, goalCriterion: "  ", isGoalStart: true, supportsSessionScope: false
        ))
        #expect(fallback.objective == "启动目标：补全文档")
        #expect(fallback.criterion == nil)
        #expect(fallback.criterionText == nil)
    }

    @Test("goal_start 四种动作 body 精确且绝无 scope")
    func goalStartActionBodies() {
        let approve = RemoteRequestPresentation.goalStartBody(for: .approve)
        #expect(approve["kind"] as? String == "approval")
        #expect(approve["decision"] as? String == "approved")
        #expect(approve["selected_label"] == nil)
        #expect(approve["feedback"] == nil)
        #expect(approve["scope"] == nil)

        let yolo = RemoteRequestPresentation.goalStartBody(for: .approveYolo)
        #expect(yolo["decision"] as? String == "approved")
        #expect(yolo["selected_label"] as? String == "yolo")
        #expect(yolo["scope"] == nil)

        let auto = RemoteRequestPresentation.goalStartBody(for: .approveAuto)
        #expect(auto["decision"] as? String == "approved")
        #expect(auto["selected_label"] as? String == "auto")
        #expect(auto["scope"] == nil)

        let reject = RemoteRequestPresentation.goalStartBody(for: .reject(nil))
        #expect(reject["kind"] as? String == "approval")
        #expect(reject["decision"] as? String == "rejected")
        #expect(reject["selected_label"] == nil)
        #expect(reject["feedback"] == nil)
        #expect(reject["scope"] == nil)

        let rejectWithNote = RemoteRequestPresentation.goalStartBody(for: .reject("  先不开启 "))
        #expect(rejectWithNote["decision"] as? String == "rejected")
        #expect(rejectWithNote["feedback"] as? String == "先不开启")
        #expect(rejectWithNote["scope"] == nil)
    }

    // MARK: 普通审批 / 展示辅助

    @Test("普通审批 body：scope 仅始终允许且允许时带，cancelled 与 feedback 精确")
    func normalApprovalBodies() {
        let once = RemoteRequestPresentation.normalApprovalBody(
            decision: .once, message: nil, supportsSessionScope: true
        )
        #expect(once["decision"] as? String == "approved")
        #expect(once["scope"] == nil)

        let onceWithNote = RemoteRequestPresentation.normalApprovalBody(
            decision: .once, message: "  只读检查  ", supportsSessionScope: true
        )
        #expect(onceWithNote["decision"] as? String == "approved")
        #expect(onceWithNote["feedback"] as? String == "只读检查")
        #expect(onceWithNote["scope"] == nil)

        let always = RemoteRequestPresentation.normalApprovalBody(
            decision: .always, message: nil, supportsSessionScope: true
        )
        #expect(always["decision"] as? String == "approved")
        #expect(always["scope"] as? String == "session")

        let alwaysButNoScope = RemoteRequestPresentation.normalApprovalBody(
            decision: .always, message: nil, supportsSessionScope: false
        )
        #expect(alwaysButNoScope["decision"] as? String == "approved")
        #expect(alwaysButNoScope["scope"] == nil)

        let reject = RemoteRequestPresentation.normalApprovalBody(
            decision: .reject, message: "  换成只读方案 ", supportsSessionScope: true
        )
        #expect(reject["decision"] as? String == "rejected")
        #expect(reject["feedback"] as? String == "换成只读方案")
        #expect(reject["scope"] == nil)

        let cancelled = RemoteRequestPresentation.normalApprovalBody(
            decision: .once, message: "ignored", cancelled: true, supportsSessionScope: true
        )
        #expect(cancelled["kind"] as? String == "approval")
        #expect(cancelled["decision"] as? String == "cancelled")
        #expect(cancelled["scope"] == nil)
        #expect(cancelled["feedback"] == nil)
    }

    @Test("子代理归属、风险中文映射与命令/资源提取")
    func presentationHelpers() {
        #expect(RemoteRequestPresentation.isSubagentRequest(permission(
            sessionID: "s1", action: "Bash", resources: [], sourceAgentID: "child-9"
        )))
        #expect(RemoteRequestPresentation.isSubagentRequest(permission(
            sessionID: "s1::child-9", action: "Bash", resources: [], sourceAgentID: "main"
        )))
        #expect(!RemoteRequestPresentation.isSubagentRequest(permission(
            sessionID: "s1", action: "Bash", resources: [], sourceAgentID: "main"
        )))
        #expect(!RemoteRequestPresentation.isSubagentRequest(permission(
            sessionID: "s1", action: "Bash", resources: [], sourceAgentID: nil
        )))

        #expect(RemoteRequestPresentation.riskLabel("high") == "高")
        #expect(RemoteRequestPresentation.riskLabel("medium") == "中")
        #expect(RemoteRequestPresentation.riskLabel("low") == "低")
        #expect(RemoteRequestPresentation.riskLabel(" HIGH ") == "高")
        #expect(RemoteRequestPresentation.riskLabel("") == nil)
        #expect(RemoteRequestPresentation.riskLabel(nil) == nil)

        let command = permission(
            action: "Bash 执行命令", resources: ["Bash", "执行命令", "sudo rm -rf /tmp/x"],
            displayKind: "command",
            commandCWD: "/work",
            originalToolInput: #"{"command":"sudo rm -rf /tmp/x","cwd":"/work","kind":"command"}"#
        )
        #expect(RemoteRequestPresentation.commandText(for: command) == "sudo rm -rf /tmp/x")
        #expect(RemoteRequestPresentation.detailResources(for: command).isEmpty)
        #expect(RemoteRequestPresentation.commandText(for: permission(
            action: "Bash", resources: ["ls"], displayKind: nil, originalToolInput: nil
        )) == nil)
        #expect(RemoteRequestPresentation.detailResources(for: permission(
            action: "bash", resources: ["ls"], displayKind: nil, originalToolInput: nil
        )) == ["ls"])

        let edit = permission(
            action: "Edit 修改", resources: ["Edit", "修改", "a.swift"],
            displayKind: "file_io", writeContent: nil
        )
        #expect(RemoteRequestPresentation.detailResources(for: edit) == ["a.swift"])

        let field = RemoteFormField(
            key: "q", type: .string, title: "选", description: nil, required: true,
            options: nil, custom: true, defaultValue: nil, otherLabel: " 自己写 ", otherDescription: nil
        )
        #expect(RemoteRequestPresentation.otherLabel(for: field) == "自己写")
        let defaultField = RemoteFormField(
            key: "q", type: .string, title: "选", description: nil, required: true,
            options: nil, custom: true, defaultValue: nil, otherLabel: "  ", otherDescription: nil
        )
        #expect(RemoteRequestPresentation.otherLabel(for: defaultField) == "其他")
    }

    @Test("提问展开卡题干去重：与字段题干相同时不重复显示外层标题")
    func formTitleVisibility() {
        let field = RemoteFormField(
            key: "q1", type: .string, title: "次数怎么录入", description: nil, required: true,
            options: nil, custom: true, defaultValue: nil
        )
        let duplicate = RemoteFormRequest(
            id: "f1", sessionID: "s1", title: "次数怎么录入",
            fields: [field], metadata: ["kind": "question"]
        )
        #expect(!RemoteRequestPresentation.showsFormTitle(duplicate))

        let independent = RemoteFormRequest(
            id: "f2", sessionID: "s1", title: "  请确认配置  ",
            fields: [field], metadata: ["kind": "question"]
        )
        #expect(RemoteRequestPresentation.showsFormTitle(independent))

        let blank = RemoteFormRequest(
            id: "f3", sessionID: "s1", title: "   ",
            fields: [field], metadata: ["kind": "question"]
        )
        #expect(!RemoteRequestPresentation.showsFormTitle(blank))
    }

    @Test("必填角标只对非提问表单展示，可跳过的 Kimi 提问不标必填")
    func requiredBadgeVisibility() {
        let requiredField = RemoteFormField(
            key: "q1", type: .string, title: "题干", description: nil, required: true,
            options: nil, custom: true, defaultValue: nil
        )
        let optionalField = RemoteFormField(
            key: "q2", type: .string, title: "选填", description: nil, required: false,
            options: nil, custom: true, defaultValue: nil
        )
        #expect(!RemoteRequestPresentation.showsRequiredBadge(
            form: form(fields: [requiredField]), field: requiredField
        ))
        let legacyForm = form(fields: [requiredField, optionalField], metadata: nil)
        #expect(RemoteRequestPresentation.showsRequiredBadge(form: legacyForm, field: requiredField))
        #expect(!RemoteRequestPresentation.showsRequiredBadge(form: legacyForm, field: optionalField))
    }

    @Test("提问 sheet 最小化后仅在新提问到达或清空时重置弹出状态")
    func formSheetDismissalResetLogic() {
        #expect(RemoteRequestPresentation.formSheetDismissalResets(
            oldIDs: ["a"], newIDs: ["a", "b"]
        ))
        #expect(RemoteRequestPresentation.formSheetDismissalResets(
            oldIDs: ["a"], newIDs: []
        ))
        #expect(!RemoteRequestPresentation.formSheetDismissalResets(
            oldIDs: ["a"], newIDs: ["a"]
        ))
        #expect(!RemoteRequestPresentation.formSheetDismissalResets(
            oldIDs: ["a", "b"], newIDs: ["a"]
        ))
    }

    @Test("提交校验统一入口：Kimi 提问可跳过单题，传统表单必填未填不可提交")
    func unifiedFormSubmissionAllowed() {
        let field = RemoteFormField(
            key: "q1", type: .string, title: "选", description: nil, required: true,
            options: [RemoteFormOption(value: "o1", label: "一", description: nil)],
            custom: false, defaultValue: nil
        )
        let question = form(fields: [field])
        #expect(!RemoteRequestPresentation.formSubmissionAllowed(
            form: question, answers: [:], skippedKeys: []
        ))
        #expect(RemoteRequestPresentation.formSubmissionAllowed(
            form: question, answers: [:], skippedKeys: ["q1"]
        ))
        #expect(RemoteRequestPresentation.formSubmissionAllowed(
            form: question, answers: ["q1": .string("o1")], skippedKeys: []
        ))

        let legacy = form(fields: [field], metadata: nil)
        #expect(!RemoteRequestPresentation.formSubmissionAllowed(
            form: legacy, answers: [:], skippedKeys: []
        ))
        #expect(RemoteRequestPresentation.formSubmissionAllowed(
            form: legacy, answers: ["q1": .string("o1")], skippedKeys: []
        ))
    }

    @Test("sheet 顶部提交按钮仅在全部表单满足提交条件且非空时可点")
    func sheetSubmissionAllowed() {
        let field = RemoteFormField(
            key: "q1", type: .string, title: "选", description: nil, required: true,
            options: [RemoteFormOption(value: "o1", label: "一", description: nil)],
            custom: false, defaultValue: nil
        )
        let question = form(fields: [field])
        #expect(!RemoteRequestPresentation.formSheetSubmissionAllowed(
            forms: [], answersByForm: [:], skippedKeysByForm: [:]
        ))
        #expect(!RemoteRequestPresentation.formSheetSubmissionAllowed(
            forms: [question], answersByForm: [:], skippedKeysByForm: [:]
        ))
        #expect(RemoteRequestPresentation.formSheetSubmissionAllowed(
            forms: [question],
            answersByForm: [question.id: ["q1": .string("o1")]],
            skippedKeysByForm: [:]
        ))
    }

    // MARK: 提问编码 / 跳过

    @Test("提问表单提交剔除跳过与空答案，未答题目由桥编码 skipped")
    func formSubmissionAnswersAndSkip() {
        let fieldA = RemoteFormField(
            key: "q_a", type: .multiselect, title: "多选", description: "说明",
            required: true,
            options: [
                RemoteFormOption(value: "o1", label: "一", description: "第一项"),
                RemoteFormOption(value: "o2", label: "二", description: nil),
            ],
            custom: true, defaultValue: nil, otherLabel: "补充", otherDescription: nil
        )
        let fieldB = RemoteFormField(
            key: "q_b", type: .string, title: "单选", description: nil, required: true,
            options: [RemoteFormOption(value: "x1", label: "X", description: nil)],
            custom: false, defaultValue: nil
        )
        let form = form(fields: [fieldA, fieldB])

        let submitted = RemoteRequestPresentation.formSubmissionAnswers(
            form: form,
            answers: [
                "q_a": .selection(["o1"], " 自定义 "),
                "q_b": .string("x1"),
            ],
            skippedKeys: []
        )
        #expect(submitted["q_a"] == .selection(["o1"], "自定义"))
        #expect(submitted["q_b"] == .string("x1"))

        let skipped = RemoteRequestPresentation.formSubmissionAnswers(
            form: form,
            answers: [
                "q_a": .selection(["o1"], "自定义"),
                "q_b": .string("x1"),
            ],
            skippedKeys: ["q_b"]
        )
        #expect(skipped["q_a"] == .selection(["o1"], "自定义"))
        #expect(skipped["q_b"] == nil)

        let unanswered = RemoteRequestPresentation.formSubmissionAnswers(
            form: form,
            answers: ["q_a": .selection(["o1"], nil)],
            skippedKeys: []
        )
        #expect(unanswered["q_a"] == .selection(["o1"], nil))
        #expect(unanswered["q_b"] == nil)

        let empty = RemoteRequestPresentation.formSubmissionAnswers(
            form: form,
            answers: [
                "q_a": .selection([], "  "),
                "q_b": .string("   "),
            ],
            skippedKeys: []
        )
        #expect(empty.isEmpty)

        let stringsEmpty = RemoteRequestPresentation.formSubmissionAnswers(
            form: form,
            answers: ["q_a": .strings([]), "q_b": .selection([], nil)],
            skippedKeys: []
        )
        #expect(stringsEmpty.isEmpty)

        #expect(!RemoteRequestPresentation.canSubmitQuestion(form: form, answers: [:], skippedKeys: []))
        #expect(!RemoteRequestPresentation.canSubmitQuestion(
            form: form, answers: ["q_b": .string("  ")], skippedKeys: []
        ))
        #expect(RemoteRequestPresentation.canSubmitQuestion(
            form: form, answers: ["q_b": .string("x1")], skippedKeys: []
        ))
        #expect(RemoteRequestPresentation.canSubmitQuestion(
            form: form, answers: [:], skippedKeys: ["q_a"]
        ))
        #expect(RemoteRequestPresentation.canSubmitQuestion(
            form: form, answers: [:], skippedKeys: ["q_a", "q_b"]
        ))
    }

    @Test("OpenCode 非 question 表单保持原样提交")
    func legacyFormSubmissionUnchanged() {
        let form = RemoteFormRequest(
            id: "f1", sessionID: "s1", title: "填写", fields: [
                RemoteFormField(
                    key: "name", type: .string, title: "名字", description: nil,
                    required: true, options: nil, custom: nil, defaultValue: nil
                ),
            ], metadata: nil
        )
        let answers: [String: RemoteFormValue] = ["name": .string(" "), "extra": .string("keep")]
        let submitted = RemoteRequestPresentation.formSubmissionAnswers(
            form: form, answers: answers, skippedKeys: ["name"]
        )
        #expect(submitted == answers)
    }

    @Test("表单跳过草稿状态随折叠保留并在表单消失时清理")
    @MainActor
    func collectionStateSkippedKeys() {
        var state = RemoteRequestCollectionState()
        state.skippedKeys["f1"] = ["q_a"]
        state.toggle("f1")
        #expect(state.collapsed == ["f1"])
        #expect(state.skippedKeys["f1"] == ["q_a"])
        state.prune(validIDs: ["f1"])
        #expect(state.skippedKeys["f1"] == ["q_a"])
        state.prune(validIDs: ["f2"])
        #expect(state.skippedKeys.isEmpty)
    }

    // MARK: Diff 视图纯逻辑

    @Test("diff 解析：含 @@ 走 unified 解析，否则按 +/-/上下文分行")
    func diffParsing() throws {
        let unified = """
        --- a/a.swift
        +++ b/a.swift
        @@ -1,3 +1,3 @@
         keep
        -old
        +new
         tail
        """
        let lines = RemoteDiffFolding.parse(text: unified)
        #expect(lines.map(\.kind) == [.meta, .meta, .meta, .context, .delete, .add, .context])
        let context = try #require(lines.first { $0.kind == .context && $0.text == "keep" })
        #expect(context.oldLine == 1)
        #expect(context.newLine == 1)
        let delete = try #require(lines.first { $0.kind == .delete })
        #expect(delete.text == "old")
        #expect(delete.oldLine == 2)
        #expect(delete.newLine == nil)
        let add = try #require(lines.first { $0.kind == .add })
        #expect(add.text == "new")
        #expect(add.oldLine == nil)
        #expect(add.newLine == 2)

        let plain = RemoteDiffFolding.parse(text: " keep\n-old\n+new\n")
        #expect(plain.map(\.kind) == [.context, .delete, .add])
        #expect(plain.map(\.text) == ["keep", "old", "new"])
        #expect(plain[0].oldLine == 1)
        #expect(plain[0].newLine == 1)
        #expect(plain[1].oldLine == 2)
        #expect(plain[2].newLine == 2)
        #expect(RemoteDiffFolding.parse(text: "").isEmpty)
    }

    @Test("超过 40 行折叠连续超 6 行上下文：保留首尾各 2 行，可关闭折叠")
    func diffContextFolding() {
        var lines: [KimiDiffLine] = []
        func append(_ kind: KimiDiffLineKind, _ text: String, old: Int? = nil, new: Int? = nil) {
            lines.append(KimiDiffLine(id: lines.count, kind: kind, text: text, oldLine: old, newLine: new))
        }
        append(.meta, "@@ -1,40 +1,40 @@")
        for index in 0..<16 { append(.context, "ctx-\(index)", old: index + 1, new: index + 1) }
        append(.delete, "sep1-old")
        append(.add, "sep1-new")
        for index in 0..<6 { append(.context, "mid-\(index)", old: index + 18, new: index + 18) }
        append(.delete, "sep2-old")
        append(.add, "sep2-new")
        for index in 0..<16 { append(.context, "tail-\(index)", old: index + 26, new: index + 25) }
        #expect(lines.count > 40)

        let folded = RemoteDiffFolding.fold(lines: lines, enabled: true)
        let foldedIDs = folded.compactMap { row -> String? in
            if case let .fold(id, hidden) = row.content {
                #expect(!hidden.isEmpty)
                return id
            }
            return nil
        }
        #expect(foldedIDs.count == 2)
        let visibleContexts = folded.compactMap { row -> String? in
            if case let .line(line) = row.content, line.kind == .context { return line.text }
            return nil
        }
        // 第一段 16 个 context：首 2 + 尾 2
        #expect(visibleContexts.contains("ctx-0"))
        #expect(visibleContexts.contains("ctx-1"))
        #expect(!visibleContexts.contains("ctx-2"))
        #expect(!visibleContexts.contains("ctx-13"))
        #expect(visibleContexts.contains("ctx-14"))
        #expect(visibleContexts.contains("ctx-15"))
        // 第二段 6 个 context（<= 6）不折叠
        #expect(visibleContexts.contains("mid-0"))
        #expect(visibleContexts.contains("mid-5"))
        // 第三段 16 个 context 同理
        #expect(visibleContexts.contains("tail-0"))
        #expect(visibleContexts.contains("tail-1"))
        #expect(!visibleContexts.contains("tail-2"))
        #expect(!visibleContexts.contains("tail-13"))
        #expect(visibleContexts.contains("tail-14"))
        #expect(visibleContexts.contains("tail-15"))

        let hiddenCount = folded.reduce(0) { total, row in
            if case let .fold(_, hidden) = row.content { return total + hidden.count }
            return total + 1
        }
        #expect(hiddenCount == lines.count)

        let unfolded = RemoteDiffFolding.fold(lines: lines, enabled: false)
        #expect(unfolded.count == lines.count)
        #expect(unfolded.allSatisfy {
            if case .line = $0.content { return true }
            return false
        })
    }

    @Test("不超过 40 行不折叠上下文")
    func diffShortDoesNotFold() {
        var lines: [KimiDiffLine] = []
        for index in 0..<20 {
            lines.append(KimiDiffLine(
                id: index, kind: .context, text: "ctx-\(index)",
                oldLine: index + 1, newLine: index + 1
            ))
        }
        let rows = RemoteDiffFolding.fold(lines: lines, enabled: true)
        #expect(rows.count == lines.count)
        #expect(!rows.contains {
            if case .fold = $0.content { return true }
            return false
        })
    }
}

// MARK: - 子代理 scoped key 等待归属

@Suite("K10 子代理等待归属")
struct RemoteSubagentScopedWaitingTests {
    private func tool(session: String, agent: String = "explore") -> RemoteTool {
        RemoteTool(
            id: "t1", name: "task", status: .running, input: nil, output: nil,
            subagentSessionID: session, subagentAgent: agent,
            subagentDescription: "检查登录"
        )
    }

    @Test("scoped sessionID 的审批/表单让子代理卡与底部数量条进入等待")
    func scopedPendingMarksWaiting() {
        let scoped = KimiSubagentKey.make(sessionID: "root", agentID: "child-9")
        let permission = RemotePermissionRequest(
            id: "p1", sessionID: scoped, action: "Bash", resources: [], save: nil,
            sourceAgentID: "child-9"
        )
        let form = RemoteFormRequest(
            id: "q1", sessionID: scoped, title: "问", fields: [], metadata: ["kind": "question"]
        )

        let permissionCard = RemoteSubagentPresenter.card(
            for: tool(session: scoped),
            subagentSessions: [:],
            activeSessionIDs: [scoped],
            pendingPermissions: [permission],
            pendingForms: [],
            supportsSubagents: true
        )
        #expect(permissionCard?.phase == .waiting)

        let formCard = RemoteSubagentPresenter.card(
            for: tool(session: scoped),
            subagentSessions: [:],
            activeSessionIDs: [scoped],
            pendingPermissions: [],
            pendingForms: [form],
            supportsSubagents: true
        )
        #expect(formCard?.phase == .waiting)

        let summary = RemoteSubagentPresenter.barSummary(
            rootSessionID: "root",
            parentIDs: ["root": nil, scoped: "root"],
            tools: [tool(session: scoped)],
            subagentSessions: [:],
            activeSessionIDs: [scoped],
            pendingPermissions: [permission],
            pendingForms: [form],
            supportsSubagents: true
        )
        #expect(summary.waiting == 1)
        #expect(summary.active == 0)
    }
}

// MARK: - Kimi 桥与 Store 包装（真实 HTTP body 断言）

@Suite("K10 Kimi 审批桥接与 Store 包装", .serialized)
@MainActor
struct RemoteKimiApprovalStoreTests {
    private static let interactionsJSON = #"""
    {"code":0,"data":{"items":[
      {"interaction_id":"i-normal","session_id":"s1","agent_id":"main","kind":"approval",
       "request":{"tool_name":"Bash","action":"执行命令",
         "tool_input_display":{"kind":"command","command":"sudo rm -rf /tmp/x","cwd":"/work"},
         "approval_detail":{"risk":"high","reason":"危险命令"}}},
      {"interaction_id":"i-plan","session_id":"s1","agent_id":"main","kind":"approval",
       "request":{"tool_name":"ExitPlanMode","action":"审阅计划",
         "tool_input_display":{"kind":"plan_review","plan":"# 计划正文",
           "options":[{"label":"A 方案","description":"详细 A"},{"label":"B 方案","description":"详细 B"}]}}},
      {"interaction_id":"i-goal","session_id":"s1","agent_id":"main","kind":"approval",
       "request":{"tool_name":"CreateGoal","action":"启动目标",
         "tool_input_display":{"kind":"goal_start","objective":"完成迁移","completionCriterion":"测试全绿"}}},
      {"interaction_id":"q-1","session_id":"s1","agent_id":"main","kind":"question",
       "request":{"questions":[
         {"id":"q_a","question":"多选哪些？","header":"多选","multi_select":true,"allow_other":true,
          "options":[{"id":"o1","label":"一","description":"第一项说明"},{"id":"o2","label":"二"}]},
         {"id":"q_b","question":"单选哪个？","multi_select":false,"allow_other":true,
          "options":[{"id":"x1","label":"X"},{"id":"x2","label":"Y"}],"other_label":"自己写"}
       ]}}
    ]}}
    """#

    private final class RequestLog: @unchecked Sendable {
        private let lock = NSLock()
        private var postedBodies: [(path: String, body: [String: Any]?)] = []

        func record(_ request: URLRequest) {
            let path = request.url?.path ?? ""
            let data = MockRemoteServer.body(of: request)
            let json = data.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
            lock.lock()
            postedBodies.append((path, json))
            lock.unlock()
        }

        var last: (path: String, body: [String: Any]?)? {
            lock.lock()
            defer { lock.unlock() }
            return postedBodies.last
        }

        func reset() {
            lock.lock()
            postedBodies = []
            lock.unlock()
        }
    }

    private func makeKimiStore(
        interactions: @escaping () -> String,
        replyResponse: @escaping (URLRequest) -> (Int, String),
        log: RequestLog,
        name: String
    ) async -> (RemoteMonitorStore, KimiClient) {
        MockRemoteServer.respond { request in
            let path = request.url?.path ?? ""
            let method = request.httpMethod ?? "GET"
            if path.contains("/interactions/"), method != "GET" {
                log.record(request)
                let (status, body) = replyResponse(request)
                return (status, Data(body.utf8))
            }
            if path.hasSuffix("/interactions"), method == "GET" {
                return (200, Data(interactions().utf8))
            }
            if path.hasSuffix("/api/v1/meta") {
                return (200, Data(#"{"code":0,"data":{"product":"kimi-code-cli","server_version":"2.10.1","kimi_agent_protocol_version":"1.0.0"}}"#.utf8))
            }
            if path.hasSuffix("/api/v1/models") {
                return (200, Data(#"{"code":0,"data":{"items":[]}}"#.utf8))
            }
            if path.hasSuffix("/api/v1/sessions"), method == "GET" {
                return (200, Data(#"{"code":0,"data":{"items":[{"id":"s1","workspace_id":"w1","cwd":"/repo","title":"S","activity":"turn","updated_at":"2026-12-24T00:00:00Z"}],"has_more":false}}"#.utf8))
            }
            if path.hasSuffix("/prompts"), method == "GET" {
                return (200, Data(#"{"code":0,"data":{"active":null,"queued":[]}}"#.utf8))
            }
            if path.hasSuffix("/agents/main/turns") {
                return (200, Data(#"{"code":0,"data":{"turns":[],"has_more":false}}"#.utf8))
            }
            return (200, Data(#"{"code":0,"data":{}}"#.utf8))
        }
        let auth = KimiAuthStore(
            http: TestKimiAuthHTTP(),
            credentials: TestKimiCredentialStore(testKimiCredential()),
            deviceID: "test-device"
        )
        let client = KimiBridgeClient(
            server: testKimiServer(),
            auth: auth,
            session: MockRemoteServer.session(),
            transport: FakeKimiTransport(),
            liveConfiguration: KimiLiveConfiguration(
                responseTimeout: 0.5, reconnectBaseDelay: 0.1, reconnectJitterMax: 0
            )
        )
        let cache = RemoteCache(root: FileManager.default.temporaryDirectory
            .appendingPathComponent("feral-k10-\(name)-\(UUID().uuidString)"))
        let defaults = UserDefaults(suiteName: "feral.k10.\(UUID().uuidString)") ?? .standard
        let store = RemoteMonitorStore(
            server: testKimiServer(), api: client, cache: cache, defaults: defaults,
            persistServer: { _ in }, sleep: { _ in }
        )
        await store.connect()
        await store.select("s1")
        return (store, client)
    }

    private func stop(_ store: RemoteMonitorStore, _ client: KimiClient) async {
        store.disconnect()
        await client.stopLive()
    }

    @Test("Store replyKimiApprovalBody 发 Plan/Goal 精确 body 到根 URL，本地删卡且墓碑防复活")
    func replyKimiApprovalBodyPlanGoalSuccessAndTombstone() async throws {
        let log = RequestLog()
        let (store, client) = await makeKimiStore(
            interactions: { Self.interactionsJSON },
            replyResponse: { _ in (200, #"{"code":0,"data":{}}"#) },
            log: log, name: "plan-goal"
        )
        defer { store.disconnect() }
        #expect(store.pendingPermissions.map(\.id).sorted() == ["i-goal", "i-normal", "i-plan"])
        let plan = try #require(store.pendingPermissions.first { $0.id == "i-plan" })
        let goal = try #require(store.pendingPermissions.first { $0.id == "i-goal" })
        #expect(RemoteRequestPresentation.isPlanReview(plan))
        #expect(RemoteRequestPresentation.isGoalStart(goal))

        await store.replyKimiApprovalBody(
            plan, body: RemoteRequestPresentation.planBody(for: .revise("  补充回滚  "))
        )
        var posted = try #require(log.last)
        #expect(posted.path.hasSuffix("/api/v1/sessions/s1/interactions/i-plan"))
        #expect(!posted.path.contains("::"))
        #expect(posted.body?["kind"] as? String == "approval")
        #expect(posted.body?["decision"] as? String == "rejected")
        #expect(posted.body?["selected_label"] as? String == "Revise")
        #expect(posted.body?["feedback"] as? String == "补充回滚")
        #expect(posted.body?["scope"] == nil)
        #expect(!store.pendingPermissions.contains { $0.id == "i-plan" })

        await store.replyKimiApprovalBody(
            goal, body: RemoteRequestPresentation.goalStartBody(for: .approveAuto)
        )
        posted = try #require(log.last)
        #expect(posted.path.hasSuffix("/api/v1/sessions/s1/interactions/i-goal"))
        #expect(posted.body?["decision"] as? String == "approved")
        #expect(posted.body?["selected_label"] as? String == "auto")
        #expect(posted.body?["scope"] == nil)
        #expect(!store.pendingPermissions.contains { $0.id == "i-goal" })

        // 服务端还在返回旧列表，5s 墓碑阻止卡片复活
        try await Task.sleep(for: .milliseconds(260))
        #expect(store.pendingPermissions.map(\.id) == ["i-normal"])
        await client.stopLive()
    }

    @Test("普通审批拒绝/允许附言经 Store 发到 Kimi HTTP body 的 feedback；稍后决定发 cancelled")
    func normalApprovalFeedbackAndCancelled() async throws {
        let log = RequestLog()
        let (store, client) = await makeKimiStore(
            interactions: { Self.interactionsJSON },
            replyResponse: { _ in (200, #"{"code":0,"data":{}}"#) },
            log: log, name: "normal"
        )
        defer { store.disconnect() }
        let normal = try #require(store.pendingPermissions.first { $0.id == "i-normal" })

        await store.replyPermission(normal, decision: .reject, message: "  换成只读方案 ")
        var posted = try #require(log.last)
        #expect(posted.path.hasSuffix("/api/v1/sessions/s1/interactions/i-normal"))
        #expect(posted.body?["kind"] as? String == "approval")
        #expect(posted.body?["decision"] as? String == "rejected")
        #expect(posted.body?["feedback"] as? String == "换成只读方案")
        #expect(posted.body?["scope"] == nil)
        #expect(!store.pendingPermissions.contains { $0.id == "i-normal" })

        // 「允许时附言」：.once + message 也真正编码成 feedback 发往 Kimi
        try await client.replyPermission(
            server: testKimiServer(), sessionID: "s1", requestID: "i-once",
            decision: .once, message: " 只读检查 "
        )
        posted = try #require(log.last)
        #expect(posted.path.hasSuffix("/api/v1/sessions/s1/interactions/i-once"))
        #expect(posted.body?["decision"] as? String == "approved")
        #expect(posted.body?["feedback"] as? String == "只读检查")
        #expect(posted.body?["scope"] == nil)
        await client.stopLive()
    }

    @Test("Store 稍后决定 cancelled 与交互过期/非过期错误处理")
    func cancelledAndInteractionErrors() async throws {
        let log = RequestLog()
        let (store, client) = await makeKimiStore(
            interactions: { Self.interactionsJSON },
            replyResponse: { _ in (200, #"{"code":0,"data":{}}"#) },
            log: log, name: "cancel"
        )
        defer { store.disconnect() }
        let normal = try #require(store.pendingPermissions.first { $0.id == "i-normal" })

        await store.replyKimiPermissionFull(normal, cancelled: true)
        let posted = try #require(log.last)
        #expect(posted.body?["kind"] as? String == "approval")
        #expect(posted.body?["decision"] as? String == "cancelled")
        #expect(posted.body?["scope"] == nil)
        #expect(!store.pendingPermissions.contains { $0.id == "i-normal" })
        await client.stopLive()

        let log2 = RequestLog()
        let (store2, client2) = await makeKimiStore(
            interactions: { Self.interactionsJSON },
            replyResponse: { request in
                let path = request.url?.path ?? ""
                if path.contains("i-plan") {
                    return (200, #"{"code":40902,"msg":"已处理","data":null}"#)
                }
                if path.contains("i-normal") {
                    return (200, #"{"code":40931,"msg":"会话被占用","data":null}"#)
                }
                return (200, #"{"code":0,"data":{}}"#)
            },
            log: log2, name: "gone-kept"
        )
        defer { store2.disconnect() }
        let plan2 = try #require(store2.pendingPermissions.first { $0.id == "i-plan" })
        await store2.replyKimiApprovalBody(plan2, body: RemoteRequestPresentation.planBody(for: .approve))
        #expect(!store2.pendingPermissions.contains { $0.id == "i-plan" })
        #expect(store2.sendError == "已在别处处理或已过期。")

        let normal2 = try #require(store2.pendingPermissions.first { $0.id == "i-normal" })
        await store2.replyKimiApprovalBody(normal2, body: RemoteRequestPresentation.normalApprovalBody(
            decision: .once, message: nil, supportsSessionScope: false
        ))
        let keptPosted = try #require(log2.last)
        #expect(keptPosted.path.hasSuffix("/api/v1/sessions/s1/interactions/i-normal"))
        #expect(store2.pendingPermissions.contains { $0.id == "i-normal" })
        #expect(store2.sendError != nil)
        #expect(store2.sendError != "已在别处处理或已过期。")
        await client2.stopLive()
    }

    @Test("提问回答经缓存 questions 全量补 skipped，空多选/other 文本精确编码")
    func questionSkippedAndOtherEncoding() async throws {
        let log = RequestLog()
        let (store, client) = await makeKimiStore(
            interactions: { Self.interactionsJSON },
            replyResponse: { _ in (200, #"{"code":0,"data":{}}"#) },
            log: log, name: "question"
        )
        defer { store.disconnect() }
        let form = try #require(store.pendingForms.first { $0.id == "q-1" })

        await store.replyForm(
            form,
            answer: RemoteRequestPresentation.formSubmissionAnswers(
                form: form,
                answers: [
                    "q_a": .selection(["o1"], " 自己补充 "),
                    // q_b 未作答：桥应为缺失 key 生成 skipped
                ],
                skippedKeys: []
            )
        )
        var posted = try #require(log.last)
        #expect(posted.path.hasSuffix("/api/v1/sessions/s1/interactions/q-1"))
        #expect(posted.body?["kind"] as? String == "question")
        #expect(posted.body?["dismissed"] == nil)
        var answers = try #require(posted.body?["answers"] as? [String: Any])
        let qa = try #require(answers["q_a"] as? [String: Any])
        #expect(qa["kind"] as? String == "multi_with_other")
        #expect(qa["option_ids"] as? [String] == ["o1"])
        #expect(qa["other_text"] as? String == "自己补充")
        let qb = try #require(answers["q_b"] as? [String: Any])
        #expect(qb["kind"] as? String == "skipped")
        #expect(qb["option_ids"] == nil)

        // 空多选与空单选都发 skipped，绝不出现空 option_ids 数组
        try await client.replyForm(
            server: testKimiServer(), sessionID: "s1", formID: "q-1",
            answer: ["q_a": .strings([]), "q_b": .selection([], nil)]
        )
        posted = try #require(log.last)
        answers = try #require(posted.body?["answers"] as? [String: Any])
        #expect((answers["q_a"] as? [String: Any])?["kind"] as? String == "skipped")
        #expect((answers["q_b"] as? [String: Any])?["kind"] as? String == "skipped")
        #expect((answers["q_a"] as? [String: Any])?["option_ids"] == nil)
        #expect((answers["q_b"] as? [String: Any])?["option_ids"] == nil)

        // 单选 + other 文本
        try await client.replyForm(
            server: testKimiServer(), sessionID: "s1", formID: "q-1",
            answer: ["q_a": .strings(["o1", "o2"]), "q_b": .selection([], " 自己写 ")]
        )
        posted = try #require(log.last)
        answers = try #require(posted.body?["answers"] as? [String: Any])
        #expect((answers["q_a"] as? [String: Any])?["kind"] as? String == "multi")
        #expect((answers["q_a"] as? [String: Any])?["option_ids"] as? [String] == ["o1", "o2"])
        let other = try #require(answers["q_b"] as? [String: Any])
        #expect(other["kind"] as? String == "other")
        #expect(other["text"] as? String == "自己写")

        #expect(log.last?.body != nil)
        await client.stopLive()
    }
}
