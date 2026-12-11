# 存储清理 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 远程电脑缓存自动限额淘汰，聊天数据在设置页可查看占用并手动清理（可只清附件）。

**Architecture:** 纯计算放进 `Core/Storage` 的小类型（可单测），`RemoteCache` 增加大小上限与清理接口，`ChatStore` 增加存储报告与仅清附件的方法，SwiftUI 只做薄壳：设置页新增「存储」分组，清理页由 `ChatDataCleanupModel` 驱动。

**Tech Stack:** SwiftUI、SwiftData、Swift Testing（`import Testing`）、XcodeGen。

**Spec:** `docs/superpowers/specs/2026-12-07-storage-cleanup-design.md`

## Global Constraints

- iOS 26+，Swift 5 语言模式，`SWIFT_STRICT_CONCURRENCY: minimal`。
- 测试用 Swift Testing（`@Suite` / `@Test` / `#expect`），不用 XCTest。
- 界面文案用中文，风格与现有设置页一致。
- 新文件放进 `Feral/` 或 `FeralTests/` 目录即可，XcodeGen 自动收录，不改 `project.yml`。
- 仓库里已有未提交的用户改动：**每次提交只 `git add` 本任务列出的文件，绝不 `git add -A` 或 `git add .`**。
- 提交信息跟随现有风格：`feat(chat): …` / `feat(remote): …` / `test(chat): …`，正文一句中文说明。

## Review Focus

1. 清理远程缓存时 `outbox.json` 必须保留（用户还没发出去的消息不能丢）→ Task 3 测试。
2. 只清附件后消息文字、思考仍在，会话不消失 → Task 4 测试。
3. 删除当前正在查看的会话后不崩溃，并进入新会话 → Task 4 测试。
4. 缓存目录不存在或为空时，统计为 0、清理不报错 → Task 2、Task 3 测试。
5. 多台电脑的缓存要一起清，不只清当前电脑 → Task 3 测试。

---

### Task 1: 存储占用统计基础

**Files:**
- Create: `Feral/Core/Storage/StorageUsage.swift`
- Create: `Feral/Core/Storage/StorageFormat.swift`
- Test: `FeralTests/StorageUsageTests.swift`

**Interfaces:**
- Consumes: `KimiChatMessage`（`content` / `reasoning` / `searchSnapshot` / `subagentSnapshot` / `attachments` / `conversationID`）、`ChatAttachment`（`textData` / `imageData`）。
- Produces:
  - `nonisolated struct StorageUsage: Equatable, Sendable { var textBytes: Int; var attachmentBytes: Int; init(textBytes: Int = 0, attachmentBytes: Int = 0); var totalBytes: Int; static let zero: StorageUsage }`
  - `nonisolated struct ConversationStorage: Identifiable, Equatable { var id: UUID; var title: String; var messageCount: Int; var lastActiveAt: Date; var usage: StorageUsage }`
  - `nonisolated enum StorageSizing { static func bytes(_ text: String) -> Int; static func textBytes(of message: KimiChatMessage) -> Int; static func attachmentBytes(of attachment: ChatAttachment) -> Int; static func usage(of messages: [KimiChatMessage]) -> StorageUsage; static func byConversation(_ messages: [KimiChatMessage]) -> [UUID: StorageUsage] }`
  - `nonisolated enum StorageFormat { static func text(for bytes: Int) -> String }`

- [ ] **Step 1: 写失败测试**

`FeralTests/StorageUsageTests.swift`：

