# DeepSeekTools 独立开源实施计划

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 把 Feral 内的 `Packages/DeepSeekTools` 抽成独立、可公开依赖的 `Fi2zz/deepseek_tools` Swift 包，发布 `1.0.0`，并让 Feral 改用远端依赖。

**Architecture:** 单包单模块，包名/模块名保持 `DeepSeekTools`；仓库名和 SwiftPM 身份是 `deepseek_tools`。先在 `/Users/fitz/REPO/deepseek_tools` 建立新仓库、补齐文档/CI/示例并打 tag，再改 Feral 的 `project.yml` 指向远端 `1.0.0`，删除本地包。GitHub 侧推送、CI、Release、转公开由用户执行；agent 负责本地仓库和交接命令。

**Tech Stack:** Swift 6 toolchain、Swift 5 language mode、Swift Package Manager、swift-testing、GitHub Actions、DocC、macOS CLI。

**Spec:** `docs/superpowers/specs/2026-12-11-deepseek-tools-open-source-design.md`

## Global Constraints

- 远端 SSH：`git@github.com:Fi2zz/deepseek_tools.git`；HTTPS：`https://github.com/Fi2zz/deepseek_tools.git`。
- 本地新仓库路径：`/Users/fitz/REPO/deepseek_tools`。目录 basename 决定 SwiftPM 身份，必须保持 `deepseek_tools`。
- Package / module / product 名：`DeepSeekTools`。SwiftPM 依赖产品时写 `.product(name: "DeepSeekTools", package: "deepseek_tools")`。
- `swift-tools-version: 6.0`；targets 保持 `.swiftLanguageMode(.v5)`；iOS 16+ / macOS 13+。
- 零运行时依赖；不引入 ArgumentParser、DocC plugin 或任何第三方库。
- 许可证 MIT，版权行 `Copyright (c) 2026 Fi2zz`；首个版本 `1.0.0`，遵循 SemVer。
- 源码注释、测试显示名、public DocC 注释全部英文；测试数据里的中文（如 `你好`）保留。
- 测试只走 mock，不访问真实 DeepSeek 服务；仓库里不得出现真实 API Key、Feral App 代码或 StreamTTSCore 代码。
- Feral 的 `Feral/` Swift 源码零改动；只改 `project.yml`、`Makefile`、`README.md`，并删除 `Packages/DeepSeekTools`。工作区里已有的用户改动（例如 `Feral/Features/Chat/OpenCodeUsageSection.swift`）不要动、不要提交。
- agent 环境无法访问 GitHub；推送、CI、Release、转公开由用户执行，agent 提供逐条命令。
- 每个 task 结束必须跑对应验证并提交；提交信息用 conventional commits。

## Review Focus

- **包身份写错**：README 或 consumer 写成 `package: "DeepSeekTools"`，远程依赖会报 unknown package。由 Task 11 的 bare-repo consumer 和 Task 5 的 consumer-check 覆盖。
- **ASR 格式标错**：`.ogg` / `.opus` 被当成 WAV 上传，服务端拒绝。由 Task 8 覆盖。
- **TTS 中途取消失败**：`cancel()` 后 `events()` 永久挂起或抛错。由 Task 7 覆盖。
- **搜索空 query 发请求**：空白 query 仍走网络。由 Task 6 的特征测试覆盖。
- **TTS 控制字符 JSON 非法**：文本含 U+0001 等控制字符时拼出坏 JSON。由 Task 6 的特征测试覆盖。

## File Structure

新仓库 `/Users/fitz/REPO/deepseek_tools`：

```
Package.swift
README.md
README.zh-CN.md
LICENSE
CHANGELOG.md
CONTRIBUTING.md
SECURITY.md
CODE_OF_CONDUCT.md
.gitignore
.spi.yml
.github/workflows/ci.yml
.github/workflows/consumer-check.yml
.github/ISSUE_TEMPLATE/{bug_report.yml,feature_request.yml,config.yml}
.github/pull_request_template.md
scripts/consumer-check.sh
Sources/DeepSeekTools/
  DeepSeekToolsClient.swift
  DeepSeekToolsError.swift
  ASR/DeepSeekAsr.swift
  Search/DeepSeekSearch.swift
  TTS/DeepSeekTtsSession.swift
  TTS/DeepSeekTtsTransport.swift
  DeepSeekTools.docc/{DeepSeekTools,GettingStarted,SpeechToText,TextToSpeech,WebSearch,ErrorHandling}.md
Tests/DeepSeekToolsTests/{DeepSeekAsrTests,DeepSeekTtsTests,DeepSeekSearchTests}.swift
Examples/DeepSeekToolsCLI/Package.swift
Examples/DeepSeekToolsCLI/Sources/DeepSeekToolsCLIKit/WAVWriter.swift
Examples/DeepSeekToolsCLI/Sources/DeepSeekToolsCLI/main.swift
Examples/DeepSeekToolsCLI/Tests/DeepSeekToolsCLIKitTests/WAVWriterTests.swift
```

Feral 侧修改：

```
project.yml                 # 远端包替换本地 path
Makefile                    # test-package 只跑 StreamTTSCore
README.md                   # 远端依赖、目录结构、本地开发说明
Packages/DeepSeekTools/     # 删除
docs/superpowers/specs/2026-12-11-deepseek-tools-open-source-design.md
docs/superpowers/plans/2026-12-11-deepseek-tools-open-source.md
```

---

### Task 1: 建立独立仓库并导入包

