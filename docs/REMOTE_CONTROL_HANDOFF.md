# Kimi Code Remote Control 接 OpenCode：调查 Handoff

日期：2026-12-22
状态：源码、文档与本机模拟调查完成；公网 OpenTunnel 端到端验收未执行

## 目标

评估能否复用 Kimi Code Remote Control 的入口，把远程控制接入 OpenCode，以改善远程连接稳定性。本文件只记录调查与建议，未部署代理或修改现有配置。

## 结论

**推荐 `kimi web + OpenTunnel route`：保留 Kimi Agent、KAP server 和 Kimi Web UI，只把公网传输从 Kimi relay 换成 OpenTunnel。**

不要把 Kimi KAP 流量直接转发到 OpenCode server。两套会话协议不同，透明端口转发无法工作。

推荐路径使用 OpenCode 官方 RC 的底层隧道技术，但不经过 OpenCode Agent 或 v2 API：

```text
远程浏览器
  → OpenTunnel relay
  → 本机 OpenTunnel client（终止 TLS）
  → 127.0.0.1:58627 kimi web / KAP server
```

远程端继续使用 Kimi Web。OpenCode 官方 App 不能借此显示 Kimi 会话，因为它仍只识别 OpenCode v2 API。

## 已确认事实

### Kimi RC 与 KAP

`kimi rc` 启动本机 KAP server，并通过 Kimi relay 暴露 Kimi Web UI。远程浏览器登录同一 Kimi 账号；任务、文件读写和 Shell 均在本机。

Kimi 提供 relay 覆盖变量 `KIMI_CODE_REMOTE_CONTROL_RELAY_URL`。客户端连接：

- 管理 WebSocket `/v1/remote/create`，发送 `register`。
- HTTP 隧道 `/v1/remote/http?device_id=...`。
- base64 原始 HTTP 帧，支持 `request_chunk,response_chunk,abort`。
- 本机请求注入 bearer token 和 `x-kimi-access-channel: rc`。
- relay ping 间隔 30 秒，静默 300 秒重连，指数退避上限 30 秒。

KAP 本身是完整的有状态协议，不只是会话 CRUD：

- REST：会话、prompt 队列、模型/权限模式、审批与问题、文件和任务。
- WebSocket：`/api/v1/ws`，多路复用全局事件、会话事件和任务输出。
- 心跳：服务端 10 秒 ping；20 秒未收到任何客户端帧会关闭；客户端 25 秒无帧应重连。
- 恢复：断线后重新 `subscribe`，重放最近 turns 和 pending interactions；全局遗漏事件通过 REST 刷新。
- Prompt 提交支持 `prompt_id` 幂等；审批与结构化问题共用 interaction 路由。

Kimi Server API 文档明确标记 REST/WebSocket 为实验接口，适配器需按运行实例的 OpenAPI/AsyncAPI 版本对齐。

### OpenCode RC 与 OpenTunnel

OpenCode 官方 Web/App 使用自己的 v2 API：`/api/session/*`、权限路由和 `/api/event`。事件流约定为慢消费者溢出失败，断线期间事件丢失，客户端同样需要恢复状态。

`opencode pair --remote` 通过 OpenTunnel 暴露 OpenCode server。OpenTunnel 也可脱离 OpenCode 独立使用：

```bash
opentunnel route add 127.0.0.1:3000
```

它支持任意 loopback TCP 目标，因而可承载 HTTP 和 WebSocket。本地 client 终止 TLS，再把解密后的字节原样转发给目标；relay 看不到 HTTP 明文。

OpenTunnel CLI 的后台服务支持登录自启、断线退避重连、路由热更新和证书续期。这些能力可减少隧道进程维护，但不监督 `kimi web` 本身。

### 为什么不能直接代理到 OpenCode server

Kimi 使用统一 envelope、`:action` 会话操作和单 WebSocket 订阅模型；OpenCode 使用资源路由和另一套事件类型。适配至少需要转换：

- 会话与 workspace/location 标识。
- Prompt 幂等、队列、steer 与中断。
- Turn/item/delta 与 OpenCode message/part/event。
- Kimi approval + question 与 OpenCode permission + form。
- 重连后的快照、分页、任务输出和事件恢复。

这是有状态的协议适配器，不是反向代理配置。双方 API 都在演进，维护成本持续存在。

## 本机验证

