import SwiftUI

/// Chat 模式的导航栈：会话列表 → 会话详情。
struct ChatRootView: View {
    let store: ChatStore?
    @Binding var speechEnabled: Bool
    @Binding var path: [ChatRoute]
    let onRename: (ConversationSummary) -> Void
    let onDelete: (UUID) -> Void
    let onOpenSettings: () -> Void

    @Environment(RuntimeStore.self) private var runtime
    @Environment(\.scenePhase) private var scenePhase
    @State private var catalog = ChatModelCatalog.shared
    @State private var selectedModelID =
        ChatModelStore.savedID(provider: ChatProviderStore.selected())

    var body: some View {
        NavigationStack(path: $path) {
            ConversationListView(
                store: store,
                selectedModel: selectedModel,
                speechEnabled: $speechEnabled,
                showsComposer: path.isEmpty,
                onOpenConversation: openConversation,
                onStartConversation: startNewConversation,
                onRename: onRename,
                onDelete: onDelete,
                onOpenSettings: onOpenSettings
            )
            .navigationDestination(for: ChatRoute.self) { route in
                if case .conversation(let id) = route, let store {
                    ChatView(
                        store: store,
                        models: catalog.models,
                        selectedModel: selectedModel,
                        speechEnabled: $speechEnabled,
                        onOpenSettings: onOpenSettings,
                        onPickModel: pickModel,
                        onRenameCurrent: { renameCurrent(id, in: store) },
                        onDeleteCurrent: { onDelete(id) },
                        onStartNewConversation: startNewConversationInPlace
                    )
                    .task { store.switchTo(id) }
                }
            }
        }
        .task(id: scenePhase) {
            guard scenePhase == .active else { return }
            await catalog.refreshIfNeeded()
        }
        .onChange(of: catalog.models) { old, new in
            let provider = ChatProviderStore.selected()
            let previous = provider.resolvedModel(id: selectedModelID, in: old)
            let current = provider.resolvedModel(id: selectedModelID, in: new)
            if !previous.hasSameRuntimeConfiguration(as: current) {
                runtime.restart()
            }
        }
    }

    private var selectedModel: ChatModel {
        ChatProviderStore.selected().resolvedModel(id: selectedModelID, in: catalog.models)
    }

    private func openConversation(_ id: UUID) {
        store?.switchTo(id)
        path.append(.conversation(id))
    }

    private func startNewConversation() {
        guard let store else { return }
        store.startNewConversation()
        path.append(.conversation(store.conversationID))
    }

    /// 详情页里开新会话：留在当前页，只把栈顶换成新会话，不新增一层。
    private func startNewConversationInPlace() {
        guard let store else { return }
        store.startNewConversation()
        guard case .conversation = path.last else { return }
        path[path.count - 1] = .conversation(store.conversationID)
    }

    private func renameCurrent(_ id: UUID, in store: ChatStore) {
        guard let conversation = store.conversations.first(where: { $0.id == id }) else { return }
        onRename(conversation)
    }

    private func pickModel(_ model: ChatModel) {
        ChatModelStore.save(model, provider: ChatProviderStore.selected())
        selectedModelID = model.id
        runtime.restart()
    }
}
