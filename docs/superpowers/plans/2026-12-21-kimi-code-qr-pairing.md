# Kimi Code 扫码连接 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 在「添加电脑」的 Kimi Code 页支持扫描 `kimi rc` / 桌面版二维码，按 `device_id` 从账号设备列表匹配并连接电脑；未登录时扫码后登录完成自动继续连接。

**Architecture:** 新增纯值类型 `KimiRemoteQR` 解析固定官方 relay 二维码 URL，`KimiQRPairingSession` 管理未登录待连接设备；`KimiDeviceStore.connectableDevice(deviceID:)` 刷新设备列表并校验存在且在线；`RemotePairingView` 复用现有 VisionKit 扫码器，按 provider 分流扫码结果并接上登录回调。

**Tech Stack:** Swift 5 / SwiftUI / Observation / Swift Testing / VisionKit（沿用现有 `DataScannerViewController` 封装）。

**Spec:** `docs/superpowers/specs/2026-12-21-kimi-code-qr-pairing-design.md`

## Global Constraints

- 只接受 `https://code-rc.kimi.com/devices/<device_id>`（兼容尾部 `/` 和 `/sessions/<id>`）；拒绝 http、其他 host、凭据、端口、fragment、危险路径，device/session id 只允许 ASCII 字母数字、`-`、`_`。
- Kimi 的 `RemoteServer.token` 恒为空，认证统一走 `KimiAuthStore`；扫码不替代登录。
- 本次只做扫码，不加粘贴二维码链接入口；不改 relay / OAuth / KAP 协议。
- 二维码里的 session id 忽略；扫码只连接设备。
- 保留既有的 OpenCode 扫码/粘贴/手动地址流程与文案不变。
- iOS 26、Swift 5 语言模式；新增 Swift 文件后先跑 `make generate`。
- 每个提交只 `git add` 本任务涉及的文件，不要包含工作区里其他未提交改动。
- 测试命令：`xcodebuild test -project Feral.xcodeproj -scheme Feral -destination 'platform=iOS Simulator,name=iPhone 17' -derivedDataPath .build/DerivedData -only-testing:FeralTests/<Suite>`。

## Review Focus

- 用 Kimi tab 扫到 OpenCode 二维码或任意非 Kimi URL：必须提示「不是 Kimi Code 的二维码」，不崩溃、不导航、不覆盖已有待连接设备。
- 二维码对应的设备不在当前 Kimi 账号下，或设备离线：不得保存 `RemoteServer`，给出明确文案。
- 未登录扫码 → 登录成功：只自动连接一次；取消/失败登录保留待连接；登出清空待连接；重复扫码按最新一次为准。
- 拉取设备列表返回 401（登录失效）：显示可读的重新登录提示，不静默继续。
- 连接/保存进行中重复点设备、扫码按钮或回调重复触发：不能并发重复保存或重复 `onPaired`。

---

### Task 1: 二维码解析与待登录状态

**Files:**
- Create: `Feral/Core/Remote/Kimi/KimiRemoteQR.swift`
- Create: `FeralTests/KimiRemoteQRTests.swift`

**Interfaces:**
- Produces:
  ```swift
  nonisolated struct KimiRemoteQR: Equatable, Sendable {
      let deviceID: String
      static let invalidMessage = "这不是 Kimi Code 的二维码。在电脑上运行 `kimi rc`，扫描它显示的二维码。"
      static func decode(_ text: String) -> KimiRemoteQR?
  }

  nonisolated struct KimiQRPairingSession: Equatable, Sendable {
      enum ScanOutcome: Equatable, Sendable {
          case invalid
          case connect(deviceID: String)
          case waitForLogin(deviceID: String)
      }
      private(set) var pendingDeviceID: String?
      mutating func handleScan(_ text: String, loggedIn: Bool) -> ScanOutcome
      mutating func takePendingAfterLogin() -> String?
      mutating func reset()
  }
  ```

- [ ] **Step 1: 写失败的解析器与状态测试**

