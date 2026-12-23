import Foundation
import SwiftData
import SwiftusCore
import SwiftusLLM
import Testing

@testable import Feral

@MainActor
@Suite("本地 Chat 技能胶囊", .serialized)
struct LocalChatSkillsTests {
    // MARK: - 模型与 Schema

    @Test("ChatSkill 注册进 FeralSchema 且所有字段有迁移安全默认值，argumentNames 可持久化")
    func modelDefaultsAndSchemaRegistration() throws {
        #expect(FeralSchema.models.contains { $0 == ChatSkill.self })

        let defaults = ChatSkill()
        #expect(!defaults.id.uuidString.isEmpty)
        #expect(defaults.name == "")
        #expect(defaults.emoji == "✨")
        #expect(defaults.title == "")
        #expect(defaults.summary == "")
        #expect(defaults.bodyTemplate == "")
        #expect(defaults.argumentNames == [])
        #expect(!defaults.isBuiltIn)
        #expect(defaults.enabled)
        #expect(defaults.sortOrder == 0)

        let context = try makeCleanSkillContext()
        let custom = ChatSkill(
            name: "custom-review",
            emoji: "🛠",
            title: "我的审查",
            summary: "自定义说明",
            bodyTemplate: "审查 $target",
            argumentNames: ["target", "style"],
            isBuiltIn: false,
            enabled: true,
            sortOrder: 42
        )
        context.insert(custom)
        try context.save()

        let fetched = try context.fetch(FetchDescriptor<ChatSkill>())
        let saved = try #require(fetched.first { $0.name == "custom-review" })
        #expect(saved.title == "我的审查")
        #expect(saved.argumentNames == ["target", "style"])
        #expect(saved.sortOrder == 42)
    }

    // MARK: - SkillExpander 参数展开

    @Test("$ARGUMENTS 替换完整原文并做 & < > XML 转义，且参数内的 $ 占位不被二次展开")
    func expandRawArgumentsAndXMLEscaping() {
        let out = SkillExpander.expand(
            template: "处理：$ARGUMENTS",
            argumentNames: [],
            args: "a < b & c > d $0 $ARGUMENTS"
        )
        #expect(out == "处理：a &lt; b &amp; c &gt; d $0 $ARGUMENTS")
    }

    @Test("引号分词支持单双引号、连续空引号与未闭合引号")
    func tokenizeQuotes() {
        #expect(SkillExpander.tokenize(#"fix "login error" 'slow path' plain"#) == ["fix", "login error", "slow path", "plain"])
        #expect(SkillExpander.tokenize(#"pre"mix value"post end"#) == ["premix valuepost", "end"])
        #expect(SkillExpander.tokenize(#"a "" '' b"#) == ["a", "", "", "b"])
        #expect(SkillExpander.tokenize(#"fix "unclosed rest here"#) == ["fix", "unclosed rest here"])
        #expect(SkillExpander.tokenize("   \n\t ") == [])
    }

