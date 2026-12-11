# DeepSeek Search 作为搜索主源

- 日期：2026-12-09
- 状态：待批准
- 规模：小改动

## 意图

现在的智能搜索依赖 Exa / Parallel 两家 MCP，都是免 Key 或共享额度的边缘通道：
一被限流或协议解析失败，整轮搜索就失败，用户只看到「所有搜索源都失败了」。
目标是让搜索**更稳**：加一条付费、普通 JSON、限速明确的 DeepSeek Search，放在最前面；
Exa 保留免 Key 兜底，Parallel 留作第三层。

## 目标

- DeepSeek Search 作为第一优先源；无 DeepSeek Key 时行为与现在完全一致。
- 复用已有的 DeepSeek Key（ASR/TTS 那把），不新增凭据、不新增设置项。
- DeepSeek 搜索结果里的 `summary` 给模型读，`snippet` 给 UI 折叠加，互不挤占。
- 主路径用 `need_content: true` 一次拿回正文，替掉「搜索 + 抓两条」的第二次请求。
- Exa → Parallel 的现有链路、子代理 `web_search`、失败提示文案都不变。

## 非目标

- 不改搜索意图判断（`SearchIntent`）、注入格式（`<search_results>` / `<page_contents>`）与落库结构。
- 不做并行竞速、不做自动重试；降级链本身就是重试。
- 不接 DeepSeek `fetch` 接口（当前没有「用户贴链接让模型读」的入口）。
- 不删除 MCP 层或 Exa / Parallel 的 Key 设置。
- 不把 DeepSeek 服务端「联网工具」接进聊天（聊天走 OpenCode Go，用不上）。

## 反目标

- 让 DeepSeek 变成单点：没有它时必须还能落到 Exa。
- 为了「稳定」把两三次串行调用拖成 60 秒以上：每一层都要有短超时。
- 把 `summary` 塞进 UI 折叠区：那会让每条结果变成一大段文字。

## 约束

- `Packages/DeepSeekTools` 是 Foundation-only、Swift 5 语言模式的本地包，只给结构化错误，
  中文文案留在 App 侧。
- DeepSeek Key 存在钥匙串 `com.fi2zz.feral.asr`，由「DeepSeek 语音」区维护。
- 接口：`POST https://api.deepseek.com/v1/tools/search`，Bearer 鉴权；
  `count` 1–50（默认 10），`need_content` 默认 false；计费按成功次数，无结果不计费。
- 429 / 5xx / 408 可重试；这里改为直接降级到下一家。

## 方案（已选）

**A. DeepSeek 第一，Exa 兜底，Parallel 第三（串行降级）**

- 有 DeepSeek Key 时先走它；空结果或抛错立刻走 Exa；再空/错走 Parallel。
- DeepSeek 一次请求带回正文，主路径少一跳。
- 好处：改动局部、免费兜底还在、出问题把 Key 清掉就回到现状。
- 代价：付费源，账户要有余额；最坏情况仍要串行等下一层（用短超时压住）。

**B. DeepSeek + Exa 并行竞速**（未选）
延迟最好，但会为被丢弃的请求付费，且要多写取消逻辑；当前痛点是「有没有结果」而不是「快几百毫秒」。

**C. DeepSeek 单源替换**（未选）
链路最简单，但没有免 Key 兜底，DeepSeek 一挂搜索就归零，与稳定性目标相反。

## 实现

### 包内：`DeepSeekSearch`

新增 `Packages/DeepSeekTools/Sources/DeepSeekTools/DeepSeekSearch.swift`：

- `DeepSeekSearchResult`（`Sendable`、`Equatable`）：`title` / `url` / `snippet` / `summary` /
  `content` / `siteName` / `date` / `authority` / `rerankScore`；缺失字段给空串或 `nil`。
- `DeepSeekToolsClient.search(_:count:needContent:)`：`POST v1/tools/search`，
  body 带 `query`、`count`、`ori_question`（同 query）、`need_content`；
  `timeoutInterval` 12 秒；响应超过 4 MB 按解码失败处理。
- `DeepSeekToolsError.Feature` 增加 `.search`；HTTP / 传输 / 解码错误沿用现有 `Kind`。
- App 侧 `DeepSeekVoiceErrorText` 的 `switch feature` 补 `.search` 分支（目前搜索错误只进
  `SearchGatewayError.allFailed`，不会直接展示，补上是为了编译完备）。

### App 侧：provider + 网关

- 新增 `Feral/Core/Search/DeepSeekSearchProvider.swift`：构造时传 Key，调用包内 `search`，
  映射成 `[SearchHit]` 与 `[FetchedPage]`：
  - `SearchHit` 用 `title` / `url` / `snippet`，并新增可选 `summary`；
  - `pages` 取前 `fetchCount`（2）条 `content` 非空的结果，按 `maxCharacters`（3000）截断。
- `SearchHit` 增加 `summary: String?`（可选，旧快照照常解码）。
- `SearchPrompt.resultsBlock` 优先用 `hit.summary ?? hit.snippet` 给模型；UI 仍显示 `snippet`。
- `SearchGateway`：
  - 初始化参数加 `deepSeekKey: String? = nil`（默认值保证旧调用点不改）；
  - 顺序改为 `deepSeek → exa → parallel`；无 Key 跳过第一家；
  - DeepSeek 分支不再调用 `fetch`；Exa / Parallel 分支保持原样；
  - 全部失败时仍抛 `SearchGatewayError.allFailed`，把三家原因都带上。
- `FeralRuntime.search` 传 `DeepSeekVoiceKeyStore.savedKey()`。
- 设置页「智能搜索」footer 加一句：DeepSeek 搜索复用「DeepSeek 语音」区已保存的 Key。
- README「智能搜索」一节更新优先级与计费说明。

### 超时与降级

- DeepSeek 单次 12 秒，不重试；超时/429/402/5xx 一律直接落到 Exa。
- Exa / Parallel 保持现有 MCP 25 秒。
- 现有 `ChatStore` 的失败兜底不变：全失败只提示、不带搜索结果继续。

## 测试

包内（`DeepSeekSearchTests`）：

- 请求形状：路径、`Authorization`、`query` / `count` / `ori_question` / `need_content`。
- 响应解码：正常结果、`site_name`/`date` 为 null、`content` 为空。
- 402 / 401 / 429 映射成 `feature == .search` 的结构化错误。

App 侧（扩 `McpSearchTests` 或新 suite）：

- 有 DeepSeek Key：优先请求 `api.deepseek.com`，`content` 映射成 `pages`（只取前两条）。
- DeepSeek 空结果 / 抛错：回退 Exa，再回退 Parallel（沿用现有 mock URLProtocol）。
- 无 DeepSeek Key：第一次请求仍是 Exa。
- 旧 `SearchHit` JSON（没有 `summary`）能解码；`SearchPrompt` 优先输出 `summary`。

## 验证

- `make test-package`、`make test`。
- 真机/模拟器走一轮带搜索的提问，确认折叠区仍是短摘要、模型回答带来源链接。
- 临时清掉 DeepSeek Key，确认仍能走 Exa。

## 回滚

把 DeepSeek Key 从「DeepSeek 语音」区清掉，或删掉网关里的 `deepSeek` 分支，即回到当前行为；
Exa / Parallel 的 Key 与设置不受影响。