```swift
import Foundation
import Testing

@testable import Feral

@Suite("Kimi Code 二维码", .serialized)
struct KimiRemoteQRTests {
    @Test("解析 kimi rc 二维码并兼容 session 路径与首尾空白")
    func decodesKimiQR() {
        let cli = "https://code-rc.kimi.com/devices/c53a7df9-74e5-493a-a348-60cebd2d7896/?rc=1&from=kimi_code_cli"
        #expect(KimiRemoteQR.decode(cli)?.deviceID == "c53a7df9-74e5-493a-a348-60cebd2d7896")
        #expect(KimiRemoteQR.decode("  \(cli)\n")?.deviceID == "c53a7df9-74e5-493a-a348-60cebd2d7896")
        let session = "https://code-rc.kimi.com/devices/dev-1/sessions/sess-1?rc=1&from=kimi_code_desktop"
        #expect(KimiRemoteQR.decode(session)?.deviceID == "dev-1")
        #expect(KimiRemoteQR.decode("https://code-rc.kimi.com/devices/dev_2?rc=1")?.deviceID == "dev_2")
    }

    @Test("拒绝非 Kimi Code 链接、危险路径与凭据")
    func rejectsInvalidKimiQR() {
        let invalid = [
            "https://opencode.ai/pair#e30",
            "opencode://pair?url=http%3A%2F%2F127.0.0.1%3A4096&code=abc",
            "http://code-rc.kimi.com/devices/dev-1/?rc=1",
            "https://evil.com/devices/dev-1/?rc=1",
            "https://code-rc.kimi.com.evil.com/devices/dev-1/?rc=1",
            "https://user:pass@code-rc.kimi.com/devices/dev-1/?rc=1",
            "https://code-rc.kimi.com:444/devices/dev-1/?rc=1",
            "https://code-rc.kimi.com/devices/dev-1/?rc=1#frag",
            "https://code-rc.kimi.com/devices/",
            "https://code-rc.kimi.com/devices/dev-1/extra",
            "https://code-rc.kimi.com/devices/dev-1/sessions/",
            "https://code-rc.kimi.com/devices/dev%2F1/?rc=1",
            "https://code-rc.kimi.com/devices/../rc/?rc=1",
            "not a url",
        ]
        for text in invalid {
            #expect(KimiRemoteQR.decode(text) == nil, "\(text)")
        }
    }

    @Test("未登录扫码记住设备，登录后只取出一次")
    func pendingSurvivesUntilLoginAndConsumedOnce() {
        var session = KimiQRPairingSession()
        let url = "https://code-rc.kimi.com/devices/dev-1/?rc=1&from=kimi_code_cli"
        #expect(session.handleScan(url, loggedIn: false) == .waitForLogin(deviceID: "dev-1"))
        #expect(session.pendingDeviceID == "dev-1")
        #expect(session.takePendingAfterLogin() == "dev-1")
        #expect(session.takePendingAfterLogin() == nil)
        #expect(session.pendingDeviceID == nil)
    }

    @Test("已登录扫码直接返回设备，无效扫码不清掉待连接")
    func loggedInScanAndInvalidScan() {
        var session = KimiQRPairingSession()
        let url = "https://code-rc.kimi.com/devices/dev-1/?rc=1&from=kimi_code_cli"
        _ = session.handleScan(url, loggedIn: false)
        #expect(session.handleScan("https://opencode.ai/pair#e30", loggedIn: false) == .invalid)
        #expect(session.pendingDeviceID == "dev-1")
        #expect(session.handleScan("https://code-rc.kimi.com/devices/dev-2/?rc=1", loggedIn: true)
            == .connect(deviceID: "dev-2"))
        #expect(session.pendingDeviceID == nil)
        _ = session.handleScan(url, loggedIn: false)
        session.reset()
        #expect(session.pendingDeviceID == nil)
    }
}
```

- [ ] **Step 2: 生成工程并跑测试确认失败**

Run: `make generate && xcodebuild test -project Feral.xcodeproj -scheme Feral -destination 'platform=iOS Simulator,name=iPhone 17' -derivedDataPath .build/DerivedData -only-testing:FeralTests/KimiRemoteQRTests`
Expected: 编译失败，提示 `KimiRemoteQR` / `KimiQRPairingSession` 不存在。

- [ ] **Step 3: 实现 `KimiRemoteQR` 与 `KimiQRPairingSession`**

`KimiRemoteQR.decode`：trim 首尾空白；`URLComponents` 要求 scheme 小写后为 `https`、host 小写后严格等于 `code-rc.kimi.com`、`user == nil`、`password == nil`、`port == nil`、`fragment == nil`；取 `percentEncodedPath`，去掉最多一个前导 `/` 和一个尾随 `/`，按 `/` 切分（保留空段）：要么 `["devices", id]`，要么 `["devices", id, "sessions", session]`；`id` 与 `session` 非空且每个 Unicode scalar 都是 ASCII 字母数字/`-`/`_`；忽略 query。合法时返回 `KimiRemoteQR(deviceID: id)`。

