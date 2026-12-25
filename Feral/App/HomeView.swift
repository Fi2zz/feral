import FeralSharedCore
import AlertToast
import SwiftData
import SwiftUI

/// Chat 详情路由。详情页只读 store 的当前会话，路由带 id 方便取消删除。
enum ChatRoute: Hashable {
    case conversation(UUID)
}

/// 根页面：顶部分段切换 Chat / Computer，两种模式各自一套导航栈。
struct HomeView: View {
    /// 同一时间只展示一个弹窗：重命名或删除确认。
    private enum ConversationDialog {
        case rename(id: UUID)
        case delete(id: UUID)

        var title: String {
            switch self {
            case .rename: return "重命名会话"
            case .delete: return "删除选中的1个会话"
            }
        }
    }

    @Environment(\.modelContext) private var modelContext
    @Environment(\.scenePhase) private var scenePhase
    @Environment(RuntimeStore.self) private var runtime

    @State private var mode = HomeMode.load()
    @State private var store: ChatStore?
    @State private var chatPath: [ChatRoute] = []
    @State private var computer = ComputerHomeModel()
    @State private var isShowingSettings = false
    @State private var isRepairing = false
    @State private var isChatSearching = false
    @State private var isComputerSearching = false
    @State private var showsCatchUp = false
    @State private var isControl = false
    @State private var isDiagnosing = false
    @State private var pendingRepairAfterDiagnostics = false
    @State private var speechEnabled = SpeechSettings.enabled()
    @State private var dialog: ConversationDialog?
    @State private var renameText = ""
    @State private var isShowingToast = false
    @State private var toastText = ""

    var body: some View {
        @Bindable var computer = computer

        return ZStack {
            ChatRootView(
                store: store,
                speechEnabled: $speechEnabled,
                path: $chatPath,
                onRename: { beginRename($0.id, currentTitle: $0.title) },
                onDelete: requestDelete,
                onOpenSettings: { isShowingSettings = true }
            )
            .opacity(mode == .chat ? 1 : 0)
            .allowsHitTesting(mode == .chat)
            .accessibilityHidden(mode != .chat)

            ComputerRootView(
                store: computer.store,
                isActive: RemoteConnectionPolicy.isVisible(
                    mode: mode,
                    sceneActive: scenePhase == .active
                ),
                showsCatchUp: $showsCatchUp,
                path: $computer.path,
                onRepair: { isRepairing = true },
                onAddComputer: { isShowingSettings = true }
            )
            .opacity(mode == .computer ? 1 : 0)
            .allowsHitTesting(mode == .computer)
            .accessibilityHidden(mode != .computer)
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            if isAtRoot {
                rootTopBar
            }
        }
        .background(FeralTheme.chatBackground)
        .task { prepare() }
        .onChange(of: mode) { _, new in
            new.save()
        }
        .onChange(of: speechEnabled) { _, on in SpeechSettings.save(enabled: on) }
        .onChange(of: scenePhase) { _, phase in
            store?.setAppActive(phase == .active)
        }
        .sheet(isPresented: $isShowingSettings) {
            SettingSheet(
                onAuthChanged: { runtime.restart() },
                computers: computer.computers,
                computerStatuses: computer.statusStore.statuses,
                currentComputerID: computer.currentComputer?.id,
                onSelectComputer: computer.select,
                onRemoveComputer: computer.remove,
                onAddComputer: computer.add,
                onRefreshComputers: computer.reloadComputers,
                store: store
            )
        }
        .sheet(isPresented: $isRepairing, onDismiss: {
            if let store = computer.store { _Concurrency.Task { await store.retry() } }
        }) {
            RemotePairingView(
                initialProvider: computer.currentComputer?.provider ?? .opencode,
                onDevicesChanged: computer.reloadComputers
            ) { server in
                isRepairing = false
                computer.add(server)
            }
        }
        .sheet(isPresented: $isChatSearching) {
            ConversationSearchPanel(store: store) { result in
                isChatSearching = false
                store?.switchTo(result.conversationID)
                chatPath.append(.conversation(result.conversationID))
            }
        }
        .sheet(isPresented: $isComputerSearching) {
            if let computerStore = computer.store {
                RemoteSessionSearchPanel(store: computerStore) { session in
                    isComputerSearching = false
                    computer.path.append(session)
                }
            }
        }
        .sheet(isPresented: $isControl) {
            if let computerStore = computer.store {
                RemoteControlView(store: computerStore)
            }
        }
        .sheet(isPresented: $isDiagnosing, onDismiss: {
            if pendingRepairAfterDiagnostics {
                pendingRepairAfterDiagnostics = false
                isRepairing = true
            }
        }) {
            if let computerStore = computer.store {
                RemoteDiagnosticsView(
                    store: computerStore,
                    onRepair: {
                        pendingRepairAfterDiagnostics = true
                        isDiagnosing = false
                    }
                )
            }
        }
        .alert(
            dialog?.title ?? "",
            isPresented: dialogPresented,
            presenting: dialog
        ) { dialog in
            switch dialog {
            case .rename:
                TextField("会话名称", text: $renameText)
                Button("取消", role: .cancel) { self.dialog = nil }
                Button("保存") { saveRename() }
            case .delete(let id):
                Button("取消", role: .cancel) { self.dialog = nil }
                Button("删除", role: .destructive) { confirmDelete(id) }
            }
        } message: { dialog in
            switch dialog {
            case .rename:
                Text("留空会恢复成自动生成的标题。")
            case .delete:
                Text("删除选中的 1 个会话。删除后，会话及其内容将被永久删除。")
            }
        }
        .toast(isPresenting: $isShowingToast, duration: 2) {
            AlertToast(displayMode: .alert, type: .regular, title: toastText)
        }
    }

