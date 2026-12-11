# 原生聊天流（MarkdownUI）实施计划

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 把聊天流从 WKWebView 换回 SwiftUI 原生渲染，用 MarkdownUI 承接 GFM，并修好流式节流、解析缓存与贴底滚动，然后删除整套 Web 实现。

**Architecture:** `ChatStore` 用 `StreamTextBuffer` 把 token 频率的更新合并到约 80ms 一次；`ChatTranscript` 用 `ScrollView` + `LazyVStack`，由纯状态机 `ScrollFollowController` 决定是否贴底；助手消息经 `MarkdownContentCache` 预解析后交给 MarkdownUI 渲染，主题、代码块卡片和点击加载的图片由本地组件提供。

**Tech Stack:** SwiftUI、SwiftData、Swift Testing、MarkdownUI 2.4.1、Highlightr 2.3.0、XcodeGen。

**Spec:** `docs/superpowers/specs/2026-12-02-native-chat-transcript-design.md`

## Global Constraints

- 最低 iOS 17.0；Swift 5；iPhone 竖屏（`TARGETED_DEVICE_FAMILY: "1"`）。
- 依赖固定：`MarkdownUI` 2.4.1，`Highlightr` 2.3.0；SPM 走 SSH（全局 `insteadOf` 已配好）。
- 流式 UI 刷新间隔固定 0.08s（最多 12.5Hz）。
- 模型输出里的远程图片默认不发请求；块级点击后加载，行内转链接。
- 不改变 `ChatStore` 的请求、搜索、持久化语义，只改流式文本的发布节奏。
- 不改 `ChatComposer`、工具栏、设置面板。
- 注释与 UI 文案用中文，跟随现有代码风格；提交信息用 conventional commit。
- 最终仓库里不能再有 `ChatWebTranscript`、`web/`、`Transcript*` 桥接代码。

## Review Focus

1. 流式生成时用户上滑阅读：不应被拽回底部，离开底部后出现「回到底部」，点按才回底。
2. 超长消息、长代码块、宽表格：布局不撑破屏幕，滚动不卡；超过 8KB 的代码不跑高亮。
3. 停止生成或模型空回复：已收内容保留、不出现空消息、草稿清空。
4. 模型输出里的行内图片与代码块内的图片语法：不误改写代码块，行内图片不自动请求。
5. 联网搜索阶段：只显示「正在联网搜索…」，不提前显示「正在生成…」。
6. 切换会话 / 开新会话：打开即停在底部，解析缓存不串会话。
7. 切换深色模式或动态字号：代码块颜色与字号跟着更新。

---

### Task 1: 接入 MarkdownUI 与 Highlightr

**Files:**
- Modify: `project.yml`

**Interfaces:**
- Produces: `import MarkdownUI`、`import Highlightr` 在 App 与测试目标可用。

- [ ] **Step 1: 在 `project.yml` 增加包**

`packages:` 下追加：

```yaml
  MarkdownUI:
    url: ssh://git@github.com/gonzalezreal/swift-markdown-ui.git
    exactVersion: "2.4.1"
  Highlightr:
    url: ssh://git@github.com/raspu/Highlightr.git
    exactVersion: "2.3.0"
```

`Feral` target 的 `dependencies:` 下追加：

```yaml
      - package: MarkdownUI
        product: MarkdownUI
      - package: Highlightr
        product: Highlightr
```

- [ ] **Step 2: 重新生成工程并编译**

Run: `make generate && make build`

Expected: 两行输出后编译成功，无 `Missing package product` 或 clone 失败。

- [ ] **Step 3: 提交**

```bash
git add project.yml
git commit -m "build: 接入 MarkdownUI 与 Highlightr"
```

---

### Task 2: 流式发布缓冲

**Files:**
- Create: `Feral/Features/Chat/StreamTextBuffer.swift`
- Test: `FeralTests/StreamTextBufferTests.swift`

**Interfaces:**
- Produces:

```swift
struct StreamTextBuffer: Equatable {
    let interval: TimeInterval
    private(set) var text: String
    private(set) var reasoning: String
    private(set) var publishedText: String
    private(set) var publishedReasoning: String

    init(interval: TimeInterval = 0.08)
    mutating func append(text delta: String)
    mutating func append(reasoning delta: String)
    mutating func publishIfDue(at now: TimeInterval) -> Bool
    mutating func flush(at now: TimeInterval) -> Bool
    func publishDelay(at now: TimeInterval) -> TimeInterval?
    mutating func reset()
}
```

语义：`text` / `reasoning` 是累计全文；`publishIfDue` 在「有未发布内容」且（从未发布过或距上次发布 ≥ interval）时把累计值拷到 `published*` 并返回 true；`flush` 不看间隔；`publishDelay` 返回距离下次可发布的秒数（从未发布过返回 0，没有待发布内容返回 nil）。

- [ ] **Step 1: 写失败测试**

`FeralTests/StreamTextBufferTests.swift`：