```swift
import Foundation
import Testing

@testable import Feral

@MainActor
@Suite("存储占用统计")
struct StorageUsageTests {
    @Test("文字按 UTF-8 字节累积")
    func textBytes() {
        let message = KimiChatMessage(
            role: .user,
            content: "你好",          // 6 字节
            reasoning: "想",          // 3 字节
            searchSnapshot: "[]",     // 2 字节
            subagentSnapshot: ""
        )

        #expect(StorageSizing.textBytes(of: message) == 11)
    }

    @Test("附件按 textData 与 imageData 计数")
    func attachmentBytes() {
        let file = ChatAttachment(
            kind: .textFile, fileName: "a.txt",
            textData: Data(repeating: 1, count: 40)
        )
        let image = ChatAttachment(
            kind: .image, fileName: "b.jpg",
            imageData: Data(repeating: 2, count: 60)
        )

        #expect(StorageSizing.attachmentBytes(of: file) == 40)
        #expect(StorageSizing.attachmentBytes(of: image) == 60)
    }

    @Test("按会话汇总文字与附件")
    func byConversation() {
        let a = UUID()
        let b = UUID()
        let first = KimiChatMessage(role: .user, content: "aaa", conversationID: a)
        let second = KimiChatMessage(role: .assistant, content: "bb", conversationID: a)
        let attachment = ChatAttachment(
            kind: .image, fileName: "x", imageData: Data(repeating: 0, count: 7)
        )
        second.attachments = [attachment]
        let third = KimiChatMessage(role: .user, content: "c", conversationID: b)

        let usage = StorageSizing.byConversation([first, second, third])

        #expect(usage[a] == StorageUsage(textBytes: 5, attachmentBytes: 7))
        #expect(usage[b] == StorageUsage(textBytes: 1))
    }

    @Test("字节文案")
    func format() {
        #expect(StorageFormat.text(for: 0) == "0 B")
        #expect(StorageFormat.text(for: 512) == "512 B")
        #expect(StorageFormat.text(for: 1024) == "1.0 KB")
        #expect(StorageFormat.text(for: 1536) == "1.5 KB")
        #expect(StorageFormat.text(for: 1_048_576) == "1.0 MB")
    }
}
```

- [ ] **Step 2: 跑测试确认失败**

先 `make generate`，再：

```bash
xcodebuild test -project Feral.xcodeproj -scheme Feral -configuration Debug \
  -destination 'platform=iOS Simulator,name=iPhone 17' -derivedDataPath .build/DerivedData \
  -only-testing:FeralTests/StorageUsageTests
```

Expected: 编译失败，`cannot find 'StorageSizing' in scope`。

- [ ] **Step 3: 实现 `StorageUsage` 与 `StorageFormat`**

`Feral/Core/Storage/StorageUsage.swift`：`StorageUsage`、`ConversationStorage`、`StorageSizing` 三个类型，如上接口。`textBytes(of:)` 是四个字符串字段 UTF-8 字节之和；`attachmentBytes(of:)` 是 `textData.count + imageData.count`（nil 记 0）；`byConversation` 按 `conversationID` 分组后各自 `usage(of:)`。

`Feral/Core/Storage/StorageFormat.swift`：以 1024 为进制，`B` 不带小数，`KB` / `MB` / `GB` 固定一位小数（`String(format: "%.1f %@", value, unit)`），负数按 0 处理。

- [ ] **Step 4: 跑测试确认通过**

同 Step 2 的命令。Expected: `Test run with 4 tests passed`。

- [ ] **Step 5: 提交**

```bash
git add Feral/Core/Storage/StorageUsage.swift Feral/Core/Storage/StorageFormat.swift FeralTests/StorageUsageTests.swift
git commit -m "feat(chat): 存储占用统计基础"
```

---

### Task 2: RemoteCache 大小上限

**Files:**
- Modify: `Feral/Core/Remote/RemoteCache.swift:84-164`
- Test: `FeralTests/RemoteFilesShellCacheTests.swift`（文件末尾追加新 suite）

**Interfaces:**
- Consumes: 现有 `read` / `write` / `saveMessages`。
- Produces:
  - `static let defaultSizeLimit: Int`（100 MB）
  - `static var defaultRoot: URL`
  - `init(serverID: String, sizeLimit: Int = RemoteCache.defaultSizeLimit)`
  - `init(root: URL, sizeLimit: Int = RemoteCache.defaultSizeLimit)`
  - `func prune(maxMessageFiles: Int = 20)`（由 `private` 改为 internal，供测试直接调用）
  - `static func totalSize(root: URL = RemoteCache.defaultRoot) -> Int`