**Files:**
- Create: `/Users/fitz/REPO/deepseek_tools/Package.swift`
- Create: `Sources/DeepSeekTools/{DeepSeekToolsClient,DeepSeekToolsError}.swift`
- Create: `Sources/DeepSeekTools/ASR/DeepSeekAsr.swift`
- Create: `Sources/DeepSeekTools/Search/DeepSeekSearch.swift`
- Create: `Sources/DeepSeekTools/TTS/{DeepSeekTtsSession,DeepSeekTtsTransport}.swift`
- Create: `Tests/DeepSeekToolsTests/{DeepSeekAsrTests,DeepSeekTtsTests,DeepSeekSearchTests}.swift`
- Create: `.gitignore`

**Interfaces:**
- Consumes: Feral 的 `Packages/DeepSeekTools`（源文件、测试、Package.swift）。
- Produces: 可在 `/Users/fitz/REPO/deepseek_tools` 独立 `swift test` 的 `DeepSeekTools` 库。

- [ ] **Step 1: 建目录并复制源码**

```bash
SRC=/Users/fitz/REPO/feral/Packages/DeepSeekTools
DST=/Users/fitz/REPO/deepseek_tools
mkdir -p "$DST/Sources/DeepSeekTools/ASR" \
         "$DST/Sources/DeepSeekTools/TTS" \
         "$DST/Sources/DeepSeekTools/Search" \
         "$DST/Tests/DeepSeekToolsTests"
cp "$SRC/Package.swift" "$DST/Package.swift"
cp "$SRC/Sources/DeepSeekTools/DeepSeekToolsClient.swift" "$DST/Sources/DeepSeekTools/"
cp "$SRC/Sources/DeepSeekTools/DeepSeekToolsError.swift" "$DST/Sources/DeepSeekTools/"
cp "$SRC/Sources/DeepSeekTools/DeepSeekAsr.swift" "$DST/Sources/DeepSeekTools/ASR/"
cp "$SRC/Sources/DeepSeekTools/DeepSeekSearch.swift" "$DST/Sources/DeepSeekTools/Search/"
cp "$SRC/Sources/DeepSeekTools/DeepSeekTtsSession.swift" "$DST/Sources/DeepSeekTools/TTS/"
cp "$SRC/Sources/DeepSeekTools/DeepSeekTtsTransport.swift" "$DST/Sources/DeepSeekTools/TTS/"
cp "$SRC/Tests/DeepSeekToolsTests/"*.swift "$DST/Tests/DeepSeekToolsTests/"
```

- [ ] **Step 2: 写 `.gitignore`**

```gitignore
.build/
.swiftpm/
DerivedData/
.DS_Store
*.xcuserstate
.env
Package.resolved
Examples/DeepSeekToolsCLI/*.wav
```

- [ ] **Step 3: 初始化 git 并加 remote**

```bash
cd /Users/fitz/REPO/deepseek_tools
git init -b main
git remote add origin git@github.com:Fi2zz/deepseek_tools.git
```

- [ ] **Step 4: 跑包测试**

Run: `swift test --package-path /Users/fitz/REPO/deepseek_tools`
Expected: `Test run with 16 tests in 3 suites passed`。

- [ ] **Step 5: 提交**

```bash
cd /Users/fitz/REPO/deepseek_tools
git add -A
git commit -m "chore: import DeepSeekTools package"
```

---

### Task 2: 许可证、变更日志、SPI 清单

**Files:**
- Create: `LICENSE`
- Create: `CHANGELOG.md`
- Create: `.spi.yml`

**Interfaces:**
- Consumes: nothing.
- Produces: MIT 许可证、Keep a Changelog 格式的 `1.0.0` 条目、Swift Package Index 文档目标。

- [ ] **Step 1: 写 MIT LICENSE**

正文用标准 MIT 文本，第一行 `MIT License`，版权行 `Copyright (c) 2026 Fi2zz`。

- [ ] **Step 2: 写 `CHANGELOG.md`**

采用 Keep a Changelog 结构，首个条目：

```markdown
## [1.0.0] - 2026-12-11

### Added
- ASR transcription (`POST /v1/tools/asr`) for WAV and Ogg Opus files.
- Streaming TTS sessions over WebSocket with PCM, WAV and Opus output.
- Web search (`POST /v1/tools/search`) returning summaries and optional content.
- Structured `DeepSeekToolsError` with feature, kind, status, code and message.
```

- [ ] **Step 3: 写 `.spi.yml`**

```yaml
version: 1
builder:
  configs:
    - platform: macos-spm
      documentation_targets: [DeepSeekTools]
    - platform: ios
```

- [ ] **Step 4: 验证**

Run: `cd /Users/fitz/REPO/deepseek_tools && ruby -ryaml -e 'YAML.load_file(".spi.yml"); puts "ok"'`
Expected: `ok`。

Run: `head -1 LICENSE`
Expected: `MIT License`。

- [ ] **Step 5: 提交**

```bash
git add LICENSE CHANGELOG.md .spi.yml
git commit -m "chore: add license, changelog and SPI manifest"
```

---

### Task 3: 英文主 README 与中文镜像

**Files:**
- Create: `README.md`
- Create: `README.zh-CN.md`

**Interfaces:**
- Consumes: 公开 API（`DeepSeekToolsClient`、`DeepSeekSearchResult`、`DeepSeekTtsSession`、`DeepSeekToolsError`）。
- Produces: 外部用户可直接照抄的安装与调用文档；安装片段必须使用 `package: "deepseek_tools"`。

- [ ] **Step 1: 写英文 `README.md`**

必须按顺序包含：

1. 标题 `DeepSeekTools` + 副标题 `Unofficial Swift client for DeepSeek ASR, TTS and Web Search`。
2. 非官方声明：不隶属于 DeepSeek；`/v1/tools/*` 未公开文档化，可能变化。
3. Requirements：Xcode 16+、iOS 16+、macOS 13+。
4. Installation：

