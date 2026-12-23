import Foundation
import Testing
@testable import KimiKit

@Suite("KimiQuestionLogic 提问校验与回答编码")
struct KimiQuestionLogicTests {
    private func question(
        _ id: String,
        multi: Bool? = nil,
        allowOther: Bool? = true,
        otherLabel: String? = nil
    ) -> KimiQuestion {
        KimiQuestion(
            id: id,
            question: "问题 \(id)",
            options: [KimiQuestionOption(id: "a", label: "A"), KimiQuestionOption(id: "b", label: "B")],
            multiSelect: multi,
            allowOther: allowOther,
            otherLabel: otherLabel
        )
    }

    private func expectObjEqual(_ actual: Any?, _ expected: [String: Any]) {
        let actualDict = actual as? [String: Any]
        #expect(actualDict != nil)
        #expect(NSDictionary(dictionary: actualDict ?? [:]).isEqual(NSDictionary(dictionary: expected)))
    }

    @Test("各输入 case 编码字段名精确（与 question.ts 及 Feral KimiAnswers 一致）")
    func answerShapes() {
        let qs = [
            question("q_skip"),
            question("q_single"),
            question("q_multi"),
            question("q_multi_empty", multi: true),
            question("q_text"),
            question("q_text_blank"),
            question("q_opt_text"),
            question("q_opts_text"),
            question("q_opts_text_blank"),
            question("q_opts_text_one"),
            question("q_missing"),
        ]
        let answers: [String: KimiQuestionAnswerInput] = [
            "q_skip": .skipped,
            "q_single": .option("a"),
            "q_multi": .options(["a", "b"]),
            "q_multi_empty": .options([]),
            "q_text": .text("  自定义回答  "),
            "q_text_blank": .text("   "),
            "q_opt_text": .optionAndText("a", "  补充说明  "),
            "q_opts_text": .optionsAndText(["a", "b"], "  额外想法 "),
            "q_opts_text_blank": .optionsAndText(["a", "b"], "  "),
            "q_opts_text_one": .optionsAndText(["a"], "   "),
        ]
        let payload = KimiQuestionLogic.answersPayload(questions: qs, answers: answers)
        #expect(Set(payload.keys) == Set(qs.map(\.id)), "每题 id 都必须在 answers 中出现（缺失发 skipped）")

        expectObjEqual(payload["q_skip"], ["kind": "skipped"])
        expectObjEqual(payload["q_single"], ["kind": "single", "option_id": "a"])
        expectObjEqual(payload["q_multi"], ["kind": "multi", "option_ids": ["a", "b"]])
        expectObjEqual(payload["q_multi_empty"], ["kind": "skipped"])
        expectObjEqual(payload["q_text"], ["kind": "other", "text": "自定义回答"])
        expectObjEqual(payload["q_text_blank"], ["kind": "skipped"])
        // 与 Feral KimiAnswers.json 已验证编码一致：multi_with_other 的自定义字段名是 other_text（不是 text）
        expectObjEqual(payload["q_opt_text"], [
            "kind": "multi_with_other", "option_ids": ["a"], "other_text": "补充说明",
        ])
        expectObjEqual(payload["q_opts_text"], [
            "kind": "multi_with_other", "option_ids": ["a", "b"], "other_text": "额外想法",
        ])
        expectObjEqual(payload["q_opts_text_blank"], ["kind": "multi", "option_ids": ["a", "b"]])
        expectObjEqual(payload["q_opts_text_one"], ["kind": "single", "option_id": "a"])
        expectObjEqual(payload["q_missing"], ["kind": "skipped"])

        // 空 option_ids 绝不发出
        let emptyAgain = KimiQuestionLogic.answersPayload(
            questions: [question("m", multi: true)],
            answers: ["m": .optionsAndText([], "")]
        )
        expectObjEqual(emptyAgain["m"], ["kind": "skipped"])

        // JSONSerialization 可序列化
        #expect(JSONSerialization.isValidJSONObject(payload))
    }

    @Test("replyBody / dismissBody 互斥满足 questionInteractionRespondSchema refine")
    func replyAndDismissBodies() {
        let qs = [question("q1")]
        let reply = KimiQuestionLogic.replyBody(questions: qs, answers: ["q1": .option("b")])
        #expect(reply["kind"] as? String == "question")
        #expect(reply["dismissed"] == nil)
        let answers = reply["answers"] as? [String: Any]
        #expect(answers != nil)
        expectObjEqual(answers?["q1"], ["kind": "single", "option_id": "b"])
        #expect(NSDictionary(dictionary: reply).isEqual(NSDictionary(dictionary: [
            "kind": "question",
            "answers": ["q1": ["kind": "single", "option_id": "b"]],
        ])))

        let dismiss = KimiQuestionLogic.dismissBody()
        #expect(NSDictionary(dictionary: dismiss).isEqual(NSDictionary(dictionary: [
            "kind": "question", "dismissed": true,
        ])))
        #expect(dismiss["answers"] == nil)
    }

    @Test("validate 允许默认跳过未答题，严格模式拒绝 skipped / 空选项 / 空文本")
    func validation() {
        let qs = [question("a"), question("b", multi: true)]
        #expect(KimiQuestionLogic.validate(questions: qs, answers: [:]))
        #expect(KimiQuestionLogic.validate(questions: qs, answers: [:], allowPartialAsSkipped: true))

        #expect(!KimiQuestionLogic.validate(questions: qs, answers: [:], allowPartialAsSkipped: false))
        #expect(!KimiQuestionLogic.validate(
            questions: qs,
            answers: ["a": .option("a"), "b": .options([])],
            allowPartialAsSkipped: false
        ))
        #expect(!KimiQuestionLogic.validate(
            questions: qs,
            answers: ["a": .skipped, "b": .options(["a"])],
            allowPartialAsSkipped: false
        ))
        #expect(!KimiQuestionLogic.validate(
            questions: qs,
            answers: ["a": .text("  "), "b": .options(["a"])],
            allowPartialAsSkipped: false
        ))
        #expect(KimiQuestionLogic.validate(
            questions: qs,
            answers: ["a": .optionAndText("a", "补充"), "b": .options(["a"])],
            allowPartialAsSkipped: false
        ))
        #expect(KimiQuestionLogic.validate(questions: [], answers: [:], allowPartialAsSkipped: false))
    }

    @Test("other_label 只用于显示不进 answers，displayOtherLabel 缺省回退「其他」")
    func otherLabelDisplayOnly() {
        let q1 = question("q1", otherLabel: "自定义方案")
        let q2 = question("q2", otherLabel: nil)
        #expect(KimiQuestionLogic.displayOtherLabel(q1) == "自定义方案")
        #expect(KimiQuestionLogic.displayOtherLabel(q2) == "其他")

        let payload = KimiQuestionLogic.answersPayload(questions: [q1], answers: ["q1": .option("a")])
        #expect(NSDictionary(dictionary: payload).isEqual(NSDictionary(dictionary: [
            "q1": ["kind": "single", "option_id": "a"],
        ])))
        let serialized = String(data: try! JSONSerialization.data(withJSONObject: payload), encoding: .utf8) ?? ""
        #expect(!serialized.contains("other_label") && !serialized.contains("自定义方案"))
    }
}
