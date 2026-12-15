import SwiftUI

/// 项目选择弹窗的内容状态：列表优先，其次是加载中、错误和空态。
enum RemoteProjectPickerContent: Equatable {
    case loading
    case list([RemoteProject])
    case empty
    case failed(String)

    static func state(
        projects: [RemoteProject],
        isRefreshing: Bool,
        error: String?
    ) -> RemoteProjectPickerContent {
        if !projects.isEmpty { return .list(projects) }
        if isRefreshing { return .loading }
        if let error { return .failed(error) }
        return .empty
    }
}

/// 弹窗刷新流程：开始加载前先进入刷新态，结束（含未连接）后退出。
@MainActor
enum RemoteProjectPickerRefresh {
    static func run(
        connected: Bool,
        load: () async -> Void,
        setRefreshing: (Bool) -> Void
    ) async {
        guard connected else {
            setRefreshing(false)
            return
        }
        setRefreshing(true)
        await load()
        setRefreshing(false)
    }
}

/// Computer 会话详情页的新建会话项目选择器。
struct RemoteProjectPickerSheet: View {
    let store: RemoteMonitorStore
    let onCreated: (RemoteSession) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var isRefreshing = true
    @State private var creatingProjectID: String?
    @State private var errorMessage: String?

    private var orderedProjects: [RemoteProject] {
        RemoteProjectOrdering.ordered(
            projects: store.projects,
            pinned: store.pinnedProjectIDs
        )
    }

    var body: some View {
        NavigationStack {
            content
                .navigationTitle("新建会话")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        CloseButton { dismiss() }
                    }
                }
        }
        .task { await refresh() }
        .alert("新建会话失败", isPresented: errorPresented) {
            Button("好", role: .cancel) { errorMessage = nil }
        } message: {
            Text(errorMessage ?? "")
        }
    }

    @ViewBuilder
    private var content: some View {
        switch RemoteProjectPickerContent.state(
            projects: orderedProjects,
            isRefreshing: isRefreshing,
            error: store.sessionActionError
        ) {
        case .loading:
            ProgressView("加载项目…")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .failed(let message):
            ContentUnavailableView {
                Label("没有读到项目", systemImage: "wifi.exclamationmark")
            } description: {
                Text(message)
            } actions: {
                Button("重试") {
                    _Concurrency.Task { await refresh() }
                }
            }
        case .empty:
            ContentUnavailableView {
                Label("这台电脑还没有项目", systemImage: "folder")
            } description: {
                Text("先在电脑上打开一个项目，再回来新建会话。")
            }
        case .list(let projects):
            List(projects) { project in
                Button {
                    create(in: project)
                } label: {
                    row(project)
                }
                .buttonStyle(.plain)
                .disabled(creatingProjectID != nil || store.phase != .connected)
                .accessibilityIdentifier("remote.newSession.project.\(project.id)")
            }
            .listStyle(.plain)
        }
    }

    private func row(_ project: RemoteProject) -> some View {
        HStack(spacing: 12) {
            Image(systemName: "folder")
                .foregroundStyle(.secondary)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 4) {
                    Text(project.displayName)
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    if store.isProjectPinned(project.id) {
                        Image(systemName: "pin.fill")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
                Text(project.directory)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 8)

            if creatingProjectID == project.id {
                ProgressView().controlSize(.small)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }

    private func refresh() async {
        await RemoteProjectPickerRefresh.run(
            connected: store.phase == .connected,
            load: { await store.loadProjects() },
            setRefreshing: { isRefreshing = $0 }
        )
    }

    private func create(in project: RemoteProject) {
        guard creatingProjectID == nil, store.phase == .connected else { return }
        creatingProjectID = project.id
        errorMessage = nil
        _Concurrency.Task {
            let created = await store.createSession(directory: project.directory)
            await MainActor.run {
                creatingProjectID = nil
                if let created {
                    onCreated(created)
                } else {
                    errorMessage = store.sessionActionError ?? "操作失败。"
                }
            }
        }
    }

    private var errorPresented: Binding<Bool> {
        Binding(
            get: { errorMessage != nil },
            set: { if !$0 { errorMessage = nil } }
        )
    }
}