```swift
dependencies: [
    .package(url: "https://github.com/Fi2zz/deepseek_tools.git", from: "1.0.0")
]
```

以及 target 依赖：

```swift
.product(name: "DeepSeekTools", package: "deepseek_tools")
```

5. Quick start：`DeepSeekToolsClient(apiKey:)`、`search`、`transcribe(fileURL:)`、`makeTtsSession` + `sendText` / `finishText` / `events()`。
6. Error handling：按 `feature` / `kind` / `status` / `code` / `message` 分类。
7. Platform support、limitations、privacy：音频/文本发给 DeepSeek、可能计费、Key 由调用方保管。
8. Documentation / Example / Contributing / Security / License 链接。
9. CI、License、平台 badges。

- [ ] **Step 2: 写 `README.zh-CN.md`**

完整中文镜像，不是摘要；代码块与英文版一致，只翻译说明文字。

- [ ] **Step 3: 验证安装片段**

Run: `rg -n 'package: "deepseek_tools"|deepseek_tools.git' README.md README.zh-CN.md`
Expected: 两个文件都出现正确身份 `deepseek_tools`，不得出现 `package: "DeepSeekTools"`。

- [ ] **Step 4: 提交**

```bash
git add README.md README.zh-CN.md
git commit -m "docs: add English and Chinese READMEs"
```

---

### Task 4: 协作与社区文件

**Files:**
- Create: `CONTRIBUTING.md`
- Create: `SECURITY.md`
- Create: `CODE_OF_CONDUCT.md`
- Create: `.github/ISSUE_TEMPLATE/bug_report.yml`
- Create: `.github/ISSUE_TEMPLATE/feature_request.yml`
- Create: `.github/ISSUE_TEMPLATE/config.yml`
- Create: `.github/pull_request_template.md`

**Interfaces:**
- Consumes: `swift build` / `swift test` / 示例构建命令。
- Produces: 贡献流程、漏洞报告渠道、行为准则、issue/PR 模板。

- [ ] **Step 1: 写 `CONTRIBUTING.md`**

包含：环境要求、`swift build`、`swift test`、`swift build --package-path Examples/DeepSeekToolsCLI`、`swift test --package-path Examples/DeepSeekToolsCLI`；PR 要求测试、英文注释、不加运行时依赖、不提交 Key；公开 API 变更需说明。

- [ ] **Step 2: 写 `SECURITY.md`**

通过 GitHub Security Advisories 私下报告；不要在公开 issue 贴 Key；支持最新 1.x；泄露 Key 后先吊销。

- [ ] **Step 3: 写 `CODE_OF_CONDUCT.md`**

Contributor Covenant 2.1，执行联系方式为 GitHub `@Fi2zz`。

- [ ] **Step 4: 写 issue / PR 模板**

- bug report 必填：版本、平台、最小复现、脱敏日志。
- feature request 必填：使用场景、期望 API、替代方案。
- `config.yml`：关闭 blank issue，链接 Security Advisories。
- PR 模板：改了什么、为什么、如何测试、是否改公开 API。

- [ ] **Step 5: 验证 YAML 与文件**

Run: `cd /Users/fitz/REPO/deepseek_tools && ruby -ryaml -e 'Dir[".github/ISSUE_TEMPLATE/*.yml"].each { |f| YAML.load_file(f) }; puts "ok"'`
Expected: `ok`。

- [ ] **Step 6: 提交**

```bash
git add CONTRIBUTING.md SECURITY.md CODE_OF_CONDUCT.md .github
git commit -m "docs: add contribution, security and community files"
```

---

### Task 5: CI 与 consumer-check workflow

**Files:**
- Create: `.github/workflows/ci.yml`
- Create: `.github/workflows/consumer-check.yml`
- Create: `scripts/consumer-check.sh`

**Interfaces:**
- Consumes: 公开仓库 HTTPS URL、`1.0.0` tag、`package: "deepseek_tools"`。
- Produces: 每次 push/PR 的 build+test；每次 Release 的远端 consumer 构建验证。

- [ ] **Step 1: 写 `scripts/consumer-check.sh`**

```bash
#!/usr/bin/env bash
set -euo pipefail

url="${1:?usage: consumer-check.sh <package-url> <version>}"
version="${2:?usage: consumer-check.sh <package-url> <version>}"
work="$(mktemp -d "${TMPDIR:-/tmp}/deepseek-tools-consumer.XXXXXX")"
trap 'rm -rf "$work"' EXIT

mkdir -p "$work/Sources/Consumer"
cat > "$work/Package.swift" <<EOF
// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Consumer",
    platforms: [.macOS(.v13)],
    dependencies: [
        .package(url: "${url}", from: "${version}")
    ],
    targets: [
        .executableTarget(
            name: "Consumer",
            dependencies: [.product(name: "DeepSeekTools", package: "deepseek_tools")]
        )
    ]
)
EOF

cat > "$work/Sources/Consumer/main.swift" <<'EOF'
import DeepSeekTools

print(DeepSeekToolsClient.defaultBaseURL)
EOF

swift build --package-path "$work" --cache-path "$work/.cache" --scratch-path "$work/.build"
```

- [ ] **Step 2: 写 `ci.yml`**

```yaml
name: CI

on:
  push:
    branches: [main]
  pull_request:

permissions:
  contents: read

jobs:
  test:
    runs-on: macos-15
    steps:
      - uses: actions/checkout@v4
      - name: Swift version
        run: swift --version
      - name: Build release
        run: swift build -c release
      - name: Test library
        run: swift test
      - name: Build example CLI
        run: swift build --package-path Examples/DeepSeekToolsCLI
      - name: Test example CLI
        run: swift test --package-path Examples/DeepSeekToolsCLI
```