```swift
import Testing

@testable import Feral

@Suite("流式文本缓冲")
struct StreamTextBufferTests {
    @Test("第一次追加立即发布")
    func firstAppendPublishesImmediately() {
        var buffer = StreamTextBuffer(interval: 0.08)
        buffer.append(text: "你")

        #expect(buffer.publishIfDue(at: 0))
        #expect(buffer.publishedText == "你")
        #expect(buffer.text == "你")
    }

    @Test("间隔内的追加合并到下一次发布")
    func appendsWithinIntervalCoalesce() {
        var buffer = StreamTextBuffer(interval: 0.08)
        buffer.append(text: "你")
        #expect(buffer.publishIfDue(at: 0))
        buffer.append(text: "好")

        #expect(!buffer.publishIfDue(at: 0.03))
        #expect(buffer.publishedText == "你")
        #expect(buffer.publishDelay(at: 0.03) == 0.05)
        #expect(buffer.publishIfDue(at: 0.081))
        #expect(buffer.publishedText == "你好")
    }

    @Test("强制发布不看间隔，正文和思考分开累积")
    func flushIgnoresInterval() {
        var buffer = StreamTextBuffer(interval: 0.08)
        buffer.append(text: "答案")
        buffer.append(reasoning: "先想")
        #expect(buffer.publishIfDue(at: 0))

        buffer.append(text: "更完整")
        buffer.append(reasoning: "再想")
        #expect(buffer.flush(at: 0.01))
        #expect(buffer.publishedText == "答案更完整")
        #expect(buffer.publishedReasoning == "先想再想")
    }

    @Test("没有新内容时不重复发布")
    func noPendingDoesNotPublish() {
        var buffer = StreamTextBuffer(interval: 0.08)
        #expect(!buffer.publishIfDue(at: 0))
        #expect(!buffer.flush(at: 0))
        #expect(buffer.publishDelay(at: 0) == nil)
    }

    @Test("reset 后下一段从空开始并立即发布")
    func resetStartsFresh() {
        var buffer = StreamTextBuffer(interval: 0.08)
        buffer.append(text: "旧")
        #expect(buffer.publishIfDue(at: 0))

        buffer.reset()
        #expect(buffer.text.isEmpty)
        #expect(buffer.publishedText.isEmpty)

        buffer.append(text: "新")
        #expect(buffer.publishIfDue(at: 0.01))
        #expect(buffer.publishedText == "新")
    }
}
```

- [ ] **Step 2: 确认测试失败**

Run:

```bash
make generate
xcodebuild test -project Feral.xcodeproj -scheme Feral -configuration Debug \
  -destination 'platform=iOS Simulator,name=iPhone 17' \
  -derivedDataPath .build/DerivedData \
  -only-testing:FeralTests/StreamTextBufferTests
```

Expected: 编译失败，`cannot find 'StreamTextBuffer'`。

- [ ] **Step 3: 实现 `StreamTextBuffer`**

按 Interfaces 里的签名实现。内部状态：`lastPublish: TimeInterval?`、`hasPending: Bool`。`publishIfDue` 与 `flush` 共用私有的 `publish(at:)`；`append` 置 `hasPending = true`；`reset()` 清空四个字符串、`lastPublish` 和 `hasPending`。

- [ ] **Step 4: 确认测试通过**

Run: 同 Step 2 的命令。

Expected: `Test run with 5 tests passed`。

- [ ] **Step 5: 提交**

```bash
git add Feral/Features/Chat/StreamTextBuffer.swift FeralTests/StreamTextBufferTests.swift
git commit -m "feat(chat): 加流式发布缓冲"
```

---

### Task 3: 贴底跟随状态机

**Files:**
- Create: `Feral/Features/Chat/ScrollFollowController.swift`
- Test: `FeralTests/ScrollFollowControllerTests.swift`

**Interfaces:**
- Produces:

```swift
struct ScrollFollowController: Equatable {
    static let bottomThreshold: CGFloat  // 60
    private(set) var isFollowing: Bool   // 初始 true
    var showsJumpToBottom: Bool { get }  // == !isFollowing

    mutating func update(distanceToBottom: CGFloat)
    mutating func contentGrew() -> Bool  // 返回是否需要滚到底
    mutating func userDidSend()
    mutating func reset()
}
```

`update` 在 `distanceToBottom <= bottomThreshold` 时把 `isFollowing` 置 true，否则置 false。

- [ ] **Step 1: 写失败测试**

`FeralTests/ScrollFollowControllerTests.swift`：

```swift
import Testing

@testable import Feral

@Suite("贴底跟随")
struct ScrollFollowControllerTests {
    @Test("默认跟随，内容增长时要求贴底")
    func startsFollowing() {
        let controller = ScrollFollowController()

        #expect(controller.isFollowing)
        #expect(controller.showsJumpToBottom == false)
    }

    @Test("上滑离底后不跟随，也不要求滚动")
    func detachesWhenScrolledAway() {
        var controller = ScrollFollowController()
        controller.update(distanceToBottom: 120)

        #expect(!controller.isFollowing)
        #expect(controller.contentGrew() == false)
        #expect(controller.showsJumpToBottom)
    }

    @Test("回到底部阈值内重新跟随")
    func reattachesNearBottom() {
        var controller = ScrollFollowController()
        controller.update(distanceToBottom: 120)
        controller.update(distanceToBottom: 30)

        #expect(controller.isFollowing)
        #expect(controller.contentGrew())
    }

    @Test("阈值边界算在底部")
    func thresholdIsInclusive() {
        var controller = ScrollFollowController()
        controller.update(distanceToBottom: ScrollFollowController.bottomThreshold)

        #expect(controller.isFollowing)
    }

    @Test("发送新消息强制回到跟随")
    func sendingForcesFollow() {
        var controller = ScrollFollowController()
        controller.update(distanceToBottom: 400)
        controller.userDidSend()

        #expect(controller.isFollowing)
        #expect(controller.contentGrew())
    }

    @Test("切会话重置为跟随")
    func resetForConversation() {
        var controller = ScrollFollowController()
        controller.update(distanceToBottom: 400)
        controller.reset()

        #expect(controller.isFollowing)
    }
}
```