使用临时 `KIMI_CODE_HOME` 启动隔离的 `kimi web --json --allowed-host rc.test`，模拟 OpenTunnel 保留外部 Host 的请求。结果：

| 检查 | 结果 |
| --- | --- |
| `GET /`，Host `rc.test` | 200 |
| `GET /api/v1/healthz`，Host `rc.test` | 200 |
| 无 token 请求 `/api/v1/meta` | 401 |
| bearer token 请求 `/api/v1/meta` | 200 |
| Host `evil.test` | 403 |
| `/api/v1/ws` 带 token 升级 | `101 Switching Protocols` |

这确认了 Host allowlist、HTTP 鉴权和 WebSocket 兼容点。临时目录与进程已清理；未安装 OpenTunnel，未创建公网路由。

## 方案比较

### A. Kimi Web + OpenTunnel：推荐

- 保留完整 Kimi Agent、Kimi 会话和 Web 功能。
- 无需协议适配，不经过 Kimi relay 或 OpenCode server。
- 远程使用浏览器；不进入 Kimi 账号设备列表，也不进入 OpenCode App。
- 需要分别保证 Kimi Web 与 OpenTunnel 进程常驻。

### B. Kimi Agent + OCRC standalone ACP host

OCRC 0.8.0 可启动 `kimi acp`，提供第三方 PWA。源码实现了会话发现、resume/load、历史回放、流式消息、工具卡片、权限、中断、图片和模型/模式切换。

限制：

- `liveMirror: false`，不能镜像正在运行的本地 TUI 会话。
- 在线验证记录是 2026-06-18 的 Kimi CLI 1.47.0；当前 2.10.1 未做 OCRC 在线验收。
- 两侧 ACP protocol version 都是 1，握手版本一致，但不等于所有事件已验证。
- OCRC 未声明 elicitation form；Kimi 的多个问题会退化为第一个问题，多选和自由输入不完整。
- OCRC 自己持久化最多 100 张历史卡片；diff/todo 等部分状态只在内存。
- 代码审查发现断线回调只清连接缓存，未清已建立会话集合；进程重连后可能跳过 resume。此为未复现的风险判断。

### C. 自定义 Kimi relay + KAP ↔ OpenCode 适配器

只有在必须保留 Kimi Web、同时强制使用 OpenCode Agent 时才考虑。工作量最大，且没有透明代理捷径。

### D. OpenCode Agent + 官方 RC

若目标是完全迁移到 OpenCode，这是官方且最短的路径；Kimi 可仅作为模型提供方。现有 Kimi Agent 会话和行为不迁移。

## 建议改动

先做 A 的受控试验，不改 OpenCode server：

1. 安装 OpenTunnel CLI，使用独立 profile 创建到 Kimi Web 固定端口的路由。
2. 启动 `kimi web --no-open --port <固定端口> --allowed-host <完整路由域名>`，保持 bearer 鉴权。
3. 用 `https://<路由域名>/#token=<Kimi token>` 远程访问；生产使用持久 token，避免 `--json` 的临时 token 随重启变化。
4. 用 launchd 监督 Kimi Web；OpenTunnel 使用自己的后台服务。
5. 验收通过后再停用 Kimi relay；失败时移除路由并恢复 `kimi rc`。

安全约束：不使用 `--dangerous-bypass-auth`，不把随机路由名当认证，不启用 Kimi 不支持的 PROXY protocol。OpenTunnel 转发后应用看到 loopback peer，因此不能依赖“来源是本机”放行任何请求。

## 待验收与未决项

1. 公网新建会话、续聊、流式输出、工具卡片、审批、AskUserQuestion 和中断。
2. 浏览器断网、机器网络切换、OpenTunnel 重启、Kimi Web 重启后的恢复。
3. 并发会话、大输出、附件和后台任务输出。
4. 24–72 小时 soak test，对比 Kimi relay 与 OpenTunnel 的断线次数、重连耗时和遗漏事件。
5. 若仍不稳定，采集 `kimi web --log-level debug`、OpenTunnel `status`/日志与浏览器 WS 关闭码，再判断本机 KAP、隧道或前端恢复问题。

Kimi issue #6027 还证明 Desktop SSH 与 RC 各起 KAP server 时会出现实时状态分裂；这与 relay 网络稳定性是另一类问题。当前没有用户故障日志，不能断言换隧道会解决全部不稳定。

