import FeralSharedCore
import SwiftUI

/// 设置页「存储」分组：占用展示与清理入口。
struct StorageSettingsSection: View {
    let store: ChatStore?
    @Binding var isShowingChatCleanup: Bool

    @State private var remoteBytes: Int?
    @State private var chatUsage = StorageUsage.zero
    @State private var refreshToken = 0
    @State private var isConfirmingCacheClear = false

    var body: some View {
        Section {
            LabeledContent("远程缓存", value: remoteText)
            Button("清理远程缓存", role: .destructive) {
                isConfirmingCacheClear = true
            }
            .accessibilityIdentifier("storage.clearRemoteCache")

            LabeledContent("聊天数据", value: chatText)
            Button("清理聊天数据") {
                isShowingChatCleanup = true
            }
            .disabled(store == nil)
            .accessibilityIdentifier("storage.clearChatData")
        } header: {
            Text("存储")
        } footer: {
            Text("清理远程缓存不会删除未发送的消息；聊天数据可以只清附件或删除整个会话。")
        }
        .task(id: refreshToken) {
            chatUsage = store?.storageUsage() ?? .zero
            remoteBytes = await Task.detached { RemoteCache.totalSize() }.value
        }
        .confirmationDialog("清理远程缓存？", isPresented: $isConfirmingCacheClear) {
            Button("清理", role: .destructive) {
                RemoteCache.clearAllCaches()
                refreshToken += 1
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("会删除各电脑的会话展示缓存，未发送的消息会保留。")
        }
        .onChange(of: isShowingChatCleanup) { _, shown in
            if !shown { refreshToken += 1 }
        }
    }

    private var remoteText: String {
        remoteBytes.map(StorageFormat.text(for:)) ?? "计算中…"
    }

    private var chatText: String {
        "文字 \(StorageFormat.text(for: chatUsage.textBytes)) · 附件 \(StorageFormat.text(for: chatUsage.attachmentBytes))"
    }
}