- [ ] **Step 2: 确认测试失败**

Run:

```bash
xcodebuild test -project Feral.xcodeproj -scheme Feral -configuration Debug \
  -destination 'platform=iOS Simulator,name=iPhone 17' \
  -derivedDataPath .build/DerivedData \
  -only-testing:FeralTests/ScrollFollowControllerTests
```

Expected: 编译失败，`cannot find 'ScrollFollowController'`。

- [ ] **Step 3: 实现 `ScrollFollowController`**

按 Interfaces 实现；`reset()` 与 `userDidSend()` 都把 `isFollowing` 置 true。

- [ ] **Step 4: 确认测试通过**

Run: 同 Step 2。

Expected: `Test run with 6 tests passed`。

- [ ] **Step 5: 提交**

```bash
git add Feral/Features/Chat/ScrollFollowController.swift FeralTests/ScrollFollowControllerTests.swift
git commit -m "feat(chat): 加贴底跟随状态机"
```

---

### Task 4: 图片预处理与 Markdown 解析缓存

**Files:**
- Create: `Feral/Features/Chat/MarkdownImagePreprocessor.swift`
- Create: `Feral/Features/Chat/MarkdownContentCache.swift`
- Test: `FeralTests/MarkdownImagePreprocessorTests.swift`
- Test: `FeralTests/MarkdownContentCacheTests.swift`

**Interfaces:**
- Produces:

```swift
enum MarkdownImagePreprocessor {
    static func process(_ markdown: String) -> String
}

@MainActor
final class MarkdownContentCache {
    init(parse: @escaping (String) -> MarkdownContent = { MarkdownContent(MarkdownImagePreprocessor.process($0)) })
    func content(for message: KimiChatMessage) -> MarkdownContent
    func retain(ids: Set<UUID>)
    var count: Int { get }
}
```

预处理规则：围栏代码块（``` 或 ~~~ 开头）内原样保留；独占一行的 `![alt](url)`（允许前后空白）原样保留给占位卡片；其余 `![alt](url)` 改写成 `[🖼 alt](url)`（alt 为空时用 `图片`）；非 `http` / `https` 的行内图片降级成纯文字 `alt`。缓存以 `message.id` 为 key，重复取用不重新解析。

- [ ] **Step 1: 写预处理的失败测试**

`FeralTests/MarkdownImagePreprocessorTests.swift`：

```swift
import Testing

@testable import Feral

@Suite("图片预处理")
struct MarkdownImagePreprocessorTests {
    @Test("独占一行的图片保持原样")
    func blockImageKept() {
        #expect(
            MarkdownImagePreprocessor.process("![图](https://e.com/a.png)")
                == "![图](https://e.com/a.png)"
        )
    }

    @Test("行内图片改成可点链接")
    func inlineImageBecomesLink() {
        #expect(
            MarkdownImagePreprocessor.process("看图 ![猫](https://e.com/c.png) 再说")
                == "看图 [🖼 猫](https://e.com/c.png) 再说"
        )
    }

    @Test("空 alt 用「图片」兜底")
    func emptyAltGetsFallback() {
        #expect(
            MarkdownImagePreprocessor.process("看 ![](https://e.com/c.png)")
                == "看 [🖼 图片](https://e.com/c.png)"
        )
    }

    @Test("围栏代码块里的图片语法不动")
    func fencedCodeUntouched() {
        let input = "```md\n![猫](https://e.com/c.png)\n```"
        #expect(MarkdownImagePreprocessor.process(input) == input)
    }

    @Test("非 http(s) 的行内图片降级为文字")
    func nonHTTPInlineBecomesText() {
        #expect(MarkdownImagePreprocessor.process("图 ![猫](ftp://e.com/c.png)") == "图 猫")
    }

    @Test("一行多张图片都改写")
    func multipleInlineImages() {
        #expect(
            MarkdownImagePreprocessor.process("![a](https://e.com/a.png) 和 ![b](https://e.com/b.png)")
                == "[🖼 a](https://e.com/a.png) 和 [🖼 b](https://e.com/b.png)"
        )
    }
}
```

- [ ] **Step 2: 写缓存的失败测试**

`FeralTests/MarkdownContentCacheTests.swift`：

```swift
import MarkdownUI
import Testing

@testable import Feral

@Suite("Markdown 解析缓存")
@MainActor
struct MarkdownContentCacheTests {
    @Test("同一条消息只解析一次")
    func parsesOncePerID() {
        var parsed: [String] = []
        let cache = MarkdownContentCache { text in
            parsed.append(text)
            return MarkdownContent(text)
        }
        let message = KimiChatMessage(role: .assistant, content: "**你好**")

        let first = cache.content(for: message)
        let second = cache.content(for: message)

        #expect(first == second)
        #expect(parsed.count == 1)
        #expect(cache.count == 1)
    }