OpenTunnel 在 2026-10-15 曾发生已修复的区域性 503 故障，因此它同样需要实测，不能仅凭架构推定更稳定。

## 来源

- [Kimi RC 文档](https://www.kimi.com/code/docs/en/kimi-code-cli/guides/remote-control.html)
- [Kimi Web 文档](https://www.kimi.com/code/docs/en/kimi-code-cli/guides/web.html)
- [Kimi Server API](https://www.kimi.com/code/docs/en/kimi-code-cli/reference/server-api.html)
- [Kimi ACP 文档](https://www.kimi.com/code/docs/en/kimi-code-cli/reference/kimi-acp.html)
- [Kimi relay 客户端](https://github.com/MoonshotAI/kimi-code/blob/ad26d70cf83991a159c585faa05fa42cd8b89085/packages/remote-control/src/remote-control.ts)
- [Kimi KAP 与 SSH 生命周期问题](https://github.com/MoonshotAI/kimi-code/issues/6027)
- [OpenCode Web/RC 文档](https://opencode.ai/docs/cli/web/)
- [OpenCode v2 API](https://opencode.ai/docs/build/api)
- [OpenTunnel 项目与 CLI](https://github.com/anomalyco/opentunnel)
- [OpenTunnel 信任边界](https://github.com/anomalyco/opentunnel/blob/dev/docs/trust-boundary.md)
- [OCRC 项目](https://github.com/agentjoey/opencode-remote-control)
- [OCRC ACP 设计](https://github.com/agentjoey/opencode-remote-control/blob/main/docs/ACP_BACKEND_DESIGN.md)

---

## 2026-12-22 补充：OpenTunnel + Caddy 隔离反代实测与 Feral 直连支持

已完成公网部署和 Feral 直连 KAP 改造。没有采用「手机直接持有 `~/.kimi-code/server.token`」的原方案，而是加了一层本机 Caddy 反代隔离隧道 token。

### 运行架构与进程

```text
浏览器 / Feral App
  → https://<route-domain>（OpenTunnel 边缘，profile kimi-rc）
  → 本机 OpenTunnel client（本地终止 TLS）
  → 127.0.0.1:58728 Caddy（校验独立隧道 token）
  → 127.0.0.1:58727 kimi web（自动使用 ~/.kimi-code/server.token）
```

- 公网域名与路由查看：`opentunnel status --profile kimi-rc`（域名存于 `~/.config/opentunnel/kimi-rc.toml`；不在本文档写真实域名，避免把在线公网入口留在 git 历史里）。
- OpenTunnel CLI 用 `brew install anomalyco/tap/opentunnel` 安装（如卡在 brew 自动更新，使用 `HOMEBREW_NO_AUTO_UPDATE=1`）；后台服务 label 为 `xyz.opentunnel.kimi-rc`，profile `kimi-rc` 与 OpenCode 自带隧道互不影响。
- 本机既有 `127.0.0.1:58627` KAP 实例保持不动，新实例用固定端口 `58727`。
- launchd 服务（plist 均无密钥）：
  - `com.feral.kimi-web`：`~/Library/LaunchAgents/com.feral.kimi-web.plist`，`kimi web --no-open --port 58727 --allowed-host <route-domain> --log-level info`，只绑 loopback。
  - `com.feral.kimi-tunnel-proxy`：`~/Library/LaunchAgents/com.feral.kimi-tunnel-proxy.plist`，执行 `~/.config/kimi-tunnel/run-caddy.sh`（脚本从 `~/.kimi-code/server.token` 读入内存作为上游 `KAP_UPSTREAM_TOKEN`，不落地新文件）。

### Caddy 隔离规则与安全边界

配置在 `~/.config/kimi-tunnel/Caddyfile`（0600）与 `~/.config/kimi-tunnel/tunnel.token`（0600，独立 `openssl rand -hex 32` 生成的隧道 token）：

- Caddy 用 `bind 127.0.0.1` 只监听 loopback。注意 Caddy 站点地址若写 `http://127.0.0.1:58728` 会按 `Host` 匹配站点，OpenTunnel 保留访客 `Host` 导致不匹配并返回默认 200 空响应；当前站点地址写 `http://:58728` + `bind 127.0.0.1` 解决。
- 免 token 放行：静态资源和 `GET /api/v1/healthz`（直接转发，不注入 master token）。
- `POST /api/v1/shutdown`：一律返回 404。
- `/api/*`、`/openapi.json`、`/asyncapi.json`（含 WS）：仅当 `Authorization: Bearer <tunnel_token>` 精确匹配或 `Sec-WebSocket-Protocol` 含 `kimi-code.bearer.<tunnel_token>` 时放行，并由 Caddy 用 `header_up Authorization` 注入 master token 转发；否则返回 401。
- 注意 Caddy `header_regexp` 的 `pattern` 不替换 `{env.*}` 占位符，因此正则里写的是隧道 token 字面量（Caddyfile 权限 0600，与 `tunnel.token` 同级）。
- master token 不上手机、不写进 plist、不写进文档；隧道 token 泄露时可独立吊销（改 `tunnel.token` 并重启 `com.feral.kimi-tunnel-proxy`），不影响本机其他 Kimi 客户端。
- 残余风险：OpenTunnel 服务端是主动信任点；隧道 token 泄露仍可远程调 KAP API（无目录 scope），且访客伪造 `Host` 时 `--allowed-host` 不能作为安全边界。OpenCode 自带的 OpenTunnel 通道（端口 49375）本次未改动。

### 已通过的实测

- 公网 11 项检查全过：`/` 与 `healthz` 200；无 token、错误 token、**master token 直接访问公网**均 401；隧道 token 访问 `/api/v1/meta` 200 且 `code:0`；`/shutdown` 404 且后端存活；后端 loopback 直连无 token 仍 401；header 方式 WS 101；`Sec-WebSocket-Protocol: kimi-code.bearer.<tunnel_token>` + 同源 `Origin` 的浏览器式 WS 101 且响应子协议回显一致、`Sec-WebSocket-Accept` 正确。
- 浏览器实测（隔离 Chrome context）：打开 `https://<route-domain>/#token=<tunnel_token>`，Kimi Web 消费 fragment 并自动从地址栏清除，正确加载项目列表、现有会话、会话内容与模型信息。
- Feral 端新增直连模式：`provider == .kimiCode` 且 `deviceID` 为空的 `RemoteServer` 判定为直连（`isKimiDirect`），`url` 存 origin，`token` 存隧道 token（Keychain）。`KimiClient`/`KimiLive` 在直连时走自定义 origin + 静态 token，不依赖 Kimi 账号 OAuth；登出 Kimi 账号只清理 `requiresKimiAccount` 的 relay 设备。
- Feral 配对入口：`RemotePairingView` Kimi 标签页新增「直连服务器」分区，支持粘贴完整 `https://<route-domain>/#token=<tunnel_token>` 链接自动填入 token（Mac 复制后可用通用剪贴板粘贴到 iPhone）。
- 测试：`FeralTests/KimiDirectConnectionTests.swift` 5 项单测全过，现有 `KimiLiveTests`/`KimiMetaTests`/`KimiPromptTests`/`KimiSessionTests` 回归通过；`FeralTests/KimiDirectLiveSmokeTests.swift` 在设置 `TEST_RUNNER_FERAL_KIMI_DIRECT_URL` 和 `TEST_RUNNER_FERAL_KIMI_DIRECT_TOKEN` 后对真实公网链路实测 `info`、`sessions` 和 WS `.connected` 通过（未设环境变量时按 Swift Testing trait 自动 skip）。

### 未做项与回滚

- 未做 24–72 小时 soak test；Feral 端的权限审批、AskUserQuestion、附件上传等逐项 UI 验收建议在真机连接后按原清单过一遍。
- 轮换隧道 token：重写 `~/.config/kimi-tunnel/tunnel.token`，同步替换 Caddyfile `header_regexp` 里的 token 正则，然后 `launchctl kickstart -k gui/$(id -u)/com.feral.kimi-tunnel-proxy`，再在 Feral 里更新直连 token。
- 完整回滚关闭公网入口：

  ```bash
  opentunnel --profile kimi-rc down
  launchctl bootout gui/$(id -u)/com.feral.kimi-tunnel-proxy
  launchctl bootout gui/$(id -u)/com.feral.kimi-web
  ```

  如需彻底移除配置，再删除 `~/.config/kimi-tunnel/`、`~/.local/state/kimi-tunnel/` 与对应的 `~/Library/LaunchAgents/com.feral.kimi-*.plist`。
