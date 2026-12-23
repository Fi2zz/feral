import KimiKit
import SwiftUI

/// 全局 `AGENTS.md` 在线编辑器（仅白名单 homeDir/AGENTS.md，SHA-256 revision 防冲突）。
struct KimiAgentsMDEditorView: View {
    private let injectedServers: [RemoteServer]?
    private let onAddServer: (() -> Void)?

    @State private var servers: [RemoteServer] = []
    @State private var selectedServerID: String?
    @State private var client: KimiBridgeClient?
    @State private var document = KimiAgentsMDDocument()
    @State private var isLoading = false
    @State private var isSaving = false
    @State private var saved = false
    @State private var errorText: String?
    @State private var showingConflict = false
    @State private var pendingOverwriteContent: String?
    @State private var savedToken = UUID()

    init(
        servers: [RemoteServer]? = nil,
        onAddServer: (() -> Void)? = nil
    ) {
        self.injectedServers = servers
        self.onAddServer = onAddServer
    }

    private var selectedServer: RemoteServer? {
        guard let selectedServerID else { return nil }
        return servers.first { $0.id == selectedServerID }
    }

    var body: some View {
        Group {
            if servers.isEmpty {
                ContentUnavailableView {
                    Label("还没有 Kimi 电脑", systemImage: "doc.text")
                } description: {
                    Text(KimiAgentsMDSupport.noServerMessage)
                } actions: {
                    if let onAddServer {
                        Button("添加电脑") { onAddServer() }
                    }
                }
            } else {
                editorContent
            }
        }
        .navigationTitle("全局指令（AGENTS.md）")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    _Concurrency.Task { await save() }
                } label: {
                    if isSaving {
                        ProgressView().controlSize(.small)
                    } else {
                        Text("保存")
                    }
                }
                .disabled(
                    selectedServer == nil
                        || isLoading
                        || isSaving
                        || !KimiAgentsMDSupport.canSave(
                            content: document.content, revision: document.revision, saving: isSaving
                        )
                )
                .accessibilityIdentifier("kimi.agents.save")
            }
        }
        .task { await loadServers() }
        .alert(KimiAgentsMDSupport.conflictMessage, isPresented: $showingConflict) {
            Button(KimiAgentsMDSupport.reloadTitle) {
                pendingOverwriteContent = nil
                _Concurrency.Task { await loadSelected() }
            }
            Button(KimiAgentsMDSupport.overwriteTitle) {
                let text = pendingOverwriteContent ?? document.content
                pendingOverwriteContent = nil
                _Concurrency.Task { await forceOverwrite(text) }
            }
            Button("取消", role: .cancel) { pendingOverwriteContent = nil }
        } message: {
            Text("重新加载会丢弃本地修改；强制覆盖会用电脑上的最新版本号保存你当前的文本。")
        }
    }

    private var editorContent: some View {
        VStack(alignment: .leading, spacing: 10) {
            if servers.count > 1 {
                Picker("电脑", selection: $selectedServerID) {
                    ForEach(servers) { server in
                        Text(server.displayName).tag(Optional(server.id))
                    }
                }
                .pickerStyle(.menu)
                .padding(.horizontal, 16)
                .onChange(of: selectedServerID) { _, _ in
                    document = .empty
                    errorText = nil
                    _Concurrency.Task { await loadSelected() }
                }
            }
            if let path = document.path.nilIfEmpty {
                Text(path)
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 16)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            if let errorText {
                Text(errorText)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .padding(.horizontal, 16)
            }
            if isLoading && document.content.isEmpty {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("正在读取 AGENTS.md…")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                TextEditor(text: $document.content)
                    .font(.system(.body, design: .monospaced))
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .disabled(isLoading || isSaving)
                    .padding(.horizontal, 12)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .overlay(alignment: .topTrailing) {
                        if isLoading {
                            ProgressView().controlSize(.small).padding(8)
                        }
                    }
                    .accessibilityIdentifier("kimi.agents.editor")
            }
            HStack {
                if saved {
                    Label("已保存", systemImage: "checkmark.circle.fill")
                        .font(.caption)
                        .foregroundStyle(.green)
                }
                Spacer()
                if isLoading {
                    Text("读取中…")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 16)
            Text(KimiAgentsMDSupport.footer)
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 16)
                .padding(.bottom, 12)
        }
        .padding(.top, 8)
    }

    private func loadServers() async {
        let loaded: [RemoteServer]
        if let injectedServers {
            loaded = injectedServers
        } else {
            loaded = ((try? RemoteServerStore().load()) ?? [])
        }
        servers = loaded.filter { $0.provider == .kimiCode }
        if selectedServerID == nil || !servers.contains(where: { $0.id == selectedServerID }) {
            selectedServerID = servers.first?.id
        }
        await loadSelected()
    }

    private func loadSelected() async {
        guard let server = selectedServer else {
            client = nil
            document = .empty
            return
        }
        let bridge = KimiBridgeClient(server: server)
        client = bridge
        document = .empty
        isLoading = true
        errorText = nil
        saved = false
        defer { isLoading = false }
        do {
            let result = try await bridge.globalAgentsMD(server: server)
            guard selectedServerID == server.id else { return }
            document = KimiAgentsMDDocument(
                path: result.path, content: result.content, revision: result.revision
            )
        } catch {
            guard selectedServerID == server.id else { return }
            document = .empty
            errorText = KimiAgentsMDSupport.errorMessage(error)
        }
    }

    private func save() async {
        guard let server = selectedServer, let bridge = client else { return }
        guard KimiAgentsMDSupport.canSave(
            content: document.content, revision: document.revision, saving: isSaving
        ) else {
            return
        }
        isSaving = true
        errorText = nil
        saved = false
        defer { isSaving = false }
        do {
            let newRevision = try await bridge.saveGlobalAgentsMD(
                server: server, path: document.path,
                content: document.content, revision: document.revision
            )
            guard selectedServerID == server.id else { return }
            document.revision = newRevision
            markSaved()
        } catch {
            if KimiAgentsMDSupport.isConflict(error) {
                pendingOverwriteContent = document.content
                showingConflict = true
            } else {
                errorText = KimiAgentsMDSupport.errorMessage(error)
            }
        }
    }

    private func forceOverwrite(_ text: String) async {
        guard let server = selectedServer, let bridge = client else { return }
        isSaving = true
        errorText = nil
        saved = false
        defer { isSaving = false }
        do {
            let latest = try await bridge.globalAgentsMD(server: server)
            let newRevision = try await bridge.saveGlobalAgentsMD(
                server: server, path: latest.path, content: text, revision: latest.revision
            )
            guard selectedServerID == server.id else { return }
            document = KimiAgentsMDDocument(
                path: latest.path, content: text, revision: newRevision
            )
            markSaved()
        } catch {
            if KimiAgentsMDSupport.isConflict(error) {
                errorText = KimiAgentsMDSupport.conflictMessage
            } else {
                errorText = KimiAgentsMDSupport.errorMessage(error)
            }
        }
    }

    private func markSaved() {
        saved = true
        errorText = nil
        let token = UUID()
        savedToken = token
        _Concurrency.Task {
            try? await _Concurrency.Task.sleep(for: .seconds(2))
            await MainActor.run {
                if savedToken == token { saved = false }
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
