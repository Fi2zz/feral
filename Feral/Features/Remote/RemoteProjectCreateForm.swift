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

    private var supportsNamedProject: Bool {
        store.server.provider == .kimiCode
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
            .disabled(normalizedPath.isEmpty || creating || store.phase != .connected)
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(.bar)
        }
    }

    private func create() {
        let root = normalizedPath
        guard !root.isEmpty, !creating else { return }
        creating = true
        errorText = nil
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