`KimiQRPairingSession`：
- `handleScan(text, loggedIn)`：`decode` 失败返回 `.invalid` 且不改 `pendingDeviceID`；成功且已登录则清空 `pendingDeviceID` 并返回 `.connect(deviceID:)`；未登录则写入 `pendingDeviceID` 并返回 `.waitForLogin(deviceID:)`。
- `takePendingAfterLogin()`：返回并清空 `pendingDeviceID`（第二次返回 `nil`）。
- `reset()`：清空 `pendingDeviceID`。

- [ ] **Step 4: 跑测试确认通过**

Run: 同 Step 2 命令。
Expected: `KimiRemoteQRTests` 全部 PASS。

- [ ] **Step 5: Commit**

```bash
git add Feral/Core/Remote/Kimi/KimiRemoteQR.swift FeralTests/KimiRemoteQRTests.swift
git commit -m "feat(kimi): parse Kimi Code pairing QR links"
```

---

### Task 2: 按 device id 解析并校验可连接设备

**Files:**
- Modify: `Feral/Core/Remote/Kimi/KimiDeviceStore.swift`
- Modify: `FeralTests/KimiDeviceStoreTests.swift`

**Interfaces:**
- Consumes: 现有 `KimiDeviceLoading.devices()`、`KimiDevice.isOnline`、`RemoteError(message, statusCode:)`。
- Produces:
  ```swift
  @MainActor
  extension KimiDeviceStore {
      func connectableDevice(deviceID: String) async throws -> KimiDevice
  }
  ```

- [ ] **Step 1: 写失败的 store 测试**

在 `KimiDeviceStoreTests` 增加：

```swift
@Test("扫码设备匹配在线设备并刷新列表")
func resolvesScannedDevice() async throws {
    let loader = FakeKimiDeviceLoader()
    loader.result = .success(KimiDeviceList(devices: [
        KimiDevice(deviceID: "dev-1", alias: "MacBook", status: "online"),
        KimiDevice(deviceID: "dev-2", alias: "Other", status: "online"),
    ]))
    let store = KimiDeviceStore(client: loader)

    let device = try await store.connectableDevice(deviceID: "dev-1")

    #expect(device.alias == "MacBook")
    #expect(store.phase == .loaded)
    #expect(store.devices.map(\.id) == ["dev-1", "dev-2"])
    #expect(loader.calls == 1)
}

@Test("扫码设备不存在或离线时给出明确错误")
func rejectsMissingOrOfflineScannedDevice() async {
    let loader = FakeKimiDeviceLoader()
    loader.result = .success(KimiDeviceList(devices: [
        KimiDevice(deviceID: "dev-1", alias: "Mac", status: "offline"),
    ]))
    let store = KimiDeviceStore(client: loader)

    do {
        _ = try await store.connectableDevice(deviceID: "other")
        Issue.record("应该失败")
    } catch {
        #expect((error as? RemoteError)?.message.contains("不在当前 Kimi 账号下") == true)
    }
    do {
        _ = try await store.connectableDevice(deviceID: "dev-1")
        Issue.record("应该失败")
    } catch {
        #expect((error as? RemoteError)?.message.contains("离线") == true)
    }
    #expect(store.phase == .loaded)
    #expect(store.devices.map(\.id) == ["dev-1"])
}

@Test("扫码拉取设备列表失败时映射登录失效")
func scannedDeviceFetchFailure() async {
    let loader = FakeKimiDeviceLoader()
    loader.result = .failure(RemoteError("Kimi 登录已失效，请重新登录。", statusCode: 401))
    let store = KimiDeviceStore(client: loader)

    do {
        _ = try await store.connectableDevice(deviceID: "dev-1")
        Issue.record("应该失败")
    } catch {
        #expect((error as? RemoteError)?.message == "Kimi 登录已失效，请重新登录。")
    }
    #expect(store.phase == .failed("Kimi 登录已失效，请重新登录。"))
}
```

- [ ] **Step 2: 跑测试确认失败**

Run: `xcodebuild test -project Feral.xcodeproj -scheme Feral -destination 'platform=iOS Simulator,name=iPhone 17' -derivedDataPath .build/DerivedData -only-testing:FeralTests/KimiDeviceStoreTests`
Expected: 编译失败，提示 `KimiDeviceStore` 没有 `connectableDevice(deviceID:)`。

