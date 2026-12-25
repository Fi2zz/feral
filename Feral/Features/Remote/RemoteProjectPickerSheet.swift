import FeralSharedCore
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

/// 「选择项目开始对话」面板：项目列表 + 底部「新建项目」「不使用项目」。
struct RemoteProjectPickerSheet: View {
    let store: RemoteMonitorStore
    let onCreated: (RemoteSession) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var isRefreshing = true
    @State private var creatingKey: String?
    @State private var errorMessage: String?

    private var orderedProjects: [RemoteProject] {
        RemoteProjectOrdering.ordered(
            projects: store.projects, pinned: store.pinnedProjectIDs
        )
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    if orderedProjects.isEmpty {
                        Text(isRefreshing ? "加载项目中…" : "暂无项目，可新建或不使用项目")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(orderedProjects) { project in
                            projectRow(project)
                        }
                    }
                } header: {
                    Text("选择项目开始对话")
                }

                Section {
                    NavigationLink {
                        RemoteProjectCreateForm(store: store) { created in
                            finish(created)
                        }
                    } label: {
                        Label("新建项目", systemImage: "folder.badge.plus")
                            .foregroundStyle(.primary)
                    }
                    .accessibilityIdentifier("remote.newProjectAction")

                    Button {
                        createWithoutProject()
                    } label: {
                        HStack {
                            Label("不使用项目", systemImage: "folder.badge.minus")
                                .foregroundStyle(.primary)
                            Spacer()
                            if creatingKey == "__none__" {
                                ProgressView().controlSize(.small)
                            }
                        }
                    }
                    .buttonStyle(.plain)
                    .disabled(creatingKey != nil || store.phase != .connected)
                    .accessibilityIdentifier("remote.noProjectAction")
                }
            }
            .navigationTitle("项目")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    CloseButton { dismiss() }
                }
            }
        }
        .task { await refresh() }
        .alert("操作失败", isPresented: errorPresented) {
            Button("好", role: .cancel) { errorMessage = nil }
        } message: {
            Text(errorMessage ?? "")
        }
    }

    @ViewBuilder
    private func projectRow(_ project: RemoteProject) -> some View {
        if store.server.provider == .kimiCode && store.kimiGates.canUseWorktree {
            NavigationLink {
                KimiNewSessionOptionsView(
                    store: store,
                    workspaceID: project.id,
                    directory: project.directory,
                    title: nil
                ) { created in
                    finish(created)
                }
            } label: {
                projectRowLabel(project)
            }
            .disabled(creatingKey != nil || store.phase != .connected)
            .accessibilityIdentifier("remote.newSession.project.\(project.id)")
        } else {
            Button {
                create(in: project)
            } label: {
                projectRowLabel(project)
            }
            .buttonStyle(.plain)
            .disabled(creatingKey != nil || store.phase != .connected)
            .accessibilityIdentifier("remote.newSession.project.\(project.id)")
        }
    }

    private func projectRowLabel(_ project: RemoteProject) -> some View {
        HStack(spacing: 12) {
            Image(systemName: "folder")
                .foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 2) {
                Text(project.displayName)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Text(project.directory)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            if creatingKey == project.id {
                ProgressView().controlSize(.small)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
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
        guard creatingKey == nil, store.phase == .connected else { return }
        creatingKey = project.id
        _Concurrency.Task {
            let created = await store.createSession(directory: project.directory)
            await MainActor.run {
                creatingKey = nil
                if let created { finish(created) }
                else { errorMessage = store.sessionActionError ?? "操作失败。" }
            }
        }
    }

    private func createWithoutProject() {
        guard creatingKey == nil, store.phase == .connected else { return }
        creatingKey = "__none__"
        _Concurrency.Task {
            let created = await store.createSessionWithoutProject()
            await MainActor.run {
                creatingKey = nil
                if let created { finish(created) }
                else { errorMessage = store.sessionActionError ?? "操作失败。" }
            }
        }
    }

    private func finish(_ created: RemoteSession) {
        dismiss()
        onCreated(created)
    }

    private var errorPresented: Binding<Bool> {
        Binding(
            get: { errorMessage != nil },
            set: { if !$0 { errorMessage = nil } }
        )
    }
}