    @Test("不同 id 即使内容相同也各自解析")
    func differentIDsParseSeparately() {
        var parsed = 0
        let cache = MarkdownContentCache { text in
            parsed += 1
            return MarkdownContent(text)
        }
        _ = cache.content(for: KimiChatMessage(role: .assistant, content: "同一段"))
        _ = cache.content(for: KimiChatMessage(role: .assistant, content: "同一段"))

        #expect(parsed == 2)
    }

    @Test("retain 丢掉不在当前会话里的缓存")
    func retainDropsStaleEntries() {
        let cache = MarkdownContentCache()
        let kept = KimiChatMessage(role: .assistant, content: "留下")
        let dropped = KimiChatMessage(role: .assistant, content: "丢掉")
        _ = cache.content(for: kept)
        _ = cache.content(for: dropped)

        cache.retain(ids: [kept.id])

        #expect(cache.count == 1)
    }
}
```

- [ ] **Step 3: 确认测试失败**

Run:

```bash
xcodebuild test -project Feral.xcodeproj -scheme Feral -configuration Debug \
  -destination 'platform=iOS Simulator,name=iPhone 17' \
  -derivedDataPath .build/DerivedData \
  -only-testing:FeralTests/MarkdownImagePreprocessorTests \
  -only-testing:FeralTests/MarkdownContentCacheTests
```

Expected: 编译失败，`cannot find 'MarkdownImagePreprocessor'` / `'MarkdownContentCache'`。

- [ ] **Step 4: 实现预处理与缓存**

预处理用逐行扫描 + `NSRegularExpression`（图片模式 `!\[([^\]]*)\]\(([^)\s]+)\)`，块级判定用 `trimmed` 整行匹配同一模式）；缓存用 `[UUID: MarkdownContent]`，`retain` 过滤字典。

- [ ] **Step 5: 确认测试通过**

Run: 同 Step 3。

Expected: `Test run with 9 tests passed`（6 + 3）。

- [ ] **Step 6: 提交**

```bash
git add Feral/Features/Chat/MarkdownImagePreprocessor.swift \
  Feral/Features/Chat/MarkdownContentCache.swift \
  FeralTests/MarkdownImagePreprocessorTests.swift \
  FeralTests/MarkdownContentCacheTests.swift
git commit -m "feat(chat): 预处理图片并缓存 Markdown 解析"
```

---

### Task 5: ChatStore 流式节流

**Files:**
- Modify: `Feral/Features/Chat/ChatStore.swift`
- Test: `FeralTests/ChatStoreIntegrationTests.swift`

**Interfaces:**
- Consumes: `StreamTextBuffer`（Task 2）。
- Produces: `streamingText` / `streamingReasoning` 最多每 0.08s 更新一次；流结束前最后一次内容完整。

- [ ] **Step 1: 改 `ChatStore` 的流式发布**

在 `ChatStore` 增加：

```swift
private var streamBuffer = StreamTextBuffer()
private var flushTask: _Concurrency.Task<Void, Never>?
```

`ingest(_:)` 改为只往 `streamBuffer` 追加，并调用 `publishStreamingIfDue()`；`publishStreamingIfDue()` 用 `Date.timeIntervalSinceReferenceDate` 作为 now，`publishIfDue` 为 true 时写回两个 `streaming*` 属性，然后按 `publishDelay(at:)` 起一个一次性 `Task.sleep`，到点 `flush(at:)` 并写回，然后清空 `flushTask`。

`clearStreamingState()` 里：取消 `flushTask`、置 nil、`streamBuffer.reset()`、`streamingText = ""`、`streamingReasoning = ""`。

`send(...)` 里原来直接写 `streamingText = ""` / `streamingReasoning = ""` 的两行，换成调用同一个清理逻辑（可抽成 `beginStreaming()`），保证上一轮残留的 `flushTask` 不会把旧内容写回来。

`commitAnswer()` 与 `finishPartial()` 改为先 `streamBuffer.flush(at: now)` 并写回属性，再读 `streamingText`；保证落库内容包含最后一个未到发布时间的增量。

- [ ] **Step 2: 补联调用例**

在 `ChatStoreIntegrationTests` 追加：

```swift
@Test("流式结束后落库内容完整，草稿清空")
func finalFlushKeepsWholeAnswer() async throws {
    setenv("DEEPSEEK_BASE_URL", MockKimiServer.baseUrl, 1)
    defer { unsetenv("DEEPSEEK_BASE_URL") }
    let restoreProvider = MockKimiServer.pinDeepSeekProvider()
    defer { restoreProvider() }
    let restoreKey = MockKimiServer.stashKey()
    defer { restoreKey() }
    try CoachKeyStore.save("sk-mock", provider: .deepseek)

    let runtimeStore = RuntimeStore()
    runtimeStore.start()
    try await waitUntilBooted(runtimeStore)
    let store = try freshStore(runtimeStore: runtimeStore)

    await store.send("在吗")

    let reply = try #require(store.messages.last)
    #expect(reply.role == .assistant)
    #expect(reply.content.contains("（mock）收到了"))
    #expect(store.streamingText.isEmpty)
    #expect(store.isSending == false)
}
```

- [ ] **Step 3: 跑缓冲单测与联调**

Run:

```bash
make test-llm
```

Expected: 联调用例全绿；`streamingText` 清空、回复完整。

- [ ] **Step 4: 提交**

```bash
git add Feral/Features/Chat/ChatStore.swift FeralTests/ChatStoreIntegrationTests.swift
git commit -m "perf(chat): 流式文本按 80ms 合并刷新"
```

---

### Task 6: 原生 Markdown 主题、代码块与图片占位

**Files:**
- Create: `Feral/Features/Chat/FeralMarkdownTheme.swift`
- Create: `Feral/Features/Chat/CodeHighlightCache.swift`
- Create: `Feral/Features/Chat/CodeBlockCard.swift`
- Create: `Feral/Features/Chat/RemoteImageCard.swift`
- Test: `FeralTests/CodeHighlightCacheTests.swift`
- Test: `FeralTests/RemoteImagePolicyTests.swift`

**Interfaces:**
- Produces:

```swift
enum FeralMarkdownTheme {
    static let theme: Theme  // MarkdownUI.Theme
}

