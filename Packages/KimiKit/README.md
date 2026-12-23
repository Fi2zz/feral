# KimiKit

Kimi Code 的 Swift 客户端与状态引擎包（KAP 协议、Remote Control relay、OAuth 登录、WebSocket 实时订阅、会话状态归并、审批与工具展示逻辑）。

本包位于 `feral` 仓库 `Packages/` 下，零第三方依赖，同时支持 iOS 17+ 与 macOS 14+。

## 跑单测

```bash
swift test --package-path Packages/KimiKit
```

也可以直接走 Feral 根目录的 `make test-package`（同时跑 `StreamTTSCore` 与 `KimiKit`）。
