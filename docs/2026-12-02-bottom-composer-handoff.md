# 底部输入区 / 免责声明交接

- 日期：2026-12-02
- 状态：已解决。底部输入区已按 DeepSeek 参考图完成布局与材质修复。
- 原始代码：master，最后一个提交 `2c81933`。
- 工作区：`FeralTests/VoiceInputControllerTests.swift` 有一处用户自己的未提交改动，与本次无关，不要动。

## 修复结果

- `ChatView` 通过 `ChatTranscript.safeAreaInset(edge: .bottom)` 装配失败横幅与输入区，由 SwiftUI 管理滚动 inset 和键盘；输入卡片不再持有声明。
- `ChatTranscript` 在消息列表底部覆盖 `ChatDisclaimerBar`，根据内容/生成状态与键盘通知控制显示：空会话和键盘弹起时隐藏，有历史内容且键盘收起时显示。
- 声明使用 85% `systemBackground` 半透明背景与 14pt 顶部软边，正文可以穿入声明底部；卡片通过层级保护保持完整下缘与阴影。
- iOS 26+ 输入卡片使用 25% 系统色 tint 的真实 `glassEffect`，低版本使用 `.regularMaterial` 加 55% 系统色覆盖；保留 16pt 左右边距、30pt 圆角和柔和阴影，后方正文以模糊色块透出。
- 键盘可见状态由 `ChatView` 共享给消息列表和 composer；24pt 不透明底部空间只在键盘弹起时出现，收起时不占高度。
- 最终在 42（iPhone 16）真机确认半透明透出效果；临时演示启动参数均已移除。

## 原交接记录

## 目标

把底部输入区做成 DeepSeek App 的样子。参考截图（用户提供过多次，未入库）的关键特征：

- 输入卡片是偏白的液态玻璃，正文从卡片后面经过时只隐约透出，不能像现在这样清晰可读。
- 卡片下方是**不透明的白色区域**，一直铺到屏幕最底，消息不会在免责声明周围、左右两侧或 Home Indicator 附近漏出来。
- 免责声明「回答由 AI 生成，仅供参考」居中，位于卡片下方、Home Indicator 上方；Home Indicator 保持可见。
- 卡片与底部白色区域之间没有灰条、没有硬分割线；边缘是柔和的。
- 卡片有柔和阴影，左右约 16pt 边距，圆角约 30pt。
- 键盘弹起时输入区正常上移，不额外留 34pt 空白。

## 修复前实现

`Feral/Features/Chat/ChatView.swift`

- `ZStack(alignment: .bottom)` 里放 `ChatTranscript` + 输入区（失败横幅 + `ChatComposer`）。
- `ChatTranscript` 通过 `bottomInset: composerHeight` 留出输入区高度；`composerHeight` 用 `ComposerHeightKey` preference 测量。
- `ZStack` 上加了 `.ignoresSafeArea(.container, edges: .bottom)`，让内容铺到屏幕底。
- `bottomSafeInset` 从 `UIApplication.shared.connectedScenes.first as? UIWindowScene` 的 `keyWindow?.safeAreaInsets.bottom` 读取，传给 `ChatComposer`。
- 没有隐藏 Home Indicator。

`Feral/Features/Chat/ChatComposer.swift`

- `composerCard`：内容 + `.padding(16)` + `ComposerGlass`（iOS 26 `glassEffect(.regular.tint(systemBackground.opacity(0.55)))`，低版本 `.thinMaterial`）+ `.shadow`。
- `disclaimerBar`：白底（`systemBackground`），顶部 14pt 透明→白的渐变软化边缘，顶部 padding 16，底部 padding `focused ? 8 : 8 + bottomSafeInset`。
- 输入区整体挂在一个 `VStack(spacing: 0)` 里，卡片在上、声明条在下。

## 修复前症状（与参考图的差异）

1. **卡片太透**：消息正文能清楚地透过卡片读出来；参考图里只能隐约看到模糊色块。
2. **消息漏到底部**：历史构建里，免责声明下方、左右两侧和 Home Indicator 附近能看到消息文字。当前提交试图用白色底 + 安全区 padding 修，但用户确认仍未对齐。
3. **安全区反复**：试过「忽略底部安全区 + 手动补 34pt」「不补、贴近底部」「隐藏 Home Indicator」「灰色条 + 分割线」等，均不符合参考图，用户已明确要求以 DeepSeek 为准。不要再靠猜。

## 已经试过的提交（避免重复）

