import KimiKit
import SwiftUI

/// 「新建项目」表单：Kimi 注册 workspace（项目名可选），OpenCode 按目录直接建会话。
struct RemoteProjectCreateForm: View {
    let store: RemoteMonitorStore
    let onCreated: (RemoteSession) -> Void

    @State private var projectName = ""
    @State private var directoryPath = ""
    @State private var creating = false
    @State private var errorText: String?
    @State private var showingDirectoryPicker = false
    @State private var worktreeMode: KimiWorktreeMode = .local
    @State private var branches: KimiGitBranches?
    @State private var loadingBranches = false
    @State private var branchError: String?
    @State private var branch = ""
    @State private var useRemote = false
    @State private var includeLocalChanges = false
    @State private var preparedWorkspaceID: String?

    private var supportsNamedProject: Bool {
        store.server.provider == .kimiCode
    }

    private var showsWorktreeOptions: Bool {
        supportsNamedProject && store.kimiGates.canUseWorktree
    }

    private var normalizedPath: String {
        let trimmed = directoryPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        return URL(fileURLWithPath: trimmed).standardizedFileURL.path
    }

    var body: some View {
        List {
            Section("项目目录") {
                TextField("绝对路径，如 /Users/you/project", text: $directoryPath)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .accessibilityIdentifier("remote.projectPathField")
                Button {
                    showingDirectoryPicker = true
                } label: {
                    Label("浏览电脑目录", systemImage: "folder")
                }
            }

            if supportsNamedProject {
                Section("项目名称（可选）") {
                    TextField("默认使用文件夹名称", text: $projectName)
                        .accessibilityIdentifier("remote.projectNameField")
                }
            }

            KimiWorktreeOptionsSection(
                canUseWorktree: showsWorktreeOptions,
                branches: branches,
                loading: loadingBranches,
                errorText: branchError,
                mode: $worktreeMode,
                branch: $branch,
                useRemote: $useRemote,
                includeLocalChanges: $includeLocalChanges
            )

            if let errorText {
                Section {
                    Text(errorText)
                        .font(.caption)
                        .foregroundStyle(.red)
                }
            }
        }
        .navigationTitle(supportsNamedProject ? "新建项目" : "选择新项目目录")
        .navigationBarTitleDisplayMode(.inline)
        .navigationDestination(isPresented: $showingDirectoryPicker) {
            RemoteDirectoryPickerView(
                store: store,
                initialPath: directoryPath.nilIfEmpty,
                onPick: { path in
                    directoryPath = path
                    showingDirectoryPicker = false
                }
            )
        }
        .safeAreaInset(edge: .bottom) {
            Button {
                create()
            } label: {
                Group {
                    if creating { ProgressView() } else { Text("创建并开始对话") }
                }
                .font(.headline)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 6)
            }
            .buttonStyle(.borderedProminent)
            .disabled(
                normalizedPath.isEmpty
                    || creating
                    || store.phase != .connected
                    || !canConfirm
            )
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(.bar)
        }
        .onChange(of: worktreeMode) { _, newMode in
            if newMode == .worktree {
                _Concurrency.Task { await prepareWorktreeIfNeeded() }
            } else {
                branchError = nil
            }
        }
        .onChange(of: normalizedPath) { _, _ in
            if worktreeMode == .worktree {
                preparedWorkspaceID = nil
                branches = nil
                _Concurrency.Task { await prepareWorktreeIfNeeded() }
            }
        }
    }

    private var canConfirm: Bool {
        guard worktreeMode == .worktree else { return true }
        if loadingBranches { return false }
        return KimiWorktreeOptionsSection.canConfirm(
            mode: worktreeMode, branches: branches, branch: branch
        )
    }

    @MainActor
    private func prepareWorktreeIfNeeded() async {
        guard showsWorktreeOptions, worktreeMode == .worktree else { return }
        let root = normalizedPath
        guard !root.isEmpty else {
            branches = nil
            preparedWorkspaceID = nil
            branchError = nil
            return
        }
        loadingBranches = true
        branchError = nil
        defer { loadingBranches = false }
        guard let prepared = await store.prepareWorktreeDirectory(
            root: root, name: projectName.nilIfEmpty
        ) else {
            branches = nil
            preparedWorkspaceID = nil
            branchError = store.sessionActionError ?? "该目录需先作为项目注册，才能创建工作树。"
            return
        }
        preparedWorkspaceID = prepared.workspaceID
        branches = prepared.branches
        if !prepared.branches.branches.contains(where: { $0.name == branch }) {
            branch = KimiWorktreePresentation.defaultBranch(prepared.branches) ?? ""
        }
        if !KimiWorktreePresentation.canUseRemote(prepared.branches, branch: branch) {
            useRemote = false
        }
        if !KimiWorktreePresentation.canIncludeLocalChanges(prepared.branches, branch: branch) {
            includeLocalChanges = false
        }
    }

    private func create() {
        let root = normalizedPath
        guard !root.isEmpty, !creating else { return }
        creating = true
        errorText = nil
        if worktreeMode == .worktree {
            _Concurrency.Task {
                if preparedWorkspaceID == nil {
                    await prepareWorktreeIfNeeded()
                }
                let workspaceID = preparedWorkspaceID
                let built: KimiWorktreeRequest?
                if let branches {
                    built = KimiWorktreePresentation.worktreeRequest(
                        branches: branches, branch: branch,
                        useRemote: useRemote, includeLocalChanges: includeLocalChanges
                    )
                } else {
                    built = nil
                }
                guard let workspaceID, let built else {
                    await MainActor.run {
                        creating = false
                        errorText = branchError
                            ?? store.sessionActionError
                            ?? "无法创建工作树：请检查目录与分支。"
                    }
                    return
                }
                let created = await store.createSessionInWorkspace(
                    workspaceID: workspaceID, directory: root, title: nil, worktree: built
                )
                await MainActor.run {
                    creating = false
                    if let created {
                        onCreated(created)
                    } else {
                        errorText = store.sessionActionError ?? "创建失败，请检查目录路径。"
                    }
                }
            }
            return
        }
        let name = supportsNamedProject ? projectName : nil
        _Concurrency.Task {
            let created = await store.createProjectAndSession(root: root, name: name)
            await MainActor.run {
                creating = false
                if let created {
                    onCreated(created)
                } else {
                    errorText = store.sessionActionError ?? "创建失败，请检查目录路径。"
                }
            }
        }
    }
}

private extension String {
    var nilIfEmpty: String? {
        let trimmed = trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
