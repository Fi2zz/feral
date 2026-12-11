# 新会话按钮随时可点并打断当前任务设计

- 日期：2026-12-09
- 状态：已确认方案，待实现
- 范围：`ChatView` 顶栏新会话按钮、`ChatStore` 发送与中断

## 意图

详情页的新会话按钮现在在生成或搜索时被禁用。用户想任何时候点它：点下去立刻得到一段全新会话，正在跑的生成或搜索直接打断，不等它跑完。

「新会话」是换一个新的 `conversationID` 的全新会话：空屏、零上下文，不是同一会话里的下一个 turn。

## 目标

- `ChatView` 的新会话按钮任何时候都可点，去掉禁用和半透明。
- 点击时中止当前发送任务：流式接收、联网搜索、搜索意图判断都停。
- 新会话使用新 id，`reload()` 后是空屏，`recentTurns()` 为空，模型上下文从零开始。
- 旧任务迟到的收尾不写库、不改新会话的 `isSending` / `isSearching` / 流式草稿。
- 旧会话只保留此前已经落库的消息，作为自己的历史留在列表里。
- 清掉 `pendingTurn`，避免回到前台时把旧问题自动重发进新会话。

## 非目标

- 不改输入框的停止按钮语义：仍然保留已收到的半截回答并标「已停止」。
- 不改列表页底部输入框的发送行为。
- 不改远程 Computer 的会话管理。
- 不新增会话实体，新会话仍是 `UserDefaults` 里换一个 UUID。

## 约束

- `startNewConversation()` 目前已经调 `stop()`，但 `stop()` 只取消 `inFlight`；`inFlight` 只包住收流阶段，搜索和意图判断的 `await` 取消不到。
- `record()` 落库使用调用当时的 `conversationID`。切到新会话后旧任务才收尾，会把失败提示、半截回答写进新会话。
- `isSending` / `isSearching` 是界面共享状态。旧任务收尾时无条件改它们，会把新会话正在发送的状态改掉。

## 方案

| 方案 | 取舍 |
|---|---|
| A. 整轮发送进入可取消任务 + `runGeneration` 世代校验（选定） | 搜索也能取消；旧任务迟到的回调被世代拦下；新会话状态不被污染 |
| B. 点击时先 `stop()` 再 `startNewConversation()` | 搜索仍停不干净；会短暂落一条「已停止」；迟到写库仍未解决 |
| C. 让旧任务在后台跑完 | 与「直接打断」相反，还会继续消耗请求 |

选定 A。

### 世代校验

- `ChatStore` 增加 `private var runGeneration = 0`，只在主线程读写。
- `send(...)` 开始时捕获 `run = runGeneration`，同时捕获 `conversationID` 作为这一轮的落库目标。
- 开新会话、切换会话、删除当前会话时 `runGeneration += 1` 并取消整个发送任务。
- 旧任务在每个收尾点检查 `run == runGeneration`；不等就静默返回，不落库、不改界面状态。
- 这是同步的过期票检查，不依赖取消是否及时生效。

### 取消范围

- `send` 的完整流程（记录用户消息、意图判断、搜索、收流）放进一个由 `ChatStore` 持有的任务；`stop()` / 中断都取消这个任务。
- 搜索闭包里的取消会正常抛出，搜索阶段中断不再落「联网搜索失败」。

### 落库目标

- `record` 系列接受可选的会话 id；本轮所有写入都落在发送开始时捕获的那段会话。
- 只有目标会话等于当前会话时才追加到 `messages`，避免旧内容出现在新会话屏幕上。

### 半截输出

- 打断后旧会话不补写半截回答，也不写「已停止」；用户是主动离开这一轮。
- 停止按钮仍走原来的 `finishPartial`，保留半截内容。

### 命名

- 输入框仍需要「生成或搜索中不能再发一句」的判断，把 `allowsStartingNewConversation` 改名为 `allowsSending`，只服务输入框。

## 结构

修改：

- `Feral/Features/Chat/ChatView.swift`
  - 新会话按钮去掉 `.disabled(!canStartNewConversation)` 和透明度。
  - 删除 `canStartNewConversation`。
- `Feral/Features/Chat/ChatStore.swift`
  - 新增 `runGeneration`、整轮发送任务、`abortTurn()`。
  - `startNewConversation()` / `switchTo()` / `deleteConversation()` 的当前会话分支改用 `abortTurn()`。
  - `record` / `recordFailure` / `finishPartial` / `commitAnswer` / `commitAgentAnswer` 支持目标会话与世代校验。
  - `stop()` 保留半截回答的语义不变。
  - `allowsStartingNewConversation` 改名 `allowsSending`。
- `Feral/Features/Chat/ChatComposerHost.swift`
  - 发送前判断改用 `ChatStore.allowsSending`。
- `FeralTests/ConversationTests.swift`
  - 原「生成或搜索中不允许开新会话」改为输入框的 `allowsSending` 断言。
- `FeralTests/ChatStoreIntegrationTests.swift`
  - 新增：搜索中开新会话 → 立即空屏、搜索静默中止、旧会话不出现失败提示、新会话不出现旧内容。
- `FeralUITests/ConversationListUITests.swift`
  - 新会话按钮不再等待 `isEnabled`，直接点击。

## 验证

- `make build` 通过。
- `ConversationTests`、`ChatStoreIntegrationTests`、`ChatInterruptionTests` 通过。
- 手工：生成中点新会话，立即空屏；旧会话里没有新会话的内容；新会话第一句请求历史为 0 条。
- 手工：搜索中点新会话，立即空屏；旧会话没有「联网搜索失败」。
- 手工：点停止按钮仍然保留半截回答和「已停止」。

## 已知限制

- 意图判断/搜索的底层请求可能已经发出，取消是协作式的；用户界面立即断开，但底层请求可能还要一会儿才真正结束。
- 点击新会话与发送任务启动之间的极短窗口不做额外处理；用户正常操作不会落进去。
