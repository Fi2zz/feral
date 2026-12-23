# KimiKit

Kimi Code 的 Swift 客户端与状态引擎包：把 KAP 协议、Remote Control relay、OAuth 登录、WebSocket 实时订阅、会话状态归并、转录映射、审批/提问与工具展示逻辑，以及诊断、设备和用量服务收敛为一个零外部依赖的本地 Swift 包。

本包位于 `feral` 仓库的 `Packages/KimiKit/`，是 Feral 主工程的普通本地目录（不是子模块，也没有独立仓库）。同时支持 **iOS 17+** 与 **macOS 14+**（Swift 5.10）。

## 设计约束

- **零第三方依赖**：仅使用 Foundation / CryptoKit / Security（Keychain）/ UIKit 条件可用部分；不依赖 SwiftUI，不触碰主工程模型。
- **协议只在这里**：KAP 的真实 HTTP 路由使用单冒号 `:`（如 `/api/v1/fs:list`、`/prompts/{id}:cancel`、`/skills/{name}:activate`），`::` 只是上游源码里的转义写法，绝不拼进真实 URL。
- **HTTP 与实时统一门控**：所有版本/能力判断走 `KimiGates`、`KimiVersion`、`KimiMetaGateError`；direct（直连隧道）与 relay（官方云端）共用同一套请求/订阅客户端，并保持 direct 不泄露云端 token、401 刷新的红线。
- **状态纯函数化**：转录映射、工具展示、Reducer、诊断分层都是纯值类型/纯函数，时间与网络副作用可由调用方注入，方便单测与跨平台使用。
- **认证只进 Keychain**：`KimiCredentialStore` 抽象凭据持久化，生产实现落 Keychain，测试使用内存实现；退出登录只清本地，绝不调用远端登出/关闭远程控制接口。

## 模块结构

| 目录 | 职责 | 主要类型 |
|---|---|---|
| `Core/` | 基础值类型与协议约束 | `KimiError`、`JSONValue`、`KimiGates`、`KimiRegion`、`KimiVersion`、`KimiDate`、`KimiSubagentKey`、`KimiKeychain` |
| `Auth/` | OAuth 设备码登录、区域、令牌刷新与 Cookie exchange | `KimiAuthStore`、`KimiAuthError`、`KimiAuthHTTP` |
| `Transport/` | HTTP / WebSocket 传输抽象与 URLSession 实现 | `KimiHTTPTransport`、`KimiTransport`、`URLSessionKimiHTTPTransport`、`URLSessionKimiTransport` |
| `Net/` | KAP REST 全端点与 relay 封装 | `KimiHTTPClient`、`KimiRESTClient`（`+Sessions`/`+Prompts`/`+Files`/`+Interactions`/`+Skills`/`+Extras`）、`KimiServerEndpoint`、`KimiMetaGateError` |
| `Live/` | 实时帧解码与 WebSocket 客户端（订阅重试、上行串行、看门狗、任务 watch） | `KimiFrameDecoder`、`KimiInboundFrame`、`KimiLiveClient`、`KimiLiveStatus` |
| `Models/` | KAP/Relay 数据模型与编解码 | `KimiTurn`、`KimiItem`、`KimiSession`、`KimiDevice`、`KimiWorktreeState`、`KimiREST*`、`KimiPromptSubmission` 等 |
| `State/` | 会话状态机与展示模型 | `KimiAgentStreamReducer`（别名 `KimiSessionReducer`）、`KimiTranscriptMapper`、`KimiTranscriptModels`、`KimiToolPresenter` |
| `Logic/` | 客户端侧纯规则：无需 UI 即可单测 | `KimiApprovalLogic`/`KimiPlanReview`、`KimiQuestionLogic`、`KimiGoalLogic`、`KimiPromptBuilder`、`KimiSkillExpander`、`KimiDiff`、`KimiShellDanger`、`KimiCronParser`、`KimiRemoteQR`、`KimiDirectLink`、`KimiSubagentSupport`、`KimiSwarmCommand` |
| `Services/` | 高层服务 | `KimiDeviceService`（设备列表/别名/停用/删除与当前设备保护）、`KimiUsageService`（直连与 KAP 用量、配额重置卡）、`KimiDiagnostics`（6+1 层诊断 `KimiLayerBuilder`） |

## 在 Feral 中如何使用

Feral 主工程只保留薄桥接层，所有 Kimi 协议与状态逻辑都在本包中：

- `Feral/Core/Remote/Kimi/KimiBridgeClient.swift`：实现主工程的 `RemoteAPI` 与 `KimiFeatureAPI`，一个实例绑定一台 `RemoteServer`，持有独立的 `KimiRESTClient`、`KimiLiveClient` 和 `KimiBridgeLive`。
- `KimiBridgeLive.swift`：把包内 `KimiLiveClient` 的实时帧喂给 `KimiSessionListReducer` / `KimiAgentStreamReducer`，产出主工程的 `RemoteEvent`；`KimiBridgeMapper.swift` 用包内 `KimiTranscriptMapper` / `KimiToolPresenter` 生成 `RemoteMessage` / `RemoteTool`。
- `KimiBridgeInteractions.swift`：把审批/提问卡片映射为包内 `KimiApprovalAction` / `KimiQuestionLogic` 的请求体。
- 认证、设备与用量：`KimiDeviceClient`、`KimiUsageClient`、`KimiLoginCoordinator` 等通过包内 `KimiAuthStore`、`KimiDeviceService`、`KimiUsageService` 工作；Feral 不重复实现协议。

## 跑单测

```bash
swift test --package-path Packages/KimiKit
```

包内当前包含 **461 个测试 / 51 个 suite**（macOS 原生运行约 1 秒），覆盖认证与令牌刷新、传输与取消、KAP REST 全端点、WebSocket 连接/订阅/看门狗/上行串行、Reducer 流式合并、Transcript 映射与工具展示、审批/提问/Plan/Goal/Question 编码、诊断分层、设备管理与用量/配额重置卡等。也可以用根目录的：

```bash
make test-package   # 同时跑 StreamTTSCore 与 KimiKit
make test           # 两包单测 + Feral 模拟器全部用例
```

如需严格零警告检查：

```bash
swift test --package-path Packages/KimiKit -Xswiftc -warnings-as-errors
```

> 注：部分实时客户端用例含短定时器，CPU 高度争用（例如与大型 `xcodebuild` 同时并行跑）时可能偶发超时；单独重跑即可确认。
