import KimiKit
import SwiftUI

/// Kimi 账号设备管理：在线设备一键选中切换连接 + 重命名/停用/移除（当前连接设备受保护）。
struct KimiDeviceManagementView: View {
    let currentDeviceID: String?
    let onSelectServer: (RemoteServer) -> Void
    let onDevicesChanged: () -> Void

    init(
        currentDeviceID: String?,
        onSelectServer: @escaping (RemoteServer) -> Void,
        onDevicesChanged: @escaping () -> Void = {}
    ) {
        self.currentDeviceID = currentDeviceID
        self.onSelectServer = onSelectServer
        self.onDevicesChanged = onDevicesChanged
    }

    @Environment(\.dismiss) private var dismiss
    @State private var store = KimiDeviceStore()
    @State private var loggedIn = false
    @State private var region: KimiRegion = .mainland
    @State private var errorText: String?
    @State private var renamingDevice: KimiDevice?
    @State private var renameAlias = ""
    @State private var removingDevice: KimiDevice?
    @State private var deactivatingDevice: KimiDevice?

    var body: some View {
        List {
            if !loggedIn {
                Section("Kimi 账号") {
                    KimiLoginView(onChanged: handleLoginChanged)
                }
                Section {
                    Text("登录 Kimi 后，这里会列出账号下的电脑，可点在线电脑一键切换连接。")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            } else {
                Section {
                    switch store.phase {
                    case .idle, .loading:
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.small)
                            Text("正在读取设备…").foregroundStyle(.secondary)
                        }
                    case let .failed(message):
                        Text(message).font(.callout).foregroundStyle(.red)
                    case .loaded where store.devices.isEmpty:
                        Text("账号下还没有电脑。先在电脑上运行 `kimi rc`。")
                            .foregroundStyle(.secondary)
                    case .loaded:
                        EmptyView()
                    }
                    if let actionError = store.actionError ?? errorText {
                        Text(actionError)
                            .font(.callout)
                            .foregroundStyle(.red)
                    }
                    ForEach(store.devices) { device in
                        deviceRow(device)
                    }
                } header: {
                    Text("Kimi 电脑")
                } footer: {
                    Text("点在线电脑可切换当前连接；当前连接中的电脑不可直接移除或停用，以免断开连接。")
                }
                Section {
                    Button("刷新设备") {
                        errorText = nil
                        store.clearActionError()
                        _Concurrency.Task { await store.load() }
                    }
                }
            }
        }
        .navigationTitle("Kimi 电脑管理")
        .navigationBarTitleDisplayMode(.inline)
        .task { await refreshAuthAndDevices() }
        .alert("重命名电脑", isPresented: renamePresented) {
            TextField("电脑名称", text: $renameAlias)
            Button("取消", role: .cancel) { renamingDevice = nil }
            Button("保存") {
                guard let device = renamingDevice else { return }
                let alias = renameAlias
                renamingDevice = nil
                _Concurrency.Task {
                    let ok = await store.renameDevice(deviceID: device.deviceID, alias: alias)
                    if ok { onDevicesChanged() } else { errorText = store.actionError }
                }
            }
        } message: {
            Text("名称长度需在 1–50 个字符之间")
        }
        .confirmationDialog(
            "移除这台电脑？", isPresented: removePresented, presenting: removingDevice
        ) { device in
            Button("移除设备", role: .destructive) {
                removingDevice = nil
                _Concurrency.Task {
                    let ok = await store.removeDevice(
                        deviceID: device.deviceID, currentDeviceID: currentDeviceID
                    )
                    if ok { onDevicesChanged() } else { errorText = store.actionError }
                }
            }
            Button("取消", role: .cancel) { removingDevice = nil }
        } message: { _ in
            Text("将该电脑从 Kimi 账号的远程控制设备中移除；本地 `kimi rc` 记录可能需重启恢复。")
        }
        .confirmationDialog(
            "停用这台电脑？", isPresented: deactivatePresented, presenting: deactivatingDevice
        ) { device in
            Button("停用", role: .destructive) {
                deactivatingDevice = nil
                _Concurrency.Task {
                    let ok = await store.deactivateDevice(
                        deviceID: device.deviceID, currentDeviceID: currentDeviceID
                    )
                    if ok { onDevicesChanged() } else { errorText = store.actionError }
                }
            }
            Button("取消", role: .cancel) { deactivatingDevice = nil }
        } message: { _ in
            Text("停用后这台电脑将无法通过 Kimi 远程控制连接；可在电脑上重新开启 `kimi rc`。")
        }
    }

    @ViewBuilder
    private func deviceRow(_ device: KimiDevice) -> some View {
        let isCurrent = device.deviceID == currentDeviceID
        HStack(spacing: 4) {
            Button {
                select(device)
            } label: {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(device.alias)
                        Text(device.isOnline ? "在线" : "离线")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        if isCurrent {
                            Text("当前连接中，不可移除或停用")
                                .font(.caption2)
                                .foregroundStyle(.orange)
                        }
                    }
                    Spacer()
                    if device.isOnline {
                        Image(systemName: "checkmark.circle")
                            .foregroundStyle(.tint)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!device.isOnline)

            Menu {
                Button {
                    renamingDevice = device
                    renameAlias = device.alias
                } label: {
                    Label("重命名", systemImage: "pencil")
                }
                Button {
                    deactivatingDevice = device
                } label: {
                    Label("停用", systemImage: "pause.circle")
                }
                .disabled(isCurrent)
                Button(role: .destructive) {
                    removingDevice = device
                } label: {
                    Label("移除设备", systemImage: "trash")
                }
                .disabled(isCurrent)
            } label: {
                Image(systemName: "ellipsis.circle")
                    .frame(width: 40, height: 40)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
    }

    private func select(_ device: KimiDevice) {
        do {
            let server = try device.savedServer(relayOrigin: region.relayOrigin)
            onSelectServer(server)
            onDevicesChanged()
            dismiss()
        } catch {
            errorText = "保存到钥匙串失败：\(error.localizedDescription)"
        }
    }

    private func handleLoginChanged() {
        _Concurrency.Task { await refreshAuthAndDevices() }
    }

    private func refreshAuthAndDevices() async {
        region = await KimiAuthStore.shared.currentRegion()
        loggedIn = await KimiAuthStore.shared.isLoggedIn
        if loggedIn {
            await store.load()
        } else {
            store.reset()
        }
    }

    private var renamePresented: Binding<Bool> {
        Binding(get: { renamingDevice != nil }, set: { if !$0 { renamingDevice = nil } })
    }

    private var removePresented: Binding<Bool> {
        Binding(get: { removingDevice != nil }, set: { if !$0 { removingDevice = nil } })
    }

    private var deactivatePresented: Binding<Bool> {
        Binding(get: { deactivatingDevice != nil }, set: { if !$0 { deactivatingDevice = nil } })
    }
}