- [ ] **Step 3: 实现 `connectableDevice(deviceID:)`**

在 `KimiDeviceStore.swift` 的 `@MainActor` 类中增加（或同文件 extension）：
1. `phase = .loading`。
2. `try await client.devices()`；成功：更新 `devices`、调用 `syncSavedServers()`、`phase = .loaded`；失败：`message = (error as? RemoteError)?.message ?? error.localizedDescription`，设 `phase = .failed(message)`，抛 `RemoteError(message)`。
3. 在 `devices` 中按 `deviceID` 精确匹配；找不到抛 `RemoteError("这台电脑不在当前 Kimi 账号下。确认手机和电脑登录的是同一个 Kimi 账号。")`。
4. `isOnline == false` 抛 `RemoteError("这台电脑离线了。确认电脑上的 `kimi rc` 还在运行并保持联网。")`。
5. 返回匹配设备。

- [ ] **Step 4: 跑测试确认通过**

Run: 同 Step 2 命令。
Expected: `KimiDeviceStoreTests` 全部 PASS（含原有 6 个用例）。

- [ ] **Step 5: Commit**

```bash
git add Feral/Core/Remote/Kimi/KimiDeviceStore.swift FeralTests/KimiDeviceStoreTests.swift
git commit -m "feat(kimi): resolve scanned Kimi devices from account list"
```

---

### Task 3: 添加电脑 UI、相机文案与文档

**Files:**
- Modify: `Feral/Features/Remote/RemotePairingView.swift`
- Modify: `project.yml`
- Modify: `Feral/Resources/Info.plist`
- Modify: `README.md`
- Modify: `docs/superpowers/specs/2026-12-09-kimi-code-relay-design.md`

**Interfaces:**
- Consumes: Task 1 的 `KimiRemoteQR.decode` / `KimiRemoteQR.invalidMessage` / `KimiQRPairingSession`，Task 2 的 `KimiDeviceStore.connectableDevice(deviceID:)`，现有 `KimiDevice.savedServer()`。

- [ ] **Step 1: 改 `RemotePairingView` 状态与 Kimi 分支**

- 把 `@State private var kimiSaveError: String?` 重命名为 `kimiError`；新增 `@State private var qrSession = KimiQRPairingSession()` 和 `@State private var kimiConnecting = false`。
- Kimi 分支说明文案改为：`登录 Kimi 后，可以远程控制账号下开着「远程控制」的电脑；也可以扫描电脑上 \`kimi rc\` 显示的二维码直接连接。`
- `KimiLoginView(onChanged:)` 改调 `handleKimiLoginChanged()`；已登录区「电脑」的 `kimiSaveError` 引用全部换为 `kimiError`，保存失败文案用 `保存到钥匙串失败：\(error.localizedDescription)`。
- 在「Kimi 账号」区后增加错误区：有 `kimiError` 时显示红色 callout 文本。
- 已登录「电脑」区顶部加按钮：
  ```swift
  Button {
      kimiError = nil
      isScanning = true
  } label: {
      Label("扫描二维码", systemImage: "qrcode.viewfinder")
  }
  .disabled(kimiConnecting)
  ```
  设备列表加载/失败状态保持现有逻辑；`kimiConnecting == true` 时状态行显示 `ProgressView` + `正在连接电脑…`，否则显示现有 `kimiStore.phase` 分支；`ForEach` 里的设备按钮 `.disabled(!device.isOnline || kimiConnecting)`；「刷新设备」清 `kimiError` 后 `await kimiStore.load()`。
- 未登录「电脑」区加同样的「扫描二维码」按钮；有 `qrSession.pendingDeviceID != nil` 时显示 `已扫描到电脑，请先登录 Kimi；登录完成后会自动连接。`，否则显示 `登录 Kimi 后，这里会列出账号下的电脑；也可以先扫描电脑上 \`kimi rc\` 的二维码。`
- 扫码 sheet 标题按 provider：Kimi 为 `扫描 Kimi 二维码`，OpenCode 保持 `扫描配对码`；相机不可用描述按 provider：Kimi 为 `在电脑上运行 \`kimi rc\` 查看二维码；也可以登录后从设备列表里选择电脑。`，OpenCode 保持原句。
- `RemoteQRScanner` 的 `Coordinator` 增加 `didEmit` 标志，同一次扫描只回调一次 `onCode`。

- [ ] **Step 2: 接入扫码分流、连接与登录后自动继续**