- [ ] **Step 3: 写 `consumer-check.yml`**

```yaml
name: Consumer Check

on:
  release:
    types: [published]
  workflow_dispatch:
    inputs:
      version:
        description: Version to resolve
        required: true
        default: "1.0.0"

permissions:
  contents: read

jobs:
  consumer:
    runs-on: macos-15
    steps:
      - uses: actions/checkout@v4
        with:
          persist-credentials: false
      - name: Resolve version
        id: version
        run: |
          if [ "${{ github.event_name }}" = "release" ]; then
            echo "version=${GITHUB_REF_NAME#v}" >> "$GITHUB_OUTPUT"
          else
            echo "version=${{ inputs.version }}" >> "$GITHUB_OUTPUT"
          fi
      - name: Build consumer
        env:
          GIT_TERMINAL_PROMPT: "0"
        run: ./scripts/consumer-check.sh "https://github.com/Fi2zz/deepseek_tools.git" "${{ steps.version.outputs.version }}"
```

- [ ] **Step 4: 验证脚本语法与 YAML**

```bash
cd /Users/fitz/REPO/deepseek_tools
chmod +x scripts/consumer-check.sh
bash -n scripts/consumer-check.sh
ruby -ryaml -e 'Dir[".github/workflows/*.yml"].each { |f| YAML.load_file(f) }; puts "ok"'
```

Expected: `ok`。

- [ ] **Step 5: 提交**

```bash
git add scripts .github/workflows
git commit -m "ci: add test and consumer-check workflows"
```

---

### Task 6: 源码/测试英文化 + 两个特征测试

**Files:**
- Modify: `Sources/DeepSeekTools/*.swift`、`Sources/DeepSeekTools/{ASR,Search,TTS}/*.swift`
- Modify: `Tests/DeepSeekToolsTests/*.swift`

**Interfaces:**
- Consumes: 现有行为。
- Produces: 全英文注释/测试名；空白 query 不发请求、TTS 控制字符正确转义的行为锁定。

- [ ] **Step 1: 翻译源码注释**

把 `Sources/DeepSeekTools` 下所有中文注释翻成英文。不改代码、不改行为。public 符号的 `///` 注释同时补充参数、返回值、抛错条件。

- [ ] **Step 2: 翻译测试显示名与注释**

把 `@Suite` / `@Test` 的显示名和测试注释翻成英文。保留测试数据里的中文（`你好`、`内容未通过审核`、`他说...`）。

- [ ] **Step 3: 加空白 query 特征测试**

在 `DeepSeekSearchTests` 增加：

```swift
@Test("Whitespace-only query returns no results without a request")
func searchWhitespaceQuery() async throws {
    MockSearchURLProtocol.respond(status: 200, body: #"{"results":[]}"#)
    let client = DeepSeekToolsClient(apiKey: "sk-test", session: session())

    let results = try await client.search("  \n\t ")

    #expect(results.isEmpty)
    #expect(MockSearchURLProtocol.requests.isEmpty)
}
```

- [ ] **Step 4: 加 TTS 控制字符特征测试**

在 `DeepSeekTtsTests` 增加：

```swift
@Test("Control characters are escaped as \\uXXXX")
func escapesControlCharacters() async throws {
    let fake = FakeTtsTransport()
    let session = DeepSeekTtsSession(transport: fake)

    try await session.sendText("a\u{0001}b")

    #expect(fake.sent == [#"{"event":"text","text":"a\u0001b"}"#])
}
```

- [ ] **Step 5: 跑测试**

Run: `swift test --package-path /Users/fitz/REPO/deepseek_tools`
Expected: 所有测试通过（新增 2 个；若特征测试失败，修实现而不是改测试）。

- [ ] **Step 6: 验证中文只留在测试数据里**

Run: `rg --pcre2 '\p{Han}' Sources/DeepSeekTools`
Expected: 无输出。

Run: `rg --pcre2 '\p{Han}' Tests/DeepSeekToolsTests`
Expected: 只剩 `你好`、`内容未通过审核`、`他说...` 等测试数据行。

- [ ] **Step 7: 提交**

```bash
git add Sources Tests
git commit -m "docs: translate source comments and test names to English"
```

---

### Task 7: TTS 会话并发与取消语义

**Files:**
- Modify: `Sources/DeepSeekTools/TTS/DeepSeekTtsSession.swift`
- Modify: `Tests/DeepSeekToolsTests/DeepSeekTtsTests.swift`

**Interfaces:**
- Consumes: `DeepSeekTtsSession(transport:)`、`TtsTransport`。
- Produces: `DeepSeekTtsSession: Sendable`；`cancel()` 幂等；取消后 `events()` 不抛错、直接结束。

- [ ] **Step 1: 写失败测试**

在 `DeepSeekTtsTests` 增加：

```swift
@Test("DeepSeekTtsSession is Sendable")
func sessionIsSendable() {
    func requireSendable<T: Sendable>(_: T.Type) {}
    requireSendable(DeepSeekTtsSession.self)
}

@Test("cancel is idempotent")
func cancelIsIdempotent() {
    let fake = FakeTtsTransport()
    let session = DeepSeekTtsSession(transport: fake)

    session.cancel()
    session.cancel()

    #expect(fake.cancelCount == 1)
}

@Test("cancel while streaming finishes without throwing")
func cancelWhileStreaming() async throws {
    let fake = BlockingTtsTransport(incoming: [.audio(Data([0x01]))])
    let session = DeepSeekTtsSession(transport: fake)
    let log = EventLog()

    let task = Task<Bool, Never> {
        do {
            for try await event in session.events() { await log.append(event) }
            return true
        } catch {
            return false
        }
    }

    for _ in 0..<100 {
        if await log.count == 1 { break }
        try? await Task.sleep(for: .milliseconds(10))
    }
    #expect(await log.count == 1)

    session.cancel()

    #expect(await task.value, "intentional cancel should finish without throwing")
    #expect(await eventually { fake.isCancelled })
}
```