@MainActor
final class CodeHighlightCache {
    static let maxCodeLength = 8_000
    init(highlight: @escaping (String, String?, Bool) async -> AttributedString? = CodeHighlightCache.highlightWithHighlightr)
    func cached(code: String, language: String?, isDark: Bool) -> AttributedString?
    func highlighted(code: String, language: String?, isDark: Bool) async -> AttributedString?
}

struct CodeBlockCard: View {
    init(configuration: CodeBlockConfiguration)
}

enum RemoteImagePolicy {
    static func canLoad(_ url: URL?) -> Bool  // 只允许 http / https
}

struct TapToLoadImageProvider: ImageProvider {
    func makeImage(url: URL?) -> some View
}

struct PlaceholderInlineImageProvider: InlineImageProvider {
    func image(with url: URL, label: String) async throws -> Image  // 固定返回 SF Symbol，不联网
}
```

- [ ] **Step 1: 写高亮缓存的失败测试**

`FeralTests/CodeHighlightCacheTests.swift`：

```swift
import Foundation
import Testing

@testable import Feral

@Suite("代码高亮缓存")
@MainActor
struct CodeHighlightCacheTests {
    @Test("同一组语言、内容、主题只高亮一次")
    func cachesByKey() async {
        var calls = 0
        let cache = CodeHighlightCache { _, _, _ in
            calls += 1
            return AttributedString("x")
        }

        _ = await cache.highlighted(code: "let a = 1", language: "swift", isDark: false)
        _ = await cache.highlighted(code: "let a = 1", language: "swift", isDark: false)

        #expect(calls == 1)
        #expect(cache.cached(code: "let a = 1", language: "swift", isDark: false) != nil)
    }

    @Test("换深浅色重新高亮")
    func themeIsPartOfKey() async {
        var calls = 0
        let cache = CodeHighlightCache { _, _, _ in
            calls += 1
            return AttributedString("x")
        }

        _ = await cache.highlighted(code: "let a = 1", language: "swift", isDark: false)
        _ = await cache.highlighted(code: "let a = 1", language: "swift", isDark: true)

        #expect(calls == 2)
    }

    @Test("超长代码直接跳过")
    func longCodeIsSkipped() async {
        var calls = 0
        let cache = CodeHighlightCache { _, _, _ in
            calls += 1
            return AttributedString("x")
        }
        let long = String(repeating: "a", count: CodeHighlightCache.maxCodeLength + 1)

        #expect(await cache.highlighted(code: long, language: "swift", isDark: false) == nil)
        #expect(calls == 0)
    }

    @Test("高亮失败返回 nil，不崩")
    func failureReturnsNil() async {
        let cache = CodeHighlightCache { _, _, _ in nil }

        #expect(await cache.highlighted(code: "x", language: "swift", isDark: false) == nil)
    }
}
```

- [ ] **Step 2: 写图片策略的失败测试**

`FeralTests/RemoteImagePolicyTests.swift`：

```swift
import Foundation
import Testing

@testable import Feral

@Suite("远程图片策略")
struct RemoteImagePolicyTests {
    @Test("http / https 允许点击加载")
    func httpAllowed() {
        #expect(RemoteImagePolicy.canLoad(URL(string: "https://e.com/a.png")))
        #expect(RemoteImagePolicy.canLoad(URL(string: "http://e.com/a.png")))
    }

    @Test("其它 scheme 与 nil 一律拒绝")
    func othersRejected() {
        #expect(!RemoteImagePolicy.canLoad(URL(string: "ftp://e.com/a.png")))
        #expect(!RemoteImagePolicy.canLoad(URL(string: "file:///tmp/a.png")))
        #expect(!RemoteImagePolicy.canLoad(nil))
    }
}
```

- [ ] **Step 3: 确认测试失败**

Run:

```bash
xcodebuild test -project Feral.xcodeproj -scheme Feral -configuration Debug \
  -destination 'platform=iOS Simulator,name=iPhone 17' \
  -derivedDataPath .build/DerivedData \
  -only-testing:FeralTests/CodeHighlightCacheTests \
  -only-testing:FeralTests/RemoteImagePolicyTests