在 `RemotePairingView` 增加/更新：

- `handleScannedCode(_ code: String)`：OpenCode 保持 `linkText = code; isScanning = false; connectWithLink()`；Kimi 先 `isScanning = false`，调用 `qrSession.handleScan(code, loggedIn: kimiLoggedIn)`：
  - `.invalid` → `kimiError = KimiRemoteQR.invalidMessage`
  - `.connect(let deviceID)` → `kimiError = nil; connectKimiScanned(deviceID: deviceID)`
  - `.waitForLogin` → `kimiError = nil`（`qrSession.pendingDeviceID` 已更新）
- `connectKimiScanned(deviceID: String)`：`guard !kimiConnecting else { return }`；`kimiConnecting = true; kimiError = nil`（调用前 `pendingDeviceID` 已被 `takePendingAfterLogin()` 取出，或已登录扫码本就没有 pending）；`Task` 内 `let device = try await kimiStore.connectableDevice(deviceID: deviceID)`，再 `device.savedServer()`；成功 `MainActor.run` 里 `kimiConnecting = false; onPaired(server); dismiss()`；保存失败设 `kimiError = "保存到钥匙串失败：\(error.localizedDescription)"` 并复位 `kimiConnecting = false`；解析失败若 `kimiStore.phase` 已为 `.failed` 则设 `kimiError = nil`（由设备区显示），否则设 `kimiError = (error as? RemoteError)?.message ?? error.localizedDescription`，并复位 `kimiConnecting = false`。
- `handleKimiLoginChanged()`：`Task` 读 `await KimiAuthStore.shared.isLoggedIn` 写入 `kimiLoggedIn`；若已登录：`kimiError = nil`，若 `let id = qrSession.takePendingAfterLogin()` 存在则 `connectKimiScanned(deviceID: id)`，否则 `await kimiStore.load()`；若未登录：`kimiStore.reset(); kimiError = nil; qrSession.reset()`。
- `.task(id: provider)`：进入 Kimi 时先读登录态；若已登录且 `qrSession.takePendingAfterLogin()` 有值则 `connectKimiScanned(deviceID:)`，否则 `await kimiStore.load()`。

- [ ] **Step 3: 更新相机用途文案与文档**

- `project.yml` 与 `Feral/Resources/Info.plist` 的 `NSCameraUsageDescription` 改为：`扫描电脑上的 OpenCode 配对码或 Kimi Code 二维码需要相机。`
- `README.md`：
  - 「连接 Kimi Code」段补充：运行 `kimi rc` 后可在「添加电脑」→ Kimi Code 点「扫描二维码」扫描终端或 `~/.kimi-code/rc-qrcode.png` 的二维码直接连接；扫码仍要求手机已登录同一个 Kimi 账号。
  - 「配置 Computer」的 Kimi Code 段补充扫码入口（与设备列表二选一）。
- `docs/superpowers/specs/2026-12-09-kimi-code-relay-design.md`：
  - 第 33 行非目标改成注明 v1 不做扫码/粘贴，2026-12-21 新增扫码连接（引用新 spec）。
  - 第 391 行认证 UI 的「不做扫码」改成指向 2026-12-21 设计。

- [ ] **Step 4: 生成工程并验证编译与测试**

Run:
```bash
make generate
xcodebuild test -project Feral.xcodeproj -scheme Feral -destination 'platform=iOS Simulator,name=iPhone 17' -derivedDataPath .build/DerivedData -only-testing:FeralTests
```
Expected: 编译成功，`FeralTests` 全部用例通过（含 `KimiRemoteQRTests`、`KimiDeviceStoreTests`、现有 Remote/OpenCode 回归）。

- [ ] **Step 5: 手动检查 UI（模拟器即可，无相机时看文案）**

- 添加电脑 → Kimi Code：未登录时有「扫描二维码」按钮；登录后「电脑」区有「扫描二维码」按钮。
- OpenCode 页仍显示原配对码文案/按钮。
- 条件允许时真机运行 `kimi rc`，分别测已登录扫码直接进入电脑、未登录扫码→登录后自动连接、扫 OpenCode 二维码报「不是 Kimi Code 的二维码」。

- [ ] **Step 6: Commit**

```bash
git add Feral/Features/Remote/RemotePairingView.swift project.yml Feral/Resources/Info.plist README.md docs/superpowers/specs/2026-12-09-kimi-code-relay-design.md
git commit -m "feat(remote): support scanning Kimi Code pairing QR"
```
