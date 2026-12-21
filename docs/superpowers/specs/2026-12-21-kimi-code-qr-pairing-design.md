# Kimi Code 扫码连接设计

- 日期：2026-12-21
- 状态：已确认
- 范围：Computer → 添加电脑 → Kimi Code 支持扫描 `kimi rc` / 桌面版二维码直接连接设备

## 意图

OpenCode 已经支持在「添加电脑」里扫描 `opencode pair --remote` 的二维码连接。Kimi Code 目前只能登录后从账号设备列表里点选设备。希望同样可以用手机扫描电脑上 Remote Control 的二维码，直接连上这台电脑。

`kimi rc` 打印并写到 `~/.kimi-code/rc-qrcode.png` 的二维码内容为：

```
https://code-rc.kimi.com/devices/<device_id>/?rc=1&from=kimi_code_cli
```

桌面版同样使用 `/devices/<device_id>/`（可能带 `/sessions/<session_id>`）。二维码里只有 `device_id`，没有凭证；Feral 仍使用自己的 Kimi OAuth 登录，扫码只负责确定要连接的电脑。

## 目标

- Kimi Code 页提供「扫描二维码」入口，复用现有 VisionKit 扫码器。
- 只接受 `https://code-rc.kimi.com/devices/<device_id>`（兼容尾部 `/` 和 `/sessions/<id>`）；其他内容给出可读错误。
- 已登录：按 `device_id` 从账号设备列表找到这台电脑，要求存在且在线，再按现有设备选择流程保存 `RemoteServer` 并进入 Computer。
- 未登录：扫码后提示先登录 Kimi；登录完成后自动继续连接刚扫到的电脑。
- 设备不在当前账号的列表里、离线、登录失效都给出明确提示，不静默保存坏数据。
- 补充解析器与设备解析/连接流程测试；同步 README、相机用途文案。

## 非目标

- 不增加粘贴二维码链接的入口（本次只做扫码）。
- 不改 Kimi relay、OAuth、设备列表协议；不接 `kimi web` 本地直连。
- 不解析或使用二维码里的 session id，扫码只连接设备。
- 不改变 Kimi 登录方式与设备列表现有的「点选连接」流程。

## 约束

- 二维码解析必须固定官方 HTTPS origin，拒绝 http、其他 host、带凭据或路径注入的内容。
- Kimi 的 `RemoteServer.token` 仍为空，认证统一走 `KimiAuthStore`。
- 不支持相机的设备维持现有提示，引导使用设备列表选择。
- 扫码/连接期间重复触发要安全；错误不能把用户卡在加载态。

## 方案

选「扫码后按 device_id 走设备列表解析」：二维码仅提供设备 id，最终以 relay 的 `/v1/remote/devices` 为准拿到别名、在线状态并确认归属；避免直接信任二维码内容构造 server。解析器独立成纯类型，方便单测；扫码后若未登录先记录待连接设备，登录成功回调里自动继续。

不考虑直接保存二维码里的设备 id 而不查列表：拿不到设备别名，也无法及时判断设备是否属于当前账号或已离线。

## 设计

### 解析

新增 `KimiRemoteQR`（或同义类型，位于 `Feral/Core/Remote/Kimi/`）：

- 输入扫码字符串，去除首尾空白。
- 要求 `https`、host 严格为 `code-rc.kimi.com`，无 user/password、无 fragment（若有也拒绝，保持严格）。
- 路径为 `/devices/<device_id>`、`/devices/<device_id>/` 或 `/devices/<device_id>/sessions/<session_id>`；`device_id` 只允许安全字符（UUID / `-` / `_`），其他路径拒绝。
- 查询参数可忽略（`rc=1`、`from=...`）；`kimi rc` 与桌面版都能解析。
- 失败返回 `nil`，UI 提示「这不是 Kimi Code 的二维码。在电脑上运行 `kimi rc`，扫描它显示的二维码。」

### 设备解析与连接

在 `KimiDeviceStore` 或独立可测 helper 中提供按二维码解析并连接的方法：

1. 解析二维码得到 `deviceID`。
2. 调用已有 `KimiDeviceLoading.devices()` 刷新设备列表，按 `deviceID` 匹配。
3. 找不到：报错说明这台电脑不在当前 Kimi 账号下，确认手机与电脑登录同一账号。
4. 离线：报错说明电脑离线，确认 `kimi rc` 正在运行并联网。
5. 在线：调用 `device.server()` 得到 `RemoteServer`，交给现有 `savedServer()` 路径保存到钥匙串；成功后 `onPaired` 并关闭添加页。

### UI 流程

`RemotePairingView` 的 Kimi 分支：

- 登录后：在「电脑」区域提供「扫描二维码」按钮（复用现有 `RemoteQRScanner` 与 sheet）；扫描成功后解析并连接。
- 未登录：点击扫码也可进入扫描；解析成功后记录 `pendingKimiDeviceID`，提示「已扫描到电脑，请先登录 Kimi；登录完成后会自动连接。」登录回调成功并完成设备加载后，自动执行上面的设备解析与连接；失败则显示错误并清除待连接状态。
- 取消扫码、切换 provider、重新登录或保存失败时清理/保留状态要正确，避免自动重复连接。
- 扫码 sheet 的不可用文案按 provider 区分：Kimi 引导「在电脑上运行 `kimi rc` 后重试，或登录后从设备列表选择」。

### 测试

- `KimiRemoteQRTests`：合法 CLI URL、尾部斜杠、带 session 路径；拒绝 OpenCode 配对链接、http、错误 host、带凭据、非法路径、空/非法 device id、带 fragment。
- `KimiDeviceStoreTests`（或新 resolver 测试）：匹配在线设备返回正确 server；设备不存在/离线/加载失败的可见错误。
- UI 逻辑可用抽出的可测状态/协调器覆盖待登录自动连接，若拆分为 SwiftUI 状态不便测试则至少覆盖解析与连接方法。
