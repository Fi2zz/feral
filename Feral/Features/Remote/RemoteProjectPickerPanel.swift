import FeralSharedCore
import SwiftUI

/// 新会话项目选择面板：与模型选择面板一致的 popover 结构，列表滚动、底部动作固定。
struct RemoteProjectPickerPanel: View {
    let store: RemoteMonitorStore
    let projects: [RemoteProject]
    @Binding var isPresented: Bool
    let onSessionCreated: (RemoteSession) -> Void

    @State private var creatingKey: String?
    @State private var errorMessage: String?
    @State private var showingCreateForm = false

    var body: some View {
        VStack(spacing: 0) {
            projectList
            Divider()
            fixedActions
        }
        .frame(width: 340)
        .padding(.vertical, 10)
        .task {
            if projects.isEmpty { await store.loadProjects() }
        }
        .alert("操作失败", isPresented: errorPresented) {
            Button("好", role: .cancel) { errorMessage = nil }
        } message: {
            Text(errorMessage ?? "")
        }
        .sheet(isPresented: $showingCreateForm) {
            NavigationStack {
                RemoteProjectCreateForm(store: store) { created in
                    showingCreateForm = false
                    isPresented = false
                    onSessionCreated(created)
                }
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        CloseButton { showingCreateForm = false }
                    }
                }
            }
            .presentationDetents([.large])
            .presentationDragIndicator(.visible)
        }
    }

    @ViewBuilder
    private var projectList: some View {
        if projects.isEmpty {
            Text("暂无项目")
                .font(.callout)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 24)
                .padding(.vertical, 20)
        } else {
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(Array(projects.enumerated()), id: \.element.id) { index, project in
                        projectRow(project)
                        if index < projects.count - 1 {
                            Divider().padding(.leading, 18)
                        }
                    }
                }
            }
            .frame(maxHeight: 320)
        }
    }

    private func projectRow(_ project: RemoteProject) -> some View {
        Button {
            create(in: project)
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "folder")
                    .font(.body)
                    .foregroundStyle(.secondary)
                Text(project.displayName)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Spacer(minLength: 8)
                if creatingKey == project.id {
                    ProgressView().controlSize(.small)
                }
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 12)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(creatingKey != nil || store.phase != .connected)
        .accessibilityLabel(project.displayName)
        .accessibilityIdentifier("remote.menuProject.\(project.id)")
    }

    private var fixedActions: some View {
        VStack(spacing: 0) {
            actionRow(
                title: "新建项目",
                icon: "folder.badge.plus",
                key: "__new__"
            ) {
                showingCreateForm = true
            }

            actionRow(
                title: "不使用项目",
                icon: "folder.badge.minus",
                key: "__none__"
            ) {
                createWithoutProject()
            }
        }
        .padding(.top, 4)
    }

    private func actionRow(
        title: String,
        icon: String,
        key: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: icon)
                    .font(.body)
                    .foregroundStyle(.secondary)
                Text(title)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.primary)
                Spacer(minLength: 8)
                if creatingKey == key {
                    ProgressView().controlSize(.small)
                }
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 12)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(creatingKey != nil || store.phase != .connected)
    }

    private func create(in project: RemoteProject) {
        runCreate(key: project.id) {
            await store.createSession(directory: project.directory)
        }
    }

    private func createWithoutProject() {
        runCreate(key: "__none__") {
            await store.createSessionWithoutProject()
        }
    }

    private func runCreate(
        key: String,
        operation: @escaping () async -> RemoteSession?
    ) {
        guard creatingKey == nil else { return }
        creatingKey = key
        _Concurrency.Task {
            let created = await operation()
            await MainActor.run {
                creatingKey = nil
                if let created {
                    isPresented = false
                    onSessionCreated(created)
                } else {
                    errorMessage = store.sessionActionError ?? "创建会话失败。"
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