需要给 `FakeTtsTransport` 加 `private(set) var cancelCount = 0`，`cancel()` 里自增；并加：

```swift
actor EventLog {
    private(set) var events: [DeepSeekTtsEvent] = []
    func append(_ event: DeepSeekTtsEvent) { events.append(event) }
    var count: Int { events.count }
}
```

- [ ] **Step 2: 跑测试确认失败**

Run: `swift test --package-path /Users/fitz/REPO/deepseek_tools --filter DeepSeekTtsTests`
Expected: 编译失败，`DeepSeekTtsSession` 不满足 `Sendable`。先补 `@unchecked Sendable` 让测试可运行，此时 `cancelIsIdempotent` / `cancelWhileStreaming` 会失败；再实现取消逻辑。

- [ ] **Step 3: 实现**

在 `DeepSeekTtsSession`：

- 声明 `public final class DeepSeekTtsSession: @unchecked Sendable`。
- 加 `private let lock = NSLock()`、`private var cancelled = false`。
- `cancel()` 先加锁检查，只转发一次 `transport.cancel()`。
- `events()` 的 catch 里，如果 `isCancelled` 为真，调用 `continuation.finish()` 并返回；否则按现有逻辑抛 `DeepSeekToolsError`。
- `events()` 在每次 yield `.audio` 前检查 `isCancelled`，已取消就结束，不再送出剩余音频。
- 在类文档里写明：单消费者、一次性会话、`sendText`/`finishText` 可在其它 task 调用，`events()` 只能消费一次。

- [ ] **Step 4: 跑测试确认通过**

Run: `swift test --package-path /Users/fitz/REPO/deepseek_tools --filter DeepSeekTtsTests`
Expected: PASS。

- [ ] **Step 5: 提交**

```bash
git add Sources/DeepSeekTools/TTS/DeepSeekTtsSession.swift Tests/DeepSeekToolsTests/DeepSeekTtsTests.swift
git commit -m "feat: make TTS session cancellation safe and Sendable"
```

---

### Task 8: ASR 按扩展名设置 multipart 格式

**Files:**
- Modify: `Sources/DeepSeekTools/ASR/DeepSeekAsr.swift`
- Modify: `Tests/DeepSeekToolsTests/DeepSeekAsrTests.swift`

**Interfaces:**
- Consumes: `transcribe(fileURL:)`、现有 mock ASR 测试。
- Produces: `.wav` → `speech.wav` / `audio/wav`；`.ogg` → `speech.ogg` / `audio/ogg`；`.opus` → `speech.opus` / `audio/ogg`；其它 → WAV。

- [ ] **Step 1: 写失败测试**

把 `TemporaryAudioFile.make` 改成支持扩展名：

```swift
static func make(bytes: Int = 8, fileExtension ext: String = "wav") throws -> URL {
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("asr-\(UUID().uuidString).\(ext)")
    try Data(repeating: 0x42, count: bytes).write(to: url)
    return url
}
```

增加：

```swift
@Test("Ogg and Opus files use audio/ogg")
func oggContentType() async throws {
    for ext in ["ogg", "opus"] {
        let url = try TemporaryAudioFile.make(fileExtension: ext)
        defer { try? FileManager.default.removeItem(at: url) }
        MockAsrURLProtocol.respond(status: 200, body: #"{"text":"ok"}"#)

        _ = try await client().transcribe(fileURL: url)

        let body = try #require(MockAsrURLProtocol.lastRequest?.bodyData)
        let text = String(decoding: body, as: UTF8.self)
        #expect(text.contains("filename=\"speech.\(ext)\""))
        #expect(text.contains("Content-Type: audio/ogg"))
    }
}

@Test("Unknown extensions fall back to WAV")
func unknownExtensionFallsBackToWav() async throws {
    let url = try TemporaryAudioFile.make(fileExtension: "bin")
    defer { try? FileManager.default.removeItem(at: url) }
    MockAsrURLProtocol.respond(status: 200, body: #"{"text":"ok"}"#)

    _ = try await client().transcribe(fileURL: url)

    let body = try #require(MockAsrURLProtocol.lastRequest?.bodyData)
    let text = String(decoding: body, as: UTF8.self)
    #expect(text.contains("filename=\"speech.wav\""))
    #expect(text.contains("Content-Type: audio/wav"))
}
```

- [ ] **Step 2: 跑测试确认失败**

Run: `swift test --package-path /Users/fitz/REPO/deepseek_tools --filter DeepSeekAsrTests`
Expected: `oggContentType` 失败，因为仍发送 `audio/wav`。

- [ ] **Step 3: 实现**

增加内部函数：

```swift
static func multipartFormat(for fileURL: URL) -> (filename: String, contentType: String) {
    switch fileURL.pathExtension.lowercased() {
    case "ogg":  return ("speech.ogg", "audio/ogg")
    case "opus": return ("speech.opus", "audio/ogg")
    default:     return ("speech.wav", "audio/wav")
    }
}
```

把 `multipartBody` 改成 `multipartBody(boundary:fileData:filename:contentType:)`，在 `transcribe` 里用 `multipartFormat` 的结果。

- [ ] **Step 4: 跑测试确认通过**

Run: `swift test --package-path /Users/fitz/REPO/deepseek_tools --filter DeepSeekAsrTests`
Expected: PASS。

- [ ] **Step 5: 提交**