- [ ] **Step 1: 写失败测试**

在 `FeralTests/RemoteFilesShellCacheTests.swift` 末尾追加：

```swift
@Suite("远程缓存上限")
struct RemoteCacheLimitTests {
    private func makeRoot() throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("feral-cache-limit-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    private func write(_ name: String, bytes: Int, modified: Date? = nil, in root: URL) throws {
        let url = root.appendingPathComponent(name)
        try Data(repeating: 0, count: bytes).write(to: url)
        if let modified {
            try FileManager.default.setAttributes(
                [.modificationDate: modified], ofItemAtPath: url.path
            )
        }
    }

    @Test("超过大小上限时淘汰最旧的消息缓存")
    func prunesBySize() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        try write("messages-old.json", bytes: 500, modified: Date(timeIntervalSince1970: 100), in: root)
        try write("messages-new.json", bytes: 500, modified: Date(timeIntervalSince1970: 200), in: root)
        try write("outbox.json", bytes: 500, in: root)

        RemoteCache(root: root, sizeLimit: 1200).prune()

        let files = Set(try FileManager.default.contentsOfDirectory(atPath: root.path))
        #expect(!files.contains("messages-old.json"))
        #expect(files.contains("messages-new.json"))
        #expect(files.contains("outbox.json"))
    }

    @Test("数量上限优先于大小上限")
    func prunesByCount() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        for index in 0..<3 {
            try write(
                "messages-\(index).json", bytes: 10,
                modified: Date(timeIntervalSince1970: Double(index)), in: root
            )
        }

        RemoteCache(root: root, sizeLimit: .max).prune(maxMessageFiles: 2)

        let files = Set(try FileManager.default.contentsOfDirectory(atPath: root.path))
        #expect(!files.contains("messages-0.json"))
        #expect(files.contains("messages-1.json"))
        #expect(files.contains("messages-2.json"))
    }

    @Test("outbox 不参与大小淘汰")
    func keepsOutbox() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        try write("outbox.json", bytes: 2000, in: root)
        try write("messages-a.json", bytes: 500, modified: Date(timeIntervalSince1970: 100), in: root)

        RemoteCache(root: root, sizeLimit: 100).prune()

        #expect(FileManager.default.fileExists(atPath: root.appendingPathComponent("outbox.json").path))
        #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent("messages-a.json").path))
    }

    @Test("目录不存在时统计为 0")
    func missingRoot() {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("feral-missing-\(UUID().uuidString)")

        #expect(RemoteCache.totalSize(root: root) == 0)
    }
}
```

- [ ] **Step 2: 跑测试确认失败**

先 `make generate`，再：

```bash
xcodebuild test -project Feral.xcodeproj -scheme Feral -configuration Debug \
  -destination 'platform=iOS Simulator,name=iPhone 17' -derivedDataPath .build/DerivedData \
  -only-testing:FeralTests/RemoteCacheLimitTests
```

Expected: 编译失败（`extra argument 'sizeLimit'` / `prune` 不可见 / `totalSize` 不存在）。

- [ ] **Step 3: 实现大小淘汰**

`RemoteCache`：

- `defaultRoot`：把现在 `init(serverID:)` 里的 Application Support 拼路径逻辑提出来。
- 存 `let sizeLimit: Int`，两个 init 都带默认参数。
- `prune(maxMessageFiles:)`：先按现有数量逻辑删最旧的 `messages-*.json`；然后 `var total = Self.totalSize(root: root)`，若超过 `sizeLimit`，按修改时间**从旧到新**遍历保留下来的消息文件，逐个删除并扣减文件大小，直到 `total <= sizeLimit` 或没有可删文件。只删 `messages-` 前缀文件。
- `totalSize(root:)`：用 `FileManager.enumerator(at:includingPropertiesForKeys:)` 递归累加常规文件 `.fileSizeKey`；目录不存在返回 0。

- [ ] **Step 4: 跑测试确认通过**

同 Step 2 命令。Expected: `Test run with 4 tests passed`。