    @Test("$0/$1 与 $ARGUMENTS[n] 位置参数越界给空串，互不干扰")
    func positionalPlaceholders() {
        let mixed = SkillExpander.expand(
            template: "0=$0;1=$1;2=$2;arg0=$ARGUMENTS[0];arg1=$ARGUMENTS[1];arg5=$ARGUMENTS[5];all=$ARGUMENTS",
            args: #"fix "login error""#
        )
        #expect(mixed == "0=fix;1=login error;2=;arg0=fix;arg1=login error;arg5=;all=fix \"login error\"")

        let multiDigit = SkillExpander.expand(template: "$10 / $1 / $0abc", args: "a b c d e f g h i j k")
        #expect(multiDigit == "k / b / $0abc", "$10 不被 $1 截断，$0abc 因后接字母不当作 $0")

        let quoteTokens = SkillExpander.expand(template: "<$0> <$1>", args: #"fix "login error""#)
        #expect(quoteTokens == "<fix> <login error>")
    }

    @Test("$<name> 命名参数按 argumentNames 映射，未声明或词内粘连不替换，插入值不二次展开")
    func namedArguments() {
        let out = SkillExpander.expand(
            template: "语言=$lang，风格=$style，重复=$style，未声明=$other，粘连=$language，前缀=$style-x",
            argumentNames: ["lang", "style"],
            args: "$style BOLD concise"
        )
        // tokenize("$style BOLD concise") -> ["$style", "BOLD", "concise"]；$lang 展开的 "$style" 不能再被当成占位符二次替换
        #expect(out == "语言=$style，风格=BOLD，重复=BOLD，未声明=$other，粘连=$language，前缀=BOLD-x")

        let oob = SkillExpander.expand(template: "[$a][$b]", argumentNames: ["a", "b"], args: "only")
        #expect(oob == "[only][]")
    }

    @Test("无占位符且 args trim 非空时末尾追加 ARGUMENTS；空参数不追加；有占位符空参数也不追加")
    func fallbackAppendAndEmptyArgs() {
        let appended = SkillExpander.expand(template: "解释这段代码", argumentNames: [], args: "a < b & c")
        #expect(appended == "解释这段代码\n\nARGUMENTS: a &lt; b &amp; c")

        let blankArgs = SkillExpander.expand(template: "解释这段代码", argumentNames: [], args: "  \n ")
        #expect(blankArgs == "解释这段代码", "args trim 为空不追加 ARGUMENTS")

        let placeholderEmpty = SkillExpander.expand(template: "参数：[$0][$ARGUMENTS]", argumentNames: [], args: "")
        #expect(placeholderEmpty == "参数：[][]")
    }

    // MARK: - 内置技能模板与 Seed

    @Test("9 个内置种子齐全，固定英文 slug 不重复，关键改编要素与自建模板要素完整")
    func builtInSeedCatalogQuality() throws {
        let seeds = BuiltInSkills.seeds
        #expect(seeds.count == 9)
        let names = seeds.map(\.name)
        #expect(Set(names).count == 9, "内置 name slug 必须唯一")
        #expect(names.allSatisfy { !$0.isEmpty && $0.range(of: "^[a-z0-9-]+$", options: .regularExpression) != nil })
        #expect(seeds.allSatisfy { !$0.emoji.isEmpty && !$0.summary.isEmpty && !$0.title.isEmpty })

        func seed(named name: String) throws -> BuiltInSkills.Seed {
            try #require(seeds.first { $0.name == name })
        }

        let goal = try seed(named: "write-goal")
        #expect(goal.title == "把需求说清楚")
        for key in ["终态", "证据", "边界", "循环", "停止", "草稿"] {
            #expect(goal.bodyTemplate.contains(key), "write-goal 缺少要素：\(key)")
        }

        let review = try seed(named: "review-pr")
        #expect(review.title == "代码/方案审查")
        #expect(review.bodyTemplate.contains("$ARGUMENTS"))
        for key in ["改动前", "默认值翻转", "分支顺序", "兼容", "严重度", "证据", "lint", "风格", "最多"] {
            #expect(review.bodyTemplate.contains(key), "review-pr 缺少要素：\(key)")
        }

        let translate = try seed(named: "translate-docs")
        #expect(translate.title == "技术翻译/润色")
        #expect(translate.bodyTemplate.contains("$0"))
        for key in ["命令", "参数", "路径", "配置键", "限定词", "可能", "建议", "术语", "默认中英互译"] {
            #expect(translate.bodyTemplate.contains(key), "translate-docs 缺少要素：\(key)")
        }

        let expectedTitles: Set<String> = [
            "把需求说清楚", "代码/方案审查", "技术翻译/润色",
            "深度调研提纲", "长文/论文精读", "代码解释", "SQL/正则生成", "文案润色", "头脑风暴",
        ]
        #expect(Set(seeds.map(\.title)) == expectedTitles)

        // 自建 6 个的具体要素（通过标题定位 slug）
        func byTitle(_ title: String) throws -> BuiltInSkills.Seed {
            try #require(seeds.first { $0.title == title })
        }
        let research = try byTitle("深度调研提纲")
        for key in ["核心问题", "关键假设", "验证路径", "关键词"] {
            #expect(research.bodyTemplate.contains(key), "深度调研提纲缺 \(key)")
        }
        let reading = try byTitle("长文/论文精读")
        for key in ["结构化摘要", "核心论点", "证据", "局限", "3 个问题"] {
            #expect(reading.bodyTemplate.contains(key), "长文/论文精读缺 \(key)")
        }
        let explain = try byTitle("代码解释")
        for key in ["一句话", "核心逻辑", "边界条件", "坑"] {
            #expect(explain.bodyTemplate.contains(key), "代码解释缺 \(key)")
        }
        let sql = try byTitle("SQL/正则生成")
        for key in ["方言", "假设", "逐段解释", "样例", "误匹配"] {
            #expect(sql.bodyTemplate.contains(key), "SQL/正则生成缺 \(key)")
        }
        let polish = try byTitle("文案润色")
        for key in ["原意", "事实", "精简版", "感染力", "修改"] {
            #expect(polish.bodyTemplate.contains(key), "文案润色缺 \(key)")
        }
        let brainstorm = try byTitle("头脑风暴")
        for key in ["约束", "假设", "新颖", "可行", "推荐"] {
            #expect(brainstorm.bodyTemplate.contains(key), "头脑风暴缺 \(key)")
        }

        // 所有内置模板都能正常展开非空文本且不残留未闭合异常
        for item in seeds {
            let expanded = SkillExpander.expand(template: item.bodyTemplate, argumentNames: item.argumentNames, args: "示例参数A 示例参数B")
            #expect(expanded.count > 100, "\(item.name) 模板内容过短像占位水稿")
            #expect(!expanded.contains("$ARGUMENTS["), "\(item.name) 的数组占位符未被替换")
        }
    }

    @Test("seedIfNeeded 幂等、重跑不覆盖用户编辑、缺失内置补种、不动自建技能")
    func seedIdempotencyAndUserEdits() throws {
        let context = try makeCleanSkillContext()

        try BuiltInSkills.seedIfNeeded(in: context)
        try BuiltInSkills.seedIfNeeded(in: context)

        var builtIns = try context.fetch(FetchDescriptor<ChatSkill>()).filter(\.isBuiltIn)
        #expect(builtIns.count == 9, "跑两次 seed 内置数量不翻倍，实际 \(builtIns.count)")
        #expect(Set(builtIns.map(\.name)).count == 9)

        // 用户修改内置模板与启停状态 + 自建一个同名冲突风险外的技能
        let target = try #require(builtIns.first { $0.name == "review-pr" })
        target.bodyTemplate = "用户自己改过的审查模板 $ARGUMENTS"
        target.title = "用户改过的标题"
        target.enabled = false
        let custom = ChatSkill(name: "my-own", title: "自建技能", bodyTemplate: "自建正文", sortOrder: 99)
        context.insert(custom)
        try context.save()

        try BuiltInSkills.seedIfNeeded(in: context)

        builtIns = try context.fetch(FetchDescriptor<ChatSkill>()).filter(\.isBuiltIn)
        #expect(builtIns.count == 9)
        let stillTarget = try #require(builtIns.first { $0.name == "review-pr" })
        #expect(stillTarget.bodyTemplate == "用户自己改过的审查模板 $ARGUMENTS", "重跑 seed 绝不覆盖用户改过的 body")
        #expect(stillTarget.title == "用户改过的标题")
        #expect(stillTarget.enabled == false, "重跑 seed 不覆盖用户停用状态")
        let allNow = try context.fetch(FetchDescriptor<ChatSkill>())
        #expect(allNow.count == 10, "用户自建技能保留，总数 10")

        // 删掉一个内置，seed 只补缺失的那个
        context.delete(try #require(builtIns.first { $0.name == "translate-docs" }))
        try context.save()
        try BuiltInSkills.seedIfNeeded(in: context)
        let afterRestore = try context.fetch(FetchDescriptor<ChatSkill>()).filter(\.isBuiltIn)
        #expect(afterRestore.count == 9)
        #expect(afterRestore.contains { $0.name == "translate-docs" })
    }

    // MARK: - ChatStore 发送管线集成

    @Test("ChatStore 自动补齐内置种子；选中 skill 发送后模型收到 <skill-loaded> 展开正文，落库原文与 badge，发完清空 activeSkill")
    func chatStoreSendsSkillExpandedPromptAndPersistsOriginal() async throws {
        let context = try makeCleanSkillContext()
        let defaults = try isolatedDefaults()
        final class Box {
            var questions: [String] = []
        }
        let box = Box()
        let store = ChatStore(
            modelContext: context,
            runtime: RuntimeStore(),
            stream: { question, _, _, _, _ in
                box.questions.append(question)
                return Self.textStream("按技能审查完成")
            },
            defaults: defaults
        )
        store.reload()

        // ChatStore 初始化自动种入内置技能，UI 开箱即可用
        let seeded = try context.fetch(FetchDescriptor<ChatSkill>()).filter(\.isBuiltIn)
        #expect(seeded.count == 9, "ChatStore 初始化应自动补齐内置技能种子")

        let skill = ChatSkill(
            name: "custom-code-review",
            emoji: "🔍",
            title: "代码/方案审查",
            summary: "测试用审查技能",
            bodyTemplate: "审查指令：重点看并发安全。\n代码如下：\n$ARGUMENTS",
            argumentNames: [],
            isBuiltIn: false,
            sortOrder: 50
        )
        context.insert(skill)
        try context.save()

        store.activeSkill = skill
        #expect(store.activeSkill?.name == "custom-code-review")

        let userInput = "func a() { return 1 < 2 && 3 > 1 }"
        await store.send(userInput)

        #expect(box.questions.count == 1)
        let q = try #require(box.questions.first)
        #expect(q.contains("<skill-loaded name=\"custom-code-review\">"), "模型收到带 name 属性的 <skill-loaded> 标签")
        #expect(q.contains("</skill-loaded>"))
        #expect(q.contains("审查指令：重点看并发安全。"), "展开后的技能正文进入 prompt")
        #expect(q.contains("1 &lt; 2 &amp;&amp; 3 &gt; 1"), "模板内展开的参数做了 XML 转义")
        #expect(q.hasSuffix(userInput), "用户本轮原始输入保留在末尾（实际：\(q.suffix(80))）")
        #expect(q.contains("<system-reminder>"), "C1 的日期 reminder 仍然注入")
        #expect(q.components(separatedBy: "<skill-loaded").count - 1 == 1, "<skill-loaded> 只出现一次")

        let userMessages = store.messages.filter { $0.role == .user }
        let storedUser = try #require(userMessages.last)
        #expect(storedUser.content == userInput, "落库 content 是用户原始输入，不含技能模板")
        #expect(storedUser.skillBadge == skill.title, "skillBadge 记录技能 title")
        #expect(!storedUser.content.contains("<skill-loaded"))
        #expect(store.messages.last?.role == .assistant)
        #expect(store.messages.last?.content == "按技能审查完成")
        #expect(store.activeSkill == nil, "单次发送完成后 activeSkill 自动清空")

        // 第二轮不再自动带技能，且历史里的上一轮用户消息也不含 <skill-loaded>（不会重复套娃或污染上下文）
        await store.send("第二轮普通追问")
        #expect(box.questions.count == 2)
        let q2 = box.questions[1]
        #expect(!q2.contains("<skill-loaded"), "下一轮未选技能时不带 <skill-loaded>，也不把上一轮的 skill 拼进去")
        #expect(!q2.contains("审查指令：重点看并发安全"), "上一轮的展开正文不串进下一轮 question")

        let history = store.recentTurns()
        #expect(history.contains { $0.content.contains(userInput) }, "C1 历史组装仍包含上一轮用户原文")
        #expect(!history.contains { $0.content.contains("<skill-loaded") }, "历史重放不携带 <skill-loaded> 标签")
    }

    @Test("显式 send(skill:) 参数、无占位符技能追加 ARGUMENTS、空用户输入补默认提示")
    func sendWithExplicitSkillAndEmptyInput() async throws {
        let context = try makeCleanSkillContext()
        let defaults = try isolatedDefaults()
        final class Box { var questions: [String] = [] }
        let box = Box()
        let store = ChatStore(
            modelContext: context,
            runtime: RuntimeStore(),
            stream: { question, _, _, _, _ in
                box.questions.append(question)
                return Self.textStream("好")
            },
            defaults: defaults
        )
        store.reload()

        let noPlaceholder = ChatSkill(
            name: "custom-explain",
            title: "代码解释",
            bodyTemplate: "请用一句话先概括，再分步讲核心逻辑。",
            argumentNames: []
        )
        await store.send("Swift 闭包捕获列表", skill: noPlaceholder)
        #expect(box.questions.count == 1)
        #expect(box.questions[0].contains("ARGUMENTS: Swift 闭包捕获列表"), "无占位模板由 expand 自动追加 ARGUMENTS")
        #expect(store.messages.filter { $0.role == .user }.last?.content == "Swift 闭包捕获列表")
        #expect(store.messages.filter { $0.role == .user }.last?.skillBadge == "代码解释")

        let argSkill = ChatSkill(name: "custom-empty", title: "把需求说清楚", bodyTemplate: "目标意图：$ARGUMENTS")
        await store.send("   ", skill: argSkill)
        #expect(box.questions.count == 2, "带 skill 时空输入也允许发送（给默认提示语）")
        #expect(box.questions[1].contains("<skill-loaded"))
        #expect(box.questions[1].contains("请按此技能开始"), "空 text 时给模型非空默认提示语")
        let lastUser = try #require(store.messages.filter { $0.role == .user }.last)
        #expect(lastUser.skillBadge == "把需求说清楚")
        #expect(!lastUser.content.contains("<skill-loaded"))
    }

    @Test("上下文溢出重试仍固定使用本轮 skill 快照展开正文，且 <skill-loaded> 不套娃、activeSkill 清空")
    func overflowRetryKeepsSkillSnapshotWithoutNesting() async throws {
        let context = try makeCleanSkillContext()
        let defaults = try isolatedDefaults()
        let cid = UUID()
        KimiConversationStore.select(cid, in: defaults)
        // 预置一段历史，让溢出后压缩+缩减预算能真实改变 history payload（符合 C1 不原样重发守卫）
        for i in 0..<8 {
            let u = KimiChatMessage(
                role: .user,
                content: "第\(i)轮历史问题：" + String(repeating: "背景上下文细节描述。", count: 60),
                createdAt: Date(timeIntervalSince1970: 1_000 + Double(i * 2)),
                conversationID: cid
            )
            let a = KimiChatMessage(
                role: .assistant,
                content: "第\(i)轮历史回答：" + String(repeating: "对应结论与分析过程。", count: 60),
                createdAt: Date(timeIntervalSince1970: 1_001 + Double(i * 2)),
                conversationID: cid
            )
            context.insert(u)
            context.insert(a)
        }
        try context.save()

        final class Box {
            var questions: [String] = []
        }
        let box = Box()
        let store = ChatStore(
            modelContext: context,
            runtime: RuntimeStore(),
            stream: { question, _, _, _, _ in
                box.questions.append(question)
                if box.questions.count == 1 {
                    throw LlmException("mock", "maximum context length exceeded", statusCode: 400)
                }
                return Self.textStream("溢出恢复后的回答")
            },
            defaults: defaults,
            compactionRunner: { _, _, _ in "溢出压缩后的前情摘要" },
            contextLimitProvider: { 64_000 }
        )
        store.reload()

        let skill = ChatSkill(
            name: "overflow-skill",
            title: "SQL/正则生成",
            bodyTemplate: "SQL 生成规则正文：先确认方言假设。\n需求：$ARGUMENTS"
        )
        store.activeSkill = skill
        await store.send("按月统计活跃用户数")

        #expect(box.questions.count == 2, "溢出后重发了一次，实际调用 \(box.questions.count) 次")
        for q in box.questions {
            #expect(q.contains("<skill-loaded name=\"overflow-skill\">"))
            #expect(q.contains("SQL 生成规则正文：先确认方言假设。"), "溢出重发不丢失技能展开正文")
            #expect(q.contains("按月统计活跃用户数"))
            #expect(q.components(separatedBy: "<skill-loaded").count - 1 == 1, "重发不重复包裹 <skill-loaded>")
        }
        #expect(store.activeSkill == nil)
        #expect(store.messages.filter { $0.role == .user }.last?.content == "按月统计活跃用户数")
        #expect(store.messages.filter { $0.role == .user }.last?.skillBadge == "SQL/正则生成")
        #expect(store.messages.last?.content == "溢出恢复后的回答")
        #expect(store.messages.filter { $0.role == .failure }.isEmpty, "自救成功不留失败气泡")
    }

    @Test("锁屏退后台中断后回前台恢复重发：同一轮技能展开不丢失、用户消息不重复落库")
    func backgroundResumeKeepsSkillSnapshot() async throws {
        let context = try makeCleanSkillContext()
        let defaults = try isolatedDefaults()
        final class Box {
            var questions: [String] = []
        }
        let box = Box()
        let store = ChatStore(
            modelContext: context,
            runtime: RuntimeStore(),
            stream: { question, _, _, _, _ in
                box.questions.append(question)
                if box.questions.count == 1 {
                    return AsyncThrowingStream { continuation in
                        let task = _Concurrency.Task {
                            do {
                                try await _Concurrency.Task.sleep(for: .seconds(20))
                                continuation.finish()
                            } catch {
                                continuation.finish(throwing: error)
                            }
                        }
                        continuation.onTermination = { _ in task.cancel() }
                    }
                }
                return Self.textStream("回前台恢复的回答")
            },
            defaults: defaults,
            contextLimitProvider: { 128_000 }
        )
        store.reload()

        let skill = ChatSkill(
            name: "resume-skill",
            title: "文案润色",
            bodyTemplate: "润色规则：提供精简版和感染力版。\n原文：$ARGUMENTS"
        )
        store.activeSkill = skill

        let sendTask = _Concurrency.Task { await store.send("原稿一句话") }
        try await waitUntil { box.questions.count == 1 && store.isSending }

        store.setAppActive(false)
        try await waitUntil(timeout: 3) { !store.isSending }
        await sendTask.value

        store.setAppActive(true)
        try await waitUntil(timeout: 3) { box.questions.count >= 2 && !store.isSending && store.messages.contains { $0.role == .assistant && $0.content == "回前台恢复的回答" } }

        #expect(box.questions.count == 2, "恢复只重发一次，实际 \(box.questions.count)")
        for q in box.questions {
            #expect(q.contains("<skill-loaded name=\"resume-skill\">"))
            #expect(q.contains("润色规则：提供精简版和感染力版。"))
            #expect(q.components(separatedBy: "<skill-loaded").count - 1 == 1)
        }
        let cid = store.conversationID
        let predicate = #Predicate<KimiChatMessage> { $0.conversationID == cid }
        let storedUsers = try context.fetch(FetchDescriptor<KimiChatMessage>(predicate: predicate)).filter { $0.role == .user }
        #expect(storedUsers.filter { $0.content == "原稿一句话" }.count == 1, "后台恢复重发不重复落用户消息")
        #expect(storedUsers.first { $0.content == "原稿一句话" }?.skillBadge == "文案润色")
        #expect(store.messages.filter { $0.role == .failure }.isEmpty)
    }

    // MARK: - 测试辅助

    private func makeCleanSkillContext() throws -> ModelContext {
        let context = try TestStore.freshContext()
        for skill in try context.fetch(FetchDescriptor<ChatSkill>()) {
            context.delete(skill)
        }
        for summary in try context.fetch(FetchDescriptor<ChatContextSummary>()) {
            context.delete(summary)
        }
        try context.save()
        return context
    }

    private func isolatedDefaults() throws -> UserDefaults {
        let defaults = try #require(UserDefaults(suiteName: "local-chat-skills-\(UUID().uuidString)"))
        KimiConversationStore.startNew(in: defaults)
        return defaults
    }

    private static func textStream(_ text: String) -> AsyncThrowingStream<LlmStreamEvent, Error> {
        AsyncThrowingStream { continuation in
            continuation.yield(.textDelta(text))
            continuation.yield(.done(LlmStreamDone()))
            continuation.finish()
        }
    }

    private func waitUntil(
        timeout: TimeInterval = 3,
        _ condition: () -> Bool
    ) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition(), Date() < deadline {
            try await _Concurrency.Task.sleep(for: .milliseconds(20))
        }
        #expect(condition(), "等待条件超时")
    }
}
