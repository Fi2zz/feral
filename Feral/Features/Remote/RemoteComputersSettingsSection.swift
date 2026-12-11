import SwiftUI

/// 设置页的「电脑」分组：切换、移除、添加已配对电脑。
struct RemoteComputersSettingsSection: View {
    let computers: [RemoteServer]
    let statuses: [String: RemoteComputerStatusStore.Status]
    let currentComputerID: String?
    let onSelect: (RemoteServer) -> Void
    let onRemove: (RemoteServer) -> Void
    let onAdd: () -> Void

    @State private var removing: RemoteServer?

    var body: some View {
        Section {
            ForEach(computers) { server in
                row(server)
            }

            Button(action: onAdd) {
                Label("添加电脑", systemImage: "plus")
            }
            .accessibilityIdentifier("remote.addComputer")
        } header: {
            Text("电脑")
        } footer: {
            Text("切换、移除或添加电脑。会话在 Computer 面板里查看。")
        }
        .confirmationDialog(
            "移除这台电脑？",
            isPresented: Binding(
                get: { removing != nil },
                set: { if !$0 { removing = nil } }
            ),
            presenting: removing
        ) { server in
            Button("移除电脑", role: .destructive) {
                onRemove(server)
                removing = nil
            }
            Button("取消", role: .cancel) { removing = nil }
        } message: { _ in
            Text("只会忘掉这台手机上的地址、token 和本地缓存；还没发出去的消息也会一并删除。电脑上的会话不受影响。")
        }
    }

    private func row(_ server: RemoteServer) -> some View {
        HStack(spacing: 8) {
            Button {
                guard server.id != currentComputerID else { return }
                onSelect(server)
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: "desktopcomputer")
                        .font(.body)
                        .foregroundStyle(.secondary)
                        .frame(width: 24)

                    VStack(alignment: .leading, spacing: 2) {
                        Text(server.displayName)
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        Text(host(server))
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }

                    Spacer(minLength: 8)

                    if server.id == currentComputerID {
                        Image(systemName: "checkmark")
                            .font(.body.weight(.semibold))
                            .foregroundStyle(.tint)
                            .accessibilityHidden(true)
                    }
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)

            if let status = statuses[server.id] {
                Text(status.isOnline ? "在线" : "离线")
                    .font(.footnote)
                    .foregroundStyle(status.isOnline ? Color.green : Color.secondary)
            }

            Menu {
                Button("移除电脑", systemImage: "trash", role: .destructive) {
                    removing = server
                }
            } label: {
                Image(systemName: "ellipsis.circle")
                    .font(.body)
                    .frame(width: 36, height: 36)
                    .contentShape(.rect)
            }
            .accessibilityLabel("\(server.displayName) 选项")
        }
    }

    private func host(_ server: RemoteServer) -> String {
        URL(string: server.url)?.host ?? server.url
    }
}