- [ ] **Step 5: 提交**

```bash
git add Feral/Core/Remote/RemoteCache.swift FeralTests/RemoteFilesShellCacheTests.swift
git commit -m "feat(remote): 缓存按大小上限淘汰"
```

---

### Task 3: 缓存清理接口与移除电脑时清缓存

**Files:**
- Modify: `Feral/Core/Remote/RemoteCache.swift`
- Modify: `Feral/App/HomeView.swift:461-467`（`removeComputer`）
- Test: `FeralTests/RemoteFilesShellCacheTests.swift`

**Interfaces:**
- Consumes: Task 2 的 `defaultRoot` / `totalSize`，现有 `clear()`。
- Produces:
  - `func clearCache()`：删除 `root` 下除 `outbox.json` 以外的全部内容。
  - `static func clearAllCaches(root: URL = RemoteCache.defaultRoot)`：对每个电脑子目录调用 `clearCache()`。

- [ ] **Step 1: 写失败测试**

在 `RemoteCacheLimitTests` 里追加：

```swift
    @Test("清缓存保留 outbox")
    func clearPreservesOutbox() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        try write("messages-a.json", bytes: 10, in: root)
        try write("sessions.json", bytes: 10, in: root)
        try write("outbox.json", bytes: 10, in: root)

        RemoteCache(root: root).clearCache()

        let files = Set(try FileManager.default.contentsOfDirectory(atPath: root.path))
        #expect(files == Set(["outbox.json"]))
    }

    @Test("清全部缓存覆盖每台电脑")
    func clearsAllServers() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        for server in ["a", "b"] {
            let dir = root.appendingPathComponent(server)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try write("messages-\(server).json", bytes: 10, in: dir)
            try write("outbox.json", bytes: 10, in: dir)
        }

        RemoteCache.clearAllCaches(root: root)

        for server in ["a", "b"] {
            let files = Set(try FileManager.default.contentsOfDirectory(
                atPath: root.appendingPathComponent(server).path
            ))
            #expect(files == Set(["outbox.json"]))
        }
    }

    @Test("缓存目录不存在时清理不报错")
    func clearsMissingRoot() {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("feral-missing-\(UUID().uuidString)")

        RemoteCache.clearAllCaches(root: root)
        // 不崩溃即通过。
    }
```

- [ ] **Step 2: 跑测试确认失败**

`-only-testing:FeralTests/RemoteCacheLimitTests`，Expected: 编译失败（`clearCache` / `clearAllCaches` 不存在）。

- [ ] **Step 3: 实现清理接口并接线**

- `clearCache()`：列目录，跳过 `outbox.json`，其余 `removeItem`；目录不存在直接返回。
- `clearAllCaches(root:)`：列 `root` 下的子目录（按 `.isDirectoryKey` 过滤），对每个 `RemoteCache(root: dir).clearCache()`；`root` 不存在直接返回。
- `HomeView.removeComputer`：在 `RemoteServerStore().remove` 之后加 `RemoteCache(serverID: server.id).clear()`（整台电脑移除，连同它的 outbox 一起删）。

- [ ] **Step 4: 跑测试确认通过**

Expected: `Test run with 7 tests passed`（本 suite 累计）。

- [ ] **Step 5: 编译验证 HomeView**

```bash
make build
```

Expected: `** BUILD SUCCEEDED **`。

- [ ] **Step 6: 提交**

```bash
git add Feral/Core/Remote/RemoteCache.swift Feral/App/HomeView.swift FeralTests/RemoteFilesShellCacheTests.swift
git commit -m "feat(remote): 存储页清理缓存，移除电脑时删缓存"
```

---

### Task 4: ChatStore 存储报告与仅清附件

**Files:**
- Modify: `Feral/Features/Chat/ChatStore.swift:139-156`（`deleteConversation` 附近）
- Test: `FeralTests/ChatStorageCleanupTests.swift`