    private func showToast(_ message: String) {
        toastText = message
        isShowingToast = true
    }

    // MARK: - 顶栏

    /// 三个模式的根页共用这一条顶栏；进入会话详情后让位给详情页自己的顶栏。
    private var isAtRoot: Bool {
        switch mode {
        case .chat: chatPath.isEmpty
        case .computer: computer.path.isEmpty
        }
    }

    private var rootTopBar: some View {
        ChatTopBar {
            searchSlot
            Spacer(minLength: 8)
            ModeSegmentedControl(mode: $mode)
            Spacer(minLength: 8)
            moreMenu
        }
    }

    @ViewBuilder
    private var searchSlot: some View {
        if canSearch {
            GlassCircleButton(systemImage: "magnifyingglass", label: searchLabel) {
                openSearch()
            }
            .accessibilityIdentifier(mode == .chat ? "home.search" : "remote.search")
        } else {
            Color.clear.frame(width: 44, height: 44)
        }
    }

    private var canSearch: Bool {
        switch mode {
        case .chat: true
        case .computer: computer.store != nil
        }
    }

    private var searchLabel: String {
        mode == .chat ? "搜索对话" : "搜索电脑上的会话"
    }

    private func openSearch() {
        switch mode {
            case .chat: isChatSearching = true
            case .computer: isComputerSearching = true
        }
    }
    private var  settingButton: some View{
        Button {
            isShowingSettings = true
        } label: {
            Label("设置", systemImage: "gearshape")
        }
    }

    private var moreMenu: some View {
        Menu {
                settingButton
            if mode == .computer {
                computerMoreItems
            }
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 18, weight: .medium))
                .foregroundStyle(.primary)
                .frame(width: 44, height: 44)
                .contentShape(Circle())
                .glassSurface(in: Circle(), interactive: true)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("更多")
        .accessibilityIdentifier("home.more")
    }

    @ViewBuilder
    private var computerMoreItems: some View {
        if let store = computer.store {
            Button {
                isControl = true
            } label: {
                Label("电脑控制", systemImage: "slider.horizontal.3")
            }
            if store.capabilities.readReceipts {
                Button {
                    showsCatchUp.toggle()
                } label: {
                    Label("Catch Up", systemImage: showsCatchUp ? "bell.fill" : "bell")
                }
            }

            Button(store.showsArchived ? "显示进行中" : "显示归档") {
                _Concurrency.Task { await store.setShowsArchived(!store.showsArchived) }
            }

            Button {
                isDiagnosing = true
            } label: {
                Label("连接诊断", systemImage: "stethoscope")
            }

            Button {
                _Concurrency.Task { await store.retry() }
            } label: {
                Label("刷新连接", systemImage: "arrow.clockwise")
            }

            Divider()
        }

        if !computer.computers.isEmpty {
            Menu("切换电脑") {
                ForEach(computer.computers) { server in
                    Button {
                        computer.select(server)
                    } label: {
                        if server.id == computer.currentComputer?.id {
                            Label(server.displayName, systemImage: "checkmark")
                        } else {
                            Text(server.displayName)
                        }
                    }
                }
                Divider()
                Button("管理电脑…") { isShowingSettings = true }
            }
        }
    }

    // MARK: - 动作

    private func prepare() {
        runtime.start()
        computer.start()
        speechEnabled = SpeechSettings.enabled()
        guard store == nil else {
            store?.reload()
            return
        }
        let created = ChatStore(modelContext: modelContext, runtime: runtime)
        created.reload()
        store = created
    }

    private func beginRename(_ id: UUID, currentTitle: String?) {
        renameText = currentTitle ?? ""
        dialog = .rename(id: id)
    }

    private func saveRename() {
        guard case .rename(let id) = dialog else { return }
        store?.renameConversation(id, to: renameText)
        dialog = nil
    }

    private func requestDelete(_ id: UUID) {
        dialog = .delete(id: id)
    }

    private func confirmDelete(_ id: UUID) {
        if let last = chatPath.last, case .conversation(let openID) = last, openID == id {
            chatPath.removeLast()
        }
        store?.deleteConversation(id)
        dialog = nil
    }

    // MARK: - 绑定

    private var dialogPresented: Binding<Bool> {
        Binding(
            get: { dialog != nil },
            set: { if !$0 { dialog = nil } }
        )
    }

}