```bash
git add Sources/DeepSeekTools/ASR/DeepSeekAsr.swift Tests/DeepSeekToolsTests/DeepSeekAsrTests.swift
git commit -m "fix: infer ASR multipart content type from file extension"
```

---

### Task 9: DocC catalog

**Files:**
- Create: `Sources/DeepSeekTools/DeepSeekTools.docc/DeepSeekTools.md`
- Create: `Sources/DeepSeekTools/DeepSeekTools.docc/GettingStarted.md`
- Create: `Sources/DeepSeekTools/DeepSeekTools.docc/SpeechToText.md`
- Create: `Sources/DeepSeekTools/DeepSeekTools.docc/TextToSpeech.md`
- Create: `Sources/DeepSeekTools/DeepSeekTools.docc/WebSearch.md`
- Create: `Sources/DeepSeekTools/DeepSeekTools.docc/ErrorHandling.md`

**Interfaces:**
- Consumes: public API 与 README 内容。
- Produces: 可在 Swift Package Index / Xcode 中构建的 DocC 文档。

- [ ] **Step 1: 写落地页**

`DeepSeekTools.md` 包含 `# DeepSeekTools`、非官方声明、平台支持、安装方式、功能列表、到五篇文章的链接。

- [ ] **Step 2: 写 Getting Started**

`GettingStarted.md`：创建 client、Key 来源、第一个 search/transcribe/TTS 调用。

- [ ] **Step 3: 写三个功能页**

- `SpeechToText.md`：文件格式、8 MiB 限制、120 秒服务端限制、结构化错误。
- `TextToSpeech.md`：会话生命周期、`sendText` / `finishText` / `events()`、单消费者、取消、PCM/WAV/Opus。
- `WebSearch.md`：query 截断、`count`、`needContent`、结果字段、4 MiB 响应上限。

- [ ] **Step 4: 写 Error Handling**

`ErrorHandling.md`：`feature` / `kind` / `status` / `code` / `message` 每个字段的含义与处理建议；说明库不重试。

- [ ] **Step 5: 验证**

```bash
cd /Users/fitz/REPO/deepseek_tools
test "$(find Sources/DeepSeekTools/DeepSeekTools.docc -name '*.md' | wc -l | tr -d ' ')" = 6
swift build
```

Expected: 文件数 6，构建成功。DocC 的完整编译交给 Swift Package Index 或 Xcode 验证；本仓库不引入 DocC plugin。

- [ ] **Step 6: 提交**

```bash
git add Sources/DeepSeekTools/DeepSeekTools.docc
git commit -m "docs: add DocC catalog"
```

---

### Task 10: macOS CLI 示例

**Files:**
- Create: `Examples/DeepSeekToolsCLI/Package.swift`
- Create: `Examples/DeepSeekToolsCLI/Sources/DeepSeekToolsCLIKit/WAVWriter.swift`
- Create: `Examples/DeepSeekToolsCLI/Sources/DeepSeekToolsCLI/main.swift`
- Create: `Examples/DeepSeekToolsCLI/Tests/DeepSeekToolsCLIKitTests/WAVWriterTests.swift`

**Interfaces:**
- Consumes: `DeepSeekTools` 的 search / transcribe / TTS API。
- Produces: `deepseek-tools` 可执行文件；`WAVWriter.wavData(pcm:sampleRate:channels:bitsPerSample:) -> Data`。

- [ ] **Step 1: 写 `Package.swift`**

```swift
// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "DeepSeekToolsCLI",
    platforms: [.macOS(.v13)],
    products: [
        .executable(name: "deepseek-tools", targets: ["DeepSeekToolsCLI"])
    ],
    dependencies: [
        .package(path: "../..")
    ],
    targets: [
        .target(
            name: "DeepSeekToolsCLIKit",
            dependencies: [.product(name: "DeepSeekTools", package: "deepseek_tools")],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .executableTarget(
            name: "DeepSeekToolsCLI",
            dependencies: ["DeepSeekToolsCLIKit"],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .testTarget(
            name: "DeepSeekToolsCLIKitTests",
            dependencies: ["DeepSeekToolsCLIKit"],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
    ]
)
```

- [ ] **Step 2: 写失败的 WAV 测试**

```swift
import Foundation
import Testing
@testable import DeepSeekToolsCLIKit

@Suite("WAVWriter")
struct WAVWriterTests {
    @Test("writes a 24 kHz mono 16-bit WAV container")
    func wavHeader() {
        let pcm = Data([0x01, 0x02, 0x03, 0x04])
        let wav = WAVWriter.wavData(pcm: pcm)

        #expect(wav.count == 48)
        #expect(String(decoding: wav[0..<4], as: UTF8.self) == "RIFF")
        #expect(String(decoding: wav[8..<12], as: UTF8.self) == "WAVE")
        #expect(String(decoding: wav[12..<16], as: UTF8.self) == "fmt ")
        #expect(String(decoding: wav[36..<40], as: UTF8.self) == "data")
        #expect(le32(wav, 24) == 24_000)
        #expect(le16(wav, 22) == 1)
        #expect(le16(wav, 34) == 16)
        #expect(le32(wav, 40) == 4)
    }

    private func le16(_ data: Data, _ offset: Int) -> UInt16 {
        UInt16(data[offset]) | (UInt16(data[offset + 1]) << 8)
    }

    private func le32(_ data: Data, _ offset: Int) -> UInt32 {
        UInt32(data[offset])
            | (UInt32(data[offset + 1]) << 8)
            | (UInt32(data[offset + 2]) << 16)
            | (UInt32(data[offset + 3]) << 24)
    }
}
```

- [ ] **Step 3: 跑测试确认失败**