```

Expected: 编译失败，找不到两个类型。

- [ ] **Step 4: 实现 `CodeHighlightCache`**

`cached` 只读缓存；`highlighted` 先查缓存，未命中且长度不超过 `maxCodeLength` 时 `await highlight(...)`，写回缓存并返回。`highlightWithHighlightr` 是 `nonisolated` 的默认实现：在 `Task.detached` 里新建 `Highlightr()`，`setTheme(to: isDark ? "atom-one-dark" : "xcode")`，`highlight(code, as: language ?? "plaintext")`，把结果的 `.font` 属性全部移除后转 `AttributedString`；任何一步失败返回 nil。缓存 key 为 `code + language + isDark`。

- [ ] **Step 5: 实现主题、代码块与图片占位**

- `FeralMarkdownTheme.theme`：基于 `Theme.basic`，用 `.text { FontSize(...) }` 等 DSL 设正文、标题字重、段落间距、链接色；`.blockquote` 左侧竖条 + 次要色；`.table` 设边框与交替行底色；`.codeBlock { CodeBlockCard(configuration: $0) }`。
- `CodeBlockCard`：语言标签 + 复制按钮（`UIPasteboard.general.string` + `UINotificationFeedbackGenerator().notificationOccurred(.success)`）+ `ScrollView(.horizontal)` 包等宽文本；`@Environment(\.colorScheme)` 选择高亮主题；用 `@State var highlighted: AttributedString?` 和 `.task(id: 内容 + 语言 + 深浅色)` 调 `CodeHighlightCache.highlighted`，加载中先显示纯文本；高亮返回 nil 时保持纯文本。字号用主题里的等宽字体，不写死。
- `RemoteImageCard` / `TapToLoadImageProvider`：`RemoteImagePolicy.canLoad` 为假时显示「不支持的图片地址」；为真时显示域名 + 「轻点加载」，点击后 `URLSession.shared.data(from:)` 加载，成功显示 `Image(uiImage:)` 并限制最大高度 320，失败显示「加载失败 · 重试」；用 `NSCache<NSURL, UIImage>` 缓存已加载图片。
- `PlaceholderInlineImageProvider.image(with:label:)` 固定返回 `Image(systemName: "photo")`，不发起请求；它是行内图片预处理漏网时的安全兜底。

- [ ] **Step 6: 确认测试通过**

Run: 同 Step 3。

Expected: `Test run with 6 tests passed`（4 + 2）。

- [ ] **Step 7: 提交**

```bash
git add Feral/Features/Chat/FeralMarkdownTheme.swift \
  Feral/Features/Chat/CodeHighlightCache.swift \
  Feral/Features/Chat/CodeBlockCard.swift \
  Feral/Features/Chat/RemoteImageCard.swift \
  FeralTests/CodeHighlightCacheTests.swift \
  FeralTests/RemoteImagePolicyTests.swift
git commit -m "feat(chat): 加原生 Markdown 主题、代码块与图片占位"
```

---

### Task 7: ChatTranscript 与 ChatView 接回原生

**Files:**
- Modify: `Feral/Features/Chat/ChatTranscript.swift`
- Modify: `Feral/Features/Chat/ChatView.swift`
- Modify: `Feral/Features/Chat/ChatFailureBanner.swift`（只在需要时恢复引用，不改内容）
- Modify: `project.yml`（把 `ChatTranscript.swift`、`ChatFailureBanner.swift` 移出 excludes）
- Create: `Feral/Features/Chat/TranscriptPresentation.swift`
- Test: `FeralTests/TranscriptPresentationTests.swift`

**Interfaces:**
- Consumes: `MarkdownContentCache`、`FeralMarkdownTheme.theme`、`TapToLoadImageProvider`、`ScrollFollowController`、`ChatFailureBanner`。
- Produces:

```swift
struct ChatTranscript: View {
    let conversationID: UUID
    let messages: [KimiChatMessage]
    let streamingText: String
    let streamingReasoning: String
    let isSending: Bool
    let isSearching: Bool
}

enum TranscriptPresentation {
    static func showsTypingIndicator(
        isSending: Bool,
        isSearching: Bool,
        hasStreamingText: Bool
    ) -> Bool  // isSending && !isSearching && !hasStreamingText
}
```

- [ ] **Step 1: 写展示规则的失败测试**

`FeralTests/TranscriptPresentationTests.swift`：

```swift
import Testing

@testable import Feral

@Suite("聊天流展示规则")
struct TranscriptPresentationTests {
    @Test("搜索阶段不显示正在生成")
    func hiddenWhileSearching() {
        #expect(!TranscriptPresentation.showsTypingIndicator(
            isSending: true, isSearching: true, hasStreamingText: false
        ))
    }

    @Test("生成开始且还没有正文时显示")
    func shownBeforeFirstToken() {
        #expect(TranscriptPresentation.showsTypingIndicator(
            isSending: true, isSearching: false, hasStreamingText: false
        ))
    }

    @Test("已有正文或没在发送时不显示")
    func hiddenOtherwise() {
        #expect(!TranscriptPresentation.showsTypingIndicator(
            isSending: true, isSearching: false, hasStreamingText: true
        ))
        #expect(!TranscriptPresentation.showsTypingIndicator(
            isSending: false, isSearching: false, hasStreamingText: false
        ))
    }
}
```

- [ ] **Step 2: 确认测试失败**

Run:

```bash
xcodebuild test -project Feral.xcodeproj -scheme Feral -configuration Debug \
  -destination 'platform=iOS Simulator,name=iPhone 17' \
  -derivedDataPath .build/DerivedData \
  -only-testing:FeralTests/TranscriptPresentationTests