**Interfaces:**
- Consumes: Task 1 的 `StorageUsage` / `StorageSizing` / `ConversationStorage`，`ConversationLog.summaries`，`AttachmentStore`。
- Produces:
  - `func storageUsage() -> StorageUsage`：全部消息的文字 + 附件合计。
  - `func conversationStorage() -> [ConversationStorage]`：全量会话明细（不受首页 50 条上限影响），按置顶/最近活动排序。
  - `func clearAttachments(in conversationIDs: Set<UUID>)`：只删这些会话里的 `ChatAttachment`，保存并 `reload()`。

- [ ] **Step 1: 写失败测试**

`FeralTests/ChatStorageCleanupTests.swift`：

```swift
import Foundation
import SwiftData
import Testing

@testable import Feral

@MainActor
@Suite("聊天存储清理", .serialized)
struct ChatStorageCleanupTests {
    private func makeStore() throws -> (ChatStore, ModelContext) {
        let defaults = try #require(UserDefaults(suiteName: "storage-\(UUID().uuidString)"))
        let context = try TestStore.freshContext()
        let store = ChatStore(modelContext: context, runtime: RuntimeStore(), defaults: defaults)
        return (store, context)
    }

    private func insert(
        _ context: ModelContext,
        conversation: UUID,
        content: String,
        at date: Date,
        attachment: PendingAttachment? = nil
    ) {
        let message = KimiChatMessage(
            role: .user, content: content,
            createdAt: date, conversationID: conversation
        )
        context.insert(message)
        if let attachment {
            AttachmentStore.persist([attachment], on: message, in: context)
        }
    }

    @Test("会话明细按最近活动排序，带标题与文字/附件拆分")
    func report() throws {
        let (store, context) = try makeStore()
        let older = UUID()
        let newer = UUID()
        insert(context, conversation: older, content: "旧的",
               at: Date(timeIntervalSince1970: 100),
               attachment: .textFile(name: "a.txt", text: "12345"))
        insert(context, conversation: newer, content: "新的", at: Date(timeIntervalSince1970: 200))
        try context.save()
        store.reload()

        let rows = store.conversationStorage()

        #expect(rows.map(\.id) == [newer, older])
        #expect(rows.first?.title == "新的")
        #expect(rows.last?.messageCount == 1)
        #expect(rows.last?.usage.textBytes == "旧的".utf8.count)
        #expect(rows.last?.usage.attachmentBytes == 5)
    }

    @Test("只清所选会话的附件，保留消息文字")
    func clearsAttachmentsOnly() throws {
        let (store, context) = try makeStore()
        let target = UUID()
        let other = UUID()
        insert(context, conversation: target, content: "保留我", at: .init(),
               attachment: .textFile(name: "a.txt", text: "hello"))
        insert(context, conversation: other, content: "别动", at: .init(),
               attachment: .image(data: Data([1, 2]), mimeType: "image/jpeg"))
        try context.save()
        store.reload()

        store.clearAttachments(in: [target])

        let messages = try context.fetch(FetchDescriptor<KimiChatMessage>())
        let kept = try #require(messages.first { $0.conversationID == target })
        #expect(kept.content == "保留我")
        #expect(kept.attachments.isEmpty)
        let untouched = try #require(messages.first { $0.conversationID == other })
        #expect(untouched.attachments.count == 1)
    }

    @Test("删除当前会话后进入新会话")
    func deletesCurrentConversation() throws {
        let (store, context) = try makeStore()
        let current = UUID()
        insert(context, conversation: current, content: "hi", at: .init())
        try context.save()
        store.reload()
        store.switchTo(current)
        #expect(store.conversationID == current)

        store.deleteConversation(current)

        #expect(store.conversationID != current)
        #expect(store.messages.isEmpty)
    }

    @Test("合计等于各会话之和")
    func totalsMatchReport() throws {
        let (store, context) = try makeStore()
        insert(context, conversation: UUID(), content: "abc", at: .init(),
               attachment: .textFile(name: "a.txt", text: "1234"))
        insert(context, conversation: UUID(), content: "de", at: .init())
        try context.save()
        store.reload()

        let total = store.storageUsage()
        let rows = store.conversationStorage()

        #expect(total.textBytes == rows.reduce(0) { $0 + $1.usage.textBytes })
        #expect(total.attachmentBytes == rows.reduce(0) { $0 + $1.usage.attachmentBytes })
    }
}
```

