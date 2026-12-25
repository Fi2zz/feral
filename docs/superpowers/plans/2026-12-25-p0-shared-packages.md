# P0 公共包抽取实施计划

Goal: 建立本地 Swift Package `Packages/FeralShared`，拆出 `FeralSharedCore`、`FeralSharedVoice`、`FeralSharedUI` 三个 target，接入现有 Feral App 和测试，保持行为与持久化兼容。

## Global Constraints

- 不拆 App，不改变 bundle id、Keychain service/account、UserDefaults key 或现有类/方法外部行为。
- 包使用 Swift 5 语言模式（swift-tools-version 5.10），平台 iOS 26。
- 包内 Core 无外部三方依赖；Voice 依赖 Core、DeepSeekTools、本地 StreamTTSCore；UI 依赖 Core、Voice、MarkdownUI、本地 ConversationKit、AlertToast。
- 原 Feral App 与 FeralTests 引用包内符号需显式 `import`；测试中需要访问包内 internal 实现细节时用 `@testable import`。
- 远端包 URL 与 project.yml 完全一致（SSH URL + exactVersion），避免重复源身份。

## Tasks

### Task 1: `FeralSharedCore`
- Create: `Packages/FeralShared/Package.swift`
- Move into `Sources/FeralSharedCore/`:
  - `Feral/Core/Runtime/KeychainStore.swift`
  - `Feral/Core/Voice/DeepSeekKeyStore.swift`
  - `Feral/Core/Support/DateFormat.swift`
  - `Feral/Core/Storage/StorageFormat.swift`
  - `Feral/Core/Support/FeralTheme.swift`
  - `Feral/Core/Support/GlassSurface.swift`
  - `Feral/Core/Support/CloseButton.swift`
  - `Feral/Core/Support/MessageActionIcon.swift`
  - `Feral/Core/Support/KeyboardVisibilityObserver.swift`
  - `Feral/Core/Support/ChatTopBar.swift`
  - `Feral/Core/Support/ChatToastModel.swift`
  - `Feral/Core/Support/LinkDetector.swift`
- Update `project.yml`（包与 Feral/FeralTests 依赖 Core 产品）并补 import/public 接口。
- Expected: `make generate` 与模拟器 `xcodebuild build` 通过；Core 相关测试通过。

### Task 2: `FeralSharedVoice`
- Package.swift 增加 `FeralSharedVoice` 产品/target（依赖 Core、DeepSeekTools 1.0.0、StreamTTSCore）。
- Move `VoiceInputController`、`VoiceRecorder`、`VoiceRecordingPanel`、`VoiceRecordingRules`、`VoiceTranscriptDelivery`、`ScreenAwakeController`、`DeepSeekVoiceErrorText`、`Tts/*`（4 个文件）、`TtsNoticeBar` 进 `Sources/FeralSharedVoice/`。
- Update `project.yml` 与 import/public 接口。
- Expected: 模拟器 build 通过；Voice/TTS 相关测试通过。

### Task 3: `FeralSharedUI`
- Package.swift 增加 `FeralSharedUI` 产品/target（依赖 Core、Voice、MarkdownUI 2.4.1、本地 ConversationKit、AlertToast 1.3.9）。
- Move `ChatSurface`、`ChatToastHost`、`ChatBottomBar`、`ChatScrollModel`、`ChatScrollSurface`、`ScrollFollowController`、`RemoteImageCard`、`Features/Home/SearchPanel`。
- Update `project.yml` 与 import/public 接口。
- Expected: 模拟器 build 通过；完整 FeralTests 结果不差于基线。

## Baseline

- `make build`：通过。
- `xcodebuild test ... -only-testing:FeralTests`：1187 tests，1 个既有失败：`RemoteNavigationLifecycleTests` / `从会话页返回列表页不会重新连接电脑`（RemoteNavigationLifecycleTests.swift:63，`api.messagesCalls == []`）。

## Verification

```bash
make build
xcodebuild test -project Feral.xcodeproj -scheme Feral -configuration Debug \
  -destination 'platform=iOS Simulator,name=iPhone 17' \
  -derivedDataPath .build/DerivedData -only-testing:FeralTests
```