Run: `swift test --package-path /Users/fitz/REPO/deepseek_tools/Examples/DeepSeekToolsCLI`
Expected: 编译失败，`WAVWriter` 不存在。

- [ ] **Step 4: 实现 `WAVWriter`**

`WAVWriter.wavData(pcm:sampleRate:channels:bitsPerSample:)` 默认 `24_000 / 1 / 16`，生成 44 字节 RIFF/WAVE 头 + PCM 数据。写小端字段。

- [ ] **Step 5: 实现 CLI**

`main.swift` 手写解析，不引入依赖：

- `deepseek-tools --help` 打印用法并退出 0。
- `deepseek-tools search <query...>` 打印标题、URL、摘要。
- `deepseek-tools transcribe <file>` 打印文字。
- `deepseek-tools tts <text...> [--out path]` 收集 `.audio` 数据，写 WAV，打印输出路径。
- Key：`DEEPSEEK_API_KEY`；缺失时打印用法到 stderr 并退出 1。
- 端点：`DEEPSEEK_BASE_URL` 可覆盖。
- 不打印 Key。

- [ ] **Step 6: 验证**

```bash
cd /Users/fitz/REPO/deepseek_tools
swift test --package-path Examples/DeepSeekToolsCLI
swift build --package-path Examples/DeepSeekToolsCLI
swift run --package-path Examples/DeepSeekToolsCLI deepseek-tools --help
```

Expected: 测试通过、构建成功、用法输出包含 `Usage:`。

- [ ] **Step 7: 提交**

```bash
git add Examples/DeepSeekToolsCLI
git commit -m "feat: add example CLI"
```

---

### Task 11: 1.0.0 审计、tag 与本地 consumer 验证

**Files:**
- Modify: 仅当审计发现问题时，修对应文件。
- Tag: `1.0.0`

**Interfaces:**
- Consumes: 前十个 task 的成果。
- Produces: 本地 `1.0.0` tag；一个能从 bare clone 按版本解析并编译的包。

- [ ] **Step 1: 全量构建与测试**

```bash
cd /Users/fitz/REPO/deepseek_tools
swift build -c release
swift test
swift build --package-path Examples/DeepSeekToolsCLI
swift test --package-path Examples/DeepSeekToolsCLI
```

Expected: 全部成功。

- [ ] **Step 2: public API 审计**

Run: `rg -n '^\\s*public ' Sources/DeepSeekTools`
逐项对照设计 §6，确认：

- 所有现有 public 符号仍在：`DeepSeekToolsClient` 的 `apiKey` / `session` / `baseURL`、两个 init、`DeepSeekSearchResult.init`、`DeepSeekToolsError.init`。
- 没有意外的内部辅助类型变成 public。
- 每个 public 符号有英文 DocC 注释。

- [ ] **Step 3: 检查中文与密钥**

```bash
rg --pcre2 '\p{Han}' Sources/DeepSeekTools
rg -n 'sk-[A-Za-z0-9]{20,}' . --glob '!CHANGELOG.md'
git status --short
```

Expected: 第一条无输出；第二条无真实 Key（测试夹具只有 `sk-test` 这类短串，不会命中 20 位以上）；`git status` 干净（或只有预期修改）。

- [ ] **Step 4: 提交审计修改（仅在 Step 2 / Step 3 有改动时）**

```bash
if ! git diff --quiet || ! git diff --cached --quiet; then
  git add -A
  git commit -m "chore: prepare 1.0.0"
fi
```

- [ ] **Step 5: 打本地 tag**

```bash
git tag -a 1.0.0 -m "DeepSeekTools 1.0.0"
git tag -n
```

Expected: 显示 `1.0.0 DeepSeekTools 1.0.0`。如果接下来的 consumer check 失败，修完后先 `git tag -d 1.0.0`，再重打 tag。

- [ ] **Step 6: 用 bare clone 做本地 consumer 验证**

```bash
rm -rf /tmp/deepseek_tools.git
git clone --bare /Users/fitz/REPO/deepseek_tools /tmp/deepseek_tools.git
cd /Users/fitz/REPO/deepseek_tools
./scripts/consumer-check.sh file:///tmp/deepseek_tools.git 1.0.0
```

Expected: 最后输出 `Build complete!`。这验证了 tag、Package.swift、product 名和 `package: "deepseek_tools"`；HTTPS 由发布后的 consumer-check 验证。

- [ ] **Step 7: 确认远端状态**

```bash
git remote -v
git log --oneline --decorate -5
git status --short
```

Expected: remote 指向 `git@github.com:Fi2zz/deepseek_tools.git`；工作区干净；`HEAD` 带 `tag: 1.0.0`。

---

### Task 12: Feral 改用远端依赖

**Files:**
- Modify: `project.yml`
- Modify: `Makefile`
- Delete: `Packages/DeepSeekTools/`

**Interfaces:**
- Consumes: 新仓库本地 tag `1.0.0`。
- Produces: Feral 通过 SSH 远端按 `exactVersion: "1.0.0"` 依赖 DeepSeekTools；本地包删除。

- [ ] **Step 1: 改 `project.yml`**

把：

```yaml
  DeepSeekTools:
    path: Packages/DeepSeekTools
```

改成：

```yaml
  DeepSeekTools:
    url: ssh://git@github.com/Fi2zz/deepseek_tools.git
    exactVersion: "1.0.0"
```

两个 target 里的 `package: DeepSeekTools` 依赖保持不变。

- [ ] **Step 2: 删除本地包**

```bash
cd /Users/fitz/REPO/feral
rm -rf Packages/DeepSeekTools
```

- [ ] **Step 3: 改 `Makefile`**

把：

```make
test-package: ## 跑 DeepSeekTools 与 StreamTTSCore 包单测
	@swift test --package-path Packages/DeepSeekTools
	@swift test --package-path Packages/StreamTTSCore
```