- [ ] **Step 2: 跑测试确认失败**

```bash
xcodebuild test -project Feral.xcodeproj -scheme Feral -configuration Debug \
  -destination 'platform=iOS Simulator,name=iPhone 17' -derivedDataPath .build/DerivedData \
  -only-testing:FeralTests/ChatStorageCleanupTests
```

Expected: 编译失败（`conversationStorage` / `clearAttachments` 不存在）。

- [ ] **Step 3: 实现三个方法**

- `storageUsage()`：`StorageSizing.usage(of: allMessages)`。
- `conversationStorage()`：`StorageSizing.byConversation(allMessages)` 取明细；`ConversationLog.summaries(from: allMessages, limit: .max, pinned: pinnedIDs, titles: customTitles)` 取标题/消息数/最近活动，映射成 `ConversationStorage`，缺失会话记 `.zero`。
- `clearAttachments(in:)`：过滤 `allMessages` 中目标会话的所有 `attachments`，逐个 `modelContext.delete`，`try? modelContext.save()`，`reload()`；没有附件时直接返回。

- [ ] **Step 4: 跑测试确认通过**

Expected: `Test run with 4 tests passed`。

- [ ] **Step 5: 提交**

```bash
git add Feral/Features/Chat/ChatStore.swift FeralTests/ChatStorageCleanupTests.swift
git commit -m "feat(chat): 存储报告与仅清附件"
```

---

### Task 5: 聊天数据清理页的状态模型

**Files:**
- Create: `Feral/Features/Chat/ChatDataCleanupModel.swift`
- Test: `FeralTests/ChatDataCleanupModelTests.swift`

**Interfaces:**
- Consumes: `ChatStore.conversationStorage()` / `deleteConversation(_:)` / `clearAttachments(in:)`（Task 4）。
- Produces:
  - `@MainActor @Observable final class ChatDataCleanupModel`
  - `init(store: ChatStore)`
  - `private(set) var rows: [ConversationStorage]`
  - `var selection: Set<UUID>`
  - `var isAllSelected: Bool`（非空且全选）
  - `func reload()`（刷新行，并把选择收敛到仍存在的 id）
  - `func toggle(_ id: UUID)`
  - `func toggleSelectAll()`
  - `func deleteSelected()`（按行顺序删所选会话，清空选择并刷新）
  - `func clearSelectedAttachments()`（清掉所选会话的附件，清空选择并刷新）

- [ ] **Step 1: 写失败测试**

`FeralTests/ChatDataCleanupModelTests.swift`：

