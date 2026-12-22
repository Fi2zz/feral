import Testing

@testable import Feral

@Suite("Outbox 编辑后重发草稿")
struct RemoteOutboxEditDraftTests {
    @Test("恢复文字追加到已有草稿下方，不覆盖")
    func appendWithoutOverwrite() {
        #expect(RemoteOutboxEditMerge.text(existing: "已有草稿", restored: "失败原文") == "已有草稿\n失败原文")
        #expect(RemoteOutboxEditMerge.text(existing: "", restored: "失败原文") == "失败原文")
        #expect(RemoteOutboxEditMerge.text(existing: "已有", restored: "") == "已有")
    }
}