- `4b1940b` 免责声明加实底
- `73c61d9` 底部渐变浮层
- `a2ba74f` 盖住底部安全区
- `6e0efeb` 用窗口安全区高度盖底部
- `d7b2874` 取消底部安全区、输入区自补
- `68126cb` 浅灰条 + 顶部分割线
- `2b2f581` 条铺到屏幕底、不留安全区
- `09215f3` 文字抬到 Home Indicator 上方
- `39f1846` 白底软边、隐藏 Home Indicator、卡片阴影
- `2c81933` 当前版本：白卡片 tint、白底、声明让开 Home Indicator

## 修复前根因假设（当时未验证）

1. **glassEffect 的透明度**：`.regular` 本身就是高透玻璃；`tint` 是否能压到参考图的白色程度，需要真机比对。ImageRenderer 不能渲染真实玻璃，离屏截图会误导。
2. **底部安全区归属**：`ZStack` 忽略 `.container` 底部后，`keyWindow` 的 `safeAreaInsets.bottom` 在首次渲染可能是 0，导致声明贴底或被指示条压住；也可能与 ScrollView 自己向安全区延伸的行为叠加。
3. **白色底没有真正盖住**：`disclaimerBar` 的背景只覆盖自身 frame；如果布局或安全区让它的 frame 没到屏幕底，下面就会露出 ScrollView 内容。
4. **Composer 高度测量**：`composerHeight` 包含声明条和安全区 padding，`ChatTranscript` 的底部 inset 与视觉位置可能不同步，导致滚动内容停在错误位置。

## 修复前建议的下一步

### 1. 先做一个能复现的可视化调试环境（强烈建议）

现在最大的问题是只能在真机上用眼睛来回试。建议加一个 DEBUG-only 的演示模式：

- 在 `ChatView.prepare()` 里读 `ProcessInfo.processInfo.arguments`，带 `-demoMessages` 时往 store 里塞 3 条长消息（不落库，或落进独立临时会话）。
- 用模拟器启动：`xcrun simctl launch booted com.fi2zz.feral -demoMessages`
- 然后 `xcrun simctl io booted screenshot` 反复对比，不再依赖真机。

注意：`ImageRenderer` 渲染 `ScrollView` 和 `glassEffect` 都不可靠，之前的离屏截图是空白的，别再用它验证这个页面。

### 2. 换掉手工安全区计算

建议改成 SwiftUI 自己管理底部 inset：

```swift
ChatTranscript(...)
    .safeAreaInset(edge: .bottom, spacing: 0) {
        VStack(spacing: 0) {
            ChatFailureBanner(...)
            ChatComposer(...)
        }
    }
```

`safeAreaInset` 会自动处理滚动内容 inset 和键盘；然后只给 `ChatComposer` 的底部背景加 `.ignoresSafeArea(edges: .bottom)`，让白色背景铺到屏幕边。这样可以去掉 `ComposerHeightKey`、`bottomInset` 和窗口安全区计算。

### 3. 卡片不要只靠 glassEffect

如果 tint 压不住透明度，直接做「毛玻璃 + 白色覆盖层」：

```swift
.background(.regularMaterial, in: .rect(cornerRadius: 30))
.overlay { Color(uiColor: .systemBackground).opacity(0.55) ... }
```

或者把 `glassEffect` 去掉，用 `.regularMaterial` 加白底，观感上更接近参考图。先保证内容不可读，再谈液态玻璃。

### 4. 对齐参考图的量

从用户给的 DeepSeek 截图（未入库）粗略量：

- 卡片左右边距约 16pt，圆角约 30–36pt。
- 卡片高度约 100–115pt（占位文字 + 标签行 + 内边距）。
- 卡片底到免责声明约 15–20pt。
- 免责声明到 Home Indicator 约 8–12pt。
- 免责声明下方还有约 8pt 到屏幕边。

## 验收标准

- 长消息滚动到卡片后面时，卡片只隐约透出色块，不能读清正文。
- 免责声明下方、左右、Home Indicator 周围没有消息文字。
- 白色底部区域铺到屏幕最底，没有灰条、没有硬线。
- 卡片有柔和阴影，免责声明居中。
- 键盘弹起时输入区正常上移，声明条与键盘之间不出现 34pt 空白。
- 深色模式下卡片和底部区域用深色背景。
- Home Indicator 保持可见（参考图里可见），除非确认 DeepSeek 隐藏。
- `make test`、`make test-llm` 全绿。

## 相关文件

- `Feral/Features/Chat/ChatView.swift`：ZStack、安全区、composer 高度测量
- `Feral/Features/Chat/ChatComposer.swift`：卡片、glassEffect、键盘底部空间
- `Feral/Features/Chat/ChatDisclaimerBar.swift`：消息列表底部声明与半透明背景
- `Feral/Features/Chat/ChatTranscript.swift`：滚动区、bottomInset、回到底部按钮
- `docs/superpowers/specs/2026-12-02-native-chat-transcript-design.md`：整体设计（底部这段需要按本文件更新）