```swift
import Foundation
import SwiftData
import Testing

@testable import Feral

@MainActor
@Suite("聊天数据清理模型", .serialized)
struct ChatDataCleanupModelTests {
    private func makeStore() throws -> (ChatStore, ModelContext) {
        let defaults = try #require(UserDefaults(suiteName: "cleanup-\(UUID().uuidString)"))
        let context = try TestStore.freshContext()
        return (ChatStore(modelContext: context, runtime: RuntimeStore(), defaults: defaults), context)
    }

    private func insert(
        _ context: ModelContext,
        conversation: UUID,
        content: String,
        attachment: PendingAttachment? = nil
    ) {
        let message = KimiChatMessage(role: .user, content: content, conversationID: conversation)
        context.insert(message)
        if let attachment {
            AttachmentStore.persist([attachment], on: message, in: context)
        }
    }

    @Test("全选与取消全选")
    func selectAll() throws {
        let (store, context) = try makeStore()
        insert(context, conversation: UUID(), content: "a")
        insert(context, conversation: UUID(), content: "b")
        try context.save()
        let model = ChatDataCleanupModel(store: store)
        model.reload()

        model.toggleSelectAll()
        #expect(model.selection == Set(model.rows.map(\.id)))

        model.toggleSelectAll()
        #expect(model.selection.isEmpty)
    }

    @Test("删除所选会话后列表刷新、选择清空")
    func deleteSelected() throws {
        let (store, context) = try makeStore()
        let target = UUID()
        insert(context, conversation: target, content: "删我")
        insert(context, conversation: UUID(), content: "留下")
        try context.save()
        let model = ChatDataCleanupModel(store: store)
        model.reload()
        model.toggle(target)

        model.deleteSelected()

        #expect(model.selection.isEmpty)
        #expect(model.rows.count == 1)
        #expect(!model.rows.contains { $0.id == target })
    }

    @Test("清附件后附件归零、文字保留")
    func clearAttachments() throws {
        let (store, context) = try makeStore()
        let target = UUID()
        insert(context, conversation: target, content: "正文", attachment: .textFile(name: "a.txt", text: "1234"))
        try context.save()
        let model = ChatDataCleanupModel(store: store)
        model.reload()
        #expect(model.rows.first?.usage.attachmentBytes == 4)
        model.toggle(target)

        model.clearSelectedAttachments()

        #expect(model.selection.isEmpty)
        #expect(model.rows.first?.usage.attachmentBytes == 0)
        #expect(model.rows.first?.usage.textBytes == "正文".utf8.count)
    }
}
```

- [ ] **Step 2: 跑测试确认失败**

`-only-testing:FeralTests/ChatDataCleanupModelTests`，Expected: 编译失败（`ChatDataCleanupModel` 不存在）。

- [ ] **Step 3: 实现 `ChatDataCleanupModel`**

`import Observation`，类体如上接口。动作细节：`deleteSelected()` 遍历 `rows`（保持列表顺序）而非遍历 `Set`，对命中的 id 调 `store.deleteConversation(id)`；两个动作结束后都 `selection = []` 再 `reload()`。

- [ ] **Step 4: 跑测试确认通过**

Expected: `Test run with 3 tests passed`。

- [ ] **Step 5: 提交**

```bash
git add Feral/Features/Chat/ChatDataCleanupModel.swift FeralTests/ChatDataCleanupModelTests.swift
git commit -m "feat(chat): 聊天数据清理状态模型"
```

---

### Task 6: 清理页、设置页存储分组与接线

**Files:**
- Create: `Feral/Features/Chat/ChatDataCleanupView.swift`
- Create: `Feral/Features/Chat/StorageSettingsSection.swift`
- Modify: `Feral/Features/Chat/SettingSheet.swift`（新增 `store: ChatStore?` 参数并插入分组）
- Modify: `Feral/App/HomeView.swift:76-89`（`SettingSheet(...)` 调用传 `store: store`）

**Interfaces:**
- Consumes: Task 3 的 `RemoteCache.clearAllCaches()` / `totalSize()`，Task 4 的 `storageUsage()`，Task 5 的 `ChatDataCleanupModel`。
- Produces:
  - `struct StorageSettingsSection: View { let store: ChatStore? }`
  - `struct ChatDataCleanupView: View { init(store: ChatStore) }`

- [ ] **Step 1: 实现 `ChatDataCleanupView`**

- `@State private var model: ChatDataCleanupModel`，在 `init(store:)` 里 `_model = State(initialValue: ChatDataCleanupModel(store: store))`；`@Environment(\.dismiss)`。
- `NavigationStack` + `List`：
  - 每行是 `Button`：左侧 `checkmark.circle.fill`（选中）/ `circle`，标题一行，副标题 `"\(row.messageCount) 条 · 文字 \(StorageFormat.text(for: row.usage.textBytes)) · 附件 \(StorageFormat.text(for: row.usage.attachmentBytes))"`，点击 `model.toggle(row.id)`。
  - 空列表时 `ContentUnavailableView("没有聊天数据", systemImage: "bubble.left.and.bubble.right", description: Text("本地会话已经清空。"))`。