改成：

```make
test-package: ## 跑 StreamTTSCore 包单测
	@swift test --package-path Packages/StreamTTSCore
```

- [ ] **Step 4: 生成工程并验证引用**

```bash
cd /Users/fitz/REPO/feral
make generate
grep -n 'deepseek_tools.git' Feral.xcodeproj/project.pbxproj
grep -n 'XCRemoteSwiftPackageReference' Feral.xcodeproj/project.pbxproj | head
```

Expected: `make generate` 成功；pbxproj 出现 `deepseek_tools.git` 和远端包引用。XcodeGen 不解析包，所以不需要 GitHub 网络。

- [ ] **Step 5: 验证本地包测试目标**

```bash
cd /Users/fitz/REPO/feral
make test-package
```

Expected: StreamTTSCore 测试通过；不再尝试 `Packages/DeepSeekTools`。

- [ ] **Step 6: 确认没有改 Feral 源码**

```bash
git status --short
git diff --stat
```

Expected: 本计划只产生 `project.yml`、`Makefile`、删除的 `Packages/DeepSeekTools/`；`Feral/` 下没有本计划的改动。工作区里已有的用户改动（`OpenCodeUsageSection.swift`）和 `docs/superpowers` 下未跟踪的设计/计划文档会出现在 `git status`，不要动它们。

- [ ] **Step 7: 提交**

```bash
git add -A -- project.yml Makefile Packages/DeepSeekTools
git commit -m "chore: depend on DeepSeekTools 1.0.0 from remote"
```

---

### Task 13: 更新 Feral README

**Files:**
- Modify: `README.md`

**Interfaces:**
- Consumes: 新远端依赖与 `make test-package` 行为。
- Produces: 不再引用本地 DeepSeekTools 路径的当前文档。

- [ ] **Step 1: 更新测试说明**

把「跑两个包的单测」改成「跑 StreamTTSCore 单测 + 模拟器上全部用例」，并说明 DeepSeekTools 的测试在独立仓库 CI 跑。

- [ ] **Step 2: 更新语音/搜索段落**

把「DeepSeek 客户端在本地 Swift Package `Packages/DeepSeekTools`」改成独立仓库链接：

```markdown
DeepSeek 客户端在独立仓库 [Fi2zz/deepseek_tools](https://github.com/Fi2zz/deepseek_tools)，
按 `1.0.0` 版本依赖；ASR/TTS/搜索共用 `DeepSeekToolsClient` 和一把 Key。
```

- [ ] **Step 3: 更新目录结构**

删除 `Packages/DeepSeekTools/` 行，保留 `Packages/StreamTTSCore/`，并加一行说明远端依赖。

- [ ] **Step 4: 加本地开发说明**

在包管理/快速开始附近加：

```markdown
改 DeepSeekTools 时，在 Xcode 的 Package Dependencies 里对 DeepSeekTools 选
「Use Local Package」，指到 `../deepseek_tools`；`make generate` 重生成工程后需要重选。
```

- [ ] **Step 5: 验证无旧路径**

```bash
cd /Users/fitz/REPO/feral
rg -n 'Packages/DeepSeekTools|本地 Swift Package' README.md Makefile project.yml
```

Expected: 无输出。

- [ ] **Step 6: 提交**

```bash
git add README.md
git commit -m "docs: document DeepSeekTools remote dependency"
```

---

### Task 14: 最终检查与发布交接

**Files:**
- Modify: `docs/superpowers/specs/2026-12-11-deepseek-tools-open-source-design.md`（仅在需要补状态时）
- Create/commit: `docs/superpowers/plans/2026-12-11-deepseek-tools-open-source.md`

**Interfaces:**
- Consumes: 新仓库与 Feral 的全部改动。
- Produces: 可执行的用户发布清单；设计/计划文档入库。

- [ ] **Step 1: 跑最后一轮本地验证**

```bash
cd /Users/fitz/REPO/deepseek_tools
swift build -c release
swift test
swift test --package-path Examples/DeepSeekToolsCLI
rm -rf /tmp/deepseek_tools.git
git clone --bare /Users/fitz/REPO/deepseek_tools /tmp/deepseek_tools.git
./scripts/consumer-check.sh file:///tmp/deepseek_tools.git 1.0.0

cd /Users/fitz/REPO/feral
make test-package
```

Expected: 全部通过。

- [ ] **Step 2: 提交设计与计划文档**

```bash
cd /Users/fitz/REPO/feral
git add docs/superpowers/specs/2026-12-11-deepseek-tools-open-source-design.md \
        docs/superpowers/plans/2026-12-11-deepseek-tools-open-source.md
git commit -m "docs: add DeepSeekTools open-source design and plan"
```

- [ ] **Step 3: 输出交接命令给用户**

新仓库：

```bash
cd /Users/fitz/REPO/deepseek_tools
git remote -v
git log --oneline --decorate -5
git tag -n
git push -u origin main
```

如果远端不是空仓库，先按 GitHub 提示 `git pull --rebase origin main` 再推。等 CI 绿；在 GitHub 把仓库转公开；然后：

```bash
git push origin 1.0.0
```

在 GitHub Releases 里用 `1.0.0` tag 创建 Release。Release 发布后 consumer-check 自动运行。

- [ ] **Step 4: 用户检查点**

1. 首次 `git push` 后 CI 绿。
2. 转公开后匿名 HTTPS clone 成功。
3. `1.0.0` tag 已推送。
4. Release 发布后 consumer-check 绿。
5. Feral 侧：

```bash
cd /Users/fitz/REPO/feral
make generate
make test-package
make test
git push
```

全部通过后，开源发布完成。