```

Expected: 编译失败，找不到 `TranscriptPresentation`。

- [ ] **Step 3: 实现展示规则**

新建 `TranscriptPresentation`，按注释里的布尔表达式实现。

- [ ] **Step 4: 重写 `ChatTranscript`**

- `@State private var follow = ScrollFollowController()`、`@State private var cache = MarkdownContentCache()`。
- `ScrollView` + `LazyVStack(alignment: .leading, spacing: 16)`；助手消息全宽无气泡，用户消息右侧淡强调色气泡（`bubbleBackground(for:)`，最宽约 78%）。
- 助手消息：`Markdown(cache.content(for: message))`，套 `.markdownTheme(FeralMarkdownTheme.theme)`、`.markdownSoftBreakMode(.lineBreak)`；整段 transcript 套 `.markdownImageProvider(TapToLoadImageProvider())`、`.markdownInlineImageProvider(PlaceholderInlineImageProvider())` 与 `.textSelection(.enabled)`。
- 思考过程：`CollapsibleNote` + 纯 `Text`；搜索命中：`CollapsibleNote` + 现有行样式；附件：沿用现有 `attachmentsView`。
- 流式气泡：全宽，正文用 `Markdown(MarkdownContent(MarkdownImagePreprocessor.process(streamingText)))`；`TranscriptPresentation.showsTypingIndicator(...)` 为真时显示 `TypingIndicator`。
- 空会话：`messages.isEmpty && !isSending` 时居中显示「尽管问」。
- 滚动：底部 0 高度锚点 + `ScrollViewReader`；iOS 18+ 用 `.onScrollGeometryChange` 求 `contentSize.height - visibleRect.maxY` 喂给 `follow.update`；iOS 17 用顶部/底部 `GeometryReader` + `PreferenceKey` 算距离，只在跨越阈值时调用 `follow.update`。
- 内容变化时若 `follow.contentGrew()` 为真，用 `proxy.scrollTo(bottomID, anchor: .bottom)` 贴底且**不加动画**；`messages.count` 增加且最后一条是 `.user` 时调用 `follow.userDidSend()`；`conversationID` 变化时 `follow.reset()`、`cache.retain(ids:)` 并贴底。
- 非跟随时在右下角显示「回到底部」按钮，点按后恢复跟随并用 `.easeOut(duration: 0.25)` 滚到底。
- 键盘：`.scrollDismissesKeyboard(.interactively)`；键盘弹起时若仍在跟随，保持贴底。
- 链接：`.environment(\.openURL, OpenURLAction { url in ... })` 只放行 `http` / `https`。

- [ ] **Step 5: 改 `ChatView`**

把 `ChatWebTranscript(...)` 换成：

```swift
ChatTranscript(
    conversationID: store?.conversationID ?? UUID(),
    messages: store?.messages ?? [],
    streamingText: store?.streamingText ?? "",
    streamingReasoning: store?.streamingReasoning ?? "",
    isSending: store?.isSending ?? false,
    isSearching: store?.isSearching ?? false
)
```

在 `ChatComposer` 上方加回搜索行与失败横幅：

```swift
if store?.isSearching == true {
    HStack(spacing: 6) {
        ProgressView().controlSize(.mini)
        Text("正在联网搜索…").font(.caption).foregroundStyle(.secondary)
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(.horizontal, 20)
    .padding(.bottom, 6)
}
ChatFailureBanner(failure: store?.failure) { store?.dismissFailure() }
```

同时在 `project.yml` 的 excludes 中只保留 `Features/Chat/MarkdownText.swift` 与 `Core/Markdown/MarkdownParser.swift`（`ChatTranscript.swift`、`ChatFailureBanner.swift` 恢复编译）。

- [ ] **Step 6: 编译并跑测试**

Run: `make generate && make test`

Expected: 编译通过，`TranscriptPresentationTests` 全绿，其它已有用例不回归。

- [ ] **Step 7: 提交**

```bash
git add Feral/Features/Chat/ChatTranscript.swift \
  Feral/Features/Chat/ChatView.swift \
  Feral/Features/Chat/TranscriptPresentation.swift \
  FeralTests/TranscriptPresentationTests.swift \
  project.yml
git commit -m "feat(chat): 聊天流改回原生渲染"
```

---

### Task 8: 删除 WebView 栈与旧 Markdown 渲染

**Files:**
- Delete: `web/`（整目录）
- Delete: `Feral/Resources/ChatWeb/chat.html`
- Delete: `Feral/Features/Chat/ChatWebTranscript.swift`
- Delete: `Feral/Features/Chat/AttachmentSchemeHandler.swift`
- Delete: `Feral/Features/Chat/TranscriptSnapshot.swift`
- Delete: `Feral/Features/Chat/TranscriptCommandPump.swift`
- Delete: `Feral/Features/Chat/TranscriptSyncPlanner.swift`
- Delete: `Feral/Core/Markdown/MarkdownParser.swift`
- Delete: `Feral/Features/Chat/MarkdownText.swift`
- Delete: `FeralTests/ChatWebTranscriptResourceTests.swift`
- Delete: `FeralTests/AttachmentSchemeHandlerTests.swift`
- Delete: `FeralTests/TranscriptSnapshotTests.swift`
- Delete: `FeralTests/TranscriptCommandPumpTests.swift`
- Delete: `FeralTests/TranscriptSyncPlannerTests.swift`
- Delete: `FeralTests/TranscriptCommandEncodingTests.swift`
- Delete: `FeralTests/TranscriptProtocolFixtureTests.swift`
- Delete: `FeralTests/MarkdownParserTests.swift`
- Delete: `FeralTests/Fixtures/transcript-protocol.json`
- Modify: `project.yml`
- Modify: `Makefile`
- Modify: `README.md`

**Interfaces:**
- Consumes: Task 7 之后 `ChatTranscript` 已不引用旧渲染与 Web 桥接。
- Produces: 仓库只剩一套原生渲染。

- [ ] **Step 1: 确认备份分支存在**

Run: `git branch -r | grep backup/web-chat-transcript`

Expected: 输出 `origin/backup/web-chat-transcript`。没有就先停下来补建。

- [ ] **Step 2: 删除文件**

```bash
git rm -r web Feral/Resources/ChatWeb
rm -rf web   # node_modules 之类的未跟踪文件 git rm 不会处理
git rm Feral/Features/Chat/ChatWebTranscript.swift \
  Feral/Features/Chat/AttachmentSchemeHandler.swift \
  Feral/Features/Chat/TranscriptSnapshot.swift \
  Feral/Features/Chat/TranscriptCommandPump.swift \
  Feral/Features/Chat/TranscriptSyncPlanner.swift \
  Feral/Core/Markdown/MarkdownParser.swift \
  Feral/Features/Chat/MarkdownText.swift
git rm FeralTests/ChatWebTranscriptResourceTests.swift \
  FeralTests/AttachmentSchemeHandlerTests.swift \
  FeralTests/TranscriptSnapshotTests.swift \
  FeralTests/TranscriptCommandPumpTests.swift \
  FeralTests/TranscriptSyncPlannerTests.swift \
  FeralTests/TranscriptCommandEncodingTests.swift \
  FeralTests/TranscriptProtocolFixtureTests.swift \
  FeralTests/MarkdownParserTests.swift \
  FeralTests/Fixtures/transcript-protocol.json
```

- [ ] **Step 3: 清理 `project.yml`**

删掉 `sources.excludes` 整个块（四个文件都已删除），以及 `FeralTests` 对 `MarkdownParserTests.swift` 的 excludes。

- [ ] **Step 4: 清理 `Makefile` 与 `README.md`**

- `Makefile`：删 `WEB_DIR`、`WEB_DEPS`、`web` / `web-test` / `web-dev` / `web-check` 目标，`.PHONY` 里去掉对应名字，`build` / `test` / `install` 不再依赖 `web`。
- `README.md`：删「Web 聊天页（web/）开发与构建」整节；把流式/markdown 那一节改成「由 SwiftUI + MarkdownUI 原生渲染」；架构树去掉 `web/`、`ChatWeb/chat.html` 与 WebView 描述。

- [ ] **Step 5: 确认没有残留引用**

Run:

```bash
rg -n "ChatWeb|ChatWebTranscript|TranscriptSnapshot|TranscriptCommandPump|TranscriptSyncPlanner|transcript-protocol|MarkdownParser|MarkdownText|web-check" \
  Feral FeralTests project.yml Makefile README.md
```

Expected: 无输出（`docs/` 下的历史文档不算）。

- [ ] **Step 6: 全量测试**

Run: `make generate && make test`

Expected: 编译通过，全部用例通过。

- [ ] **Step 7: 提交**

```bash
git add -A
git commit -m "chore: 删除 WebView 聊天流与旧 Markdown 渲染"
```

---

### Task 9: 最终验证

**Files:** 无改动（只验证）。

- [ ] **Step 1: 跑全量测试**

Run: `make test`

Expected: `Executed … tests` 无失败项。

- [ ] **Step 2: 编译真机包**

Run: `make build`

Expected: 无编译错误。

- [ ] **Step 3: 真机手动清单**

Run: `make run`（需要已连接并解锁的 iPhone），逐项确认：

- 长回复流式：不闪、不卡、贴底；上滑后不被拽回；「回到底部」出现并能点回。
- 键盘弹起/收起、切会话、新会话、杀进程重启后都停在底部。
- 表格、引用、嵌套列表、任务列表、删除线显示正常。
- 代码块：高亮、横向滚动、复制、超长代码退化为纯文本。
- 深色/浅色、动态字号最大档、VoiceOver 顺序、长按选中复制。
- 块级图片：加载前不请求（看代理/断网），点按后显示，失败可重试；行内图片显示为链接并跳浏览器。
- 搜索阶段只显示「正在联网搜索…」，首个正文到达后出现生成中/流式气泡。
- 失败提示位置正确、可点掉；附件图片与文本文件正常显示。
- 停止生成保留已收内容；空回复不出现空气泡。

- [ ] **Step 4: 记录结果**

把手动清单里发现的问题写成后续 issue/提交；本次不隐藏任何未通过项。

---

## Self-Review

- 规格覆盖：依赖、缓存、节流、贴底、主题、代码块、图片、状态提示、删除 Web 栈、测试与验证均有对应任务。
- 类型一致性：`StreamTextBuffer`、`ScrollFollowController`、`MarkdownContentCache`、`CodeHighlightCache`、`TranscriptPresentation` 的签名在各任务中一致。
- 审查重点 1–7 分别由 Task 3、Task 6、Task 2/5、Task 4/6、Task 7、Task 3/4、Task 6 覆盖。