- 工具栏：右上「关闭」；左下「全选 / 取消全选」（文案随 `model.isAllSelected`），`.accessibilityIdentifier("storage.cleanup.selectAll")`。
- 底部操作条（`safeAreaInset(edge: .bottom)`，仅 `selection` 非空时显示）：
  - 「清除附件」→ 确认弹窗「清除所选附件？」（说明：只删除图片和文本文件，消息文字会保留；按钮「清除」），`.accessibilityIdentifier("storage.cleanup.clearAttachments")`。
  - 「删除会话」（destructive）→ 确认弹窗「删除所选会话？」（说明：会话及其中所有消息会被永久删除；按钮「删除」），`.accessibilityIdentifier("storage.cleanup.deleteConversations")`。
  - 用 `@State private var pendingAction: CleanupAction?`（`enum CleanupAction: Identifiable { case clearAttachments, deleteConversations }`）驱动 `confirmationDialog`。
- `.onAppear { model.reload() }`。

- [ ] **Step 2: 实现 `StorageSettingsSection`**

- `@State private var remoteBytes: Int?`、`@State private var chatUsage = StorageUsage.zero`、`@State private var refreshToken = 0`、`@State private var isConfirmingCacheClear = false`、`@State private var isShowingChatCleanup = false`。
- `Section`（header「存储」，footer「清理远程缓存不会删除未发送的消息；聊天数据可以只清附件或删除整个会话。」）：
  - `LabeledContent("远程缓存", value: remoteBytes.map(StorageFormat.text(for:)) ?? "计算中…")`
  - `Button("清理远程缓存", role: .destructive)`，identifier `storage.clearRemoteCache`。
  - `LabeledContent("聊天数据", value: "文字 \(…) · 附件 \(…)")`
  - `Button("清理聊天数据")`，identifier `storage.clearChatData`，`store == nil` 时禁用。
- `.task(id: refreshToken)`：`chatUsage = store?.storageUsage() ?? .zero`；`remoteBytes = await Task.detached { RemoteCache.totalSize() }.value`。
- 缓存确认弹窗：标题「清理远程缓存？」，destructive 按钮「清理」执行 `RemoteCache.clearAllCaches()` 并 `refreshToken += 1`，说明「会删除各电脑的会话展示缓存，未发送的消息会保留。」
- `.sheet(isPresented: $isShowingChatCleanup) { if let store { ChatDataCleanupView(store: store) } }`，`.onChange(of: isShowingChatCleanup)` 关闭时 `refreshToken += 1`。

- [ ] **Step 3: 接线 `SettingSheet` 与 `HomeView`**

- `SettingSheet` 增加 `let store: ChatStore?`、init 参数 `store: ChatStore?`，在 `Form` 里 `OpenCodeUsageSection` 之后插入 `StorageSettingsSection(store: store)`。
- `HomeView` 的 `SettingSheet(...)` 调用传入 `store: store`。

- [ ] **Step 4: 编译**

```bash
make build
```

Expected: `** BUILD SUCCEEDED **`。

- [ ] **Step 5: 手工验收（模拟器）**

- 设置 → 存储：两行都显示大小（不是「计算中…」）。
- 「清理远程缓存」→ 确认 → 大小归零或只剩 outbox 的大小；有未发消息时 outbox 仍在。
- 「清理聊天数据」：勾选一个带附件的会话 →「清除附件」→ 该行附件变成 `0 B`，文字大小不变。
- 再勾选一个会话 →「删除会话」→ 列表少一行、选择清空。
- 删光所有会话 → 显示空状态。
- 在「电脑」分组移除一台电脑 → 该电脑的缓存目录消失（可在模拟器容器 Application Support/RemoteCache 下确认）。

- [ ] **Step 6: 全量回归**

```bash
make test
```

Expected: 没有 `✘`，`Test run with … passed`。

- [ ] **Step 7: 提交**

```bash
git add Feral/Features/Chat/ChatDataCleanupView.swift Feral/Features/Chat/StorageSettingsSection.swift Feral/Features/Chat/SettingSheet.swift Feral/App/HomeView.swift
git commit -m "feat(chat): 设置页存储清理入口"
```
