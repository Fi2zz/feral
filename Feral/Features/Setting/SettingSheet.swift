import FeralSharedCore
import AlertToast
import SwiftUI

/// 设置页：按账号 / 密钥 / 电脑 / 存储分段展示。
struct SettingSheet: View {
    let onAuthChanged: () -> Void

    // 已配对电脑；抽屉不再管理，统一收在这里。
    let computers: [RemoteServer]
    let computerStatuses: [String: RemoteComputerStatusStore.Status]
    let currentComputerID: String?
    let onSelectComputer: (RemoteServer) -> Void
    let onRemoveComputer: (RemoteServer) -> Void
    let onAddComputer: (RemoteServer) -> Void
    let onRefreshComputers: () -> Void
    /// 聊天数据清理要读写 SwiftData，直接交给设置页。
    let store: ChatStore?

    @Environment(\.dismiss) private var dismiss

    @State private var pane: Pane = .account
    /// 登录/退出后递增，让用量区重新读取凭据。
    @State private var authEpoch = 0
    @State private var kimiAuthEpoch = 0
    @State private var isShowingPairing = false
    @State private var isShowingChatCleanup = false
    @State private var isShowingToast = false
    @State private var toastText = ""

    private enum Pane: String, CaseIterable, Hashable {
        case account = "账号"
        case keys = "密钥"
        case computers = "电脑"
        case storage = "存储"
    }

    init(
        onAuthChanged: @escaping () -> Void,
        computers: [RemoteServer],
        computerStatuses: [String: RemoteComputerStatusStore.Status],
        currentComputerID: String?,
        onSelectComputer: @escaping (RemoteServer) -> Void,
        onRemoveComputer: @escaping (RemoteServer) -> Void,
        onAddComputer: @escaping (RemoteServer) -> Void,
        onRefreshComputers: @escaping () -> Void,
        store: ChatStore?
    ) {
        self.onAuthChanged = onAuthChanged
        self.computers = computers
        self.computerStatuses = computerStatuses
        self.currentComputerID = currentComputerID
        self.onSelectComputer = onSelectComputer
        self.onRemoveComputer = onRemoveComputer
        self.onAddComputer = onAddComputer
        self.onRefreshComputers = onRefreshComputers
        self.store = store
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("设置分类", selection: $pane) {
                        ForEach(Pane.allCases, id: \.self) { pane in
                            Text(pane.rawValue).tag(pane)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .accessibilityIdentifier("settings.pane")
                }
                // 分段控件直接贴在页面底色上，不要 Form 默认的白色卡片。
                .listRowBackground(Color.clear)

                switch pane {
                case .account:
                    OpenCodeAuthSection(onSignedIn: authChanged, onSignedOut: authChanged)
                    OpenCodeUsageSection(reloadToken: authEpoch)
                    Section("Kimi Code") {
                        KimiLoginView(onChanged: {
                            onRefreshComputers()
                            kimiAuthEpoch += 1
                        })
                        NavigationLink {
                            KimiAgentsMDEditorView(onAddServer: { isShowingPairing = true })
                        } label: {
                            Label("全局指令（AGENTS.md）", systemImage: "doc.text")
                        }
                        .accessibilityIdentifier("settings.kimi.agentsMD")
                        NavigationLink {
                            KimiDeviceManagementView(
                                currentDeviceID: currentKimiDeviceID,
                                onSelectServer: { server in
                                    onSelectComputer(server)
                                    onRefreshComputers()
                                },
                                onDevicesChanged: onRefreshComputers
                            )
                        } label: {
                            Label("Kimi 电脑管理", systemImage: "desktopcomputer")
                        }
                        .accessibilityIdentifier("settings.kimi.devices")
                    }
                    KimiUsageSection(
                        reloadToken: kimiAuthEpoch,
                        computers: computers,
                        currentComputerID: currentComputerID
                    )
                case .keys:
                    DeepSeekKeySection(onError: showToast)
                case .computers:
                    RemoteComputersSettingsSection(
                        computers: computers,
                        statuses: computerStatuses,
                        currentComputerID: currentComputerID,
                        onSelect: onSelectComputer,
                        onRemove: onRemoveComputer,
                        onAdd: { isShowingPairing = true }
                    )
                case .storage:
                    StorageSettingsSection(
                        store: store,
                        isShowingChatCleanup: $isShowingChatCleanup
                    )
                }
            }
            .navigationTitle("设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    CloseButton {
                        dismiss()
                    }
                }
            }
            .onAppear { onRefreshComputers() }
            .sheet(isPresented: $isShowingPairing) {
                RemotePairingView(onDevicesChanged: onRefreshComputers) { server in
                    onAddComputer(server)
                    isShowingPairing = false
                }
            }
            .sheet(isPresented: $isShowingChatCleanup) {
                if let store {
                    ChatDataCleanupView(store: store)
                }
            }
            .toast(isPresenting: $isShowingToast, duration: 2) {
                AlertToast(displayMode: .alert, type: .regular, title: toastText)
            }
        }
    }

    private var currentKimiDeviceID: String? {
        guard let currentComputerID else { return nil }
        let stored = (try? RemoteServerStore().load()) ?? []
        return KimiDeviceAdminPolicy.resolvedCurrentDeviceID(
            currentComputerID: currentComputerID, primary: stored, fallback: computers
        )
    }

    private func showToast(_ message: String) {
        toastText = message
        isShowingToast = true
    }

    // MARK: - 动作

    private func authChanged() {
        authEpoch += 1
        onAuthChanged()
    }
}
