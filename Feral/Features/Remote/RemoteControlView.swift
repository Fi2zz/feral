import FeralSharedCore
import KimiKit
import SwiftUI

/// 远程控制面：当前会话的模型/agent，以及电脑上的 MCP server。
struct RemoteControlView: View {
    let store: RemoteMonitorStore

    @Environment(\.dismiss) private var dismiss
    @State private var kimiMCPNotice: String?
    @State private var kimiMCPError: String?
    @State private var busyMCPName: String?
    @State private var pendingTrustEntry: KimiMCPEntry?
    @State private var pendingTrustEnabled = false

    var body: some View {
        NavigationStack {
            List {
                Section("模型") {
                    if store.selectedSessionID == nil {
                        Text("先打开一个会话，再切换模型。")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    } else if store.models.isEmpty {
                        Text("没有读到可选模型。")
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(store.models) { model in
                            Button {
                                _Concurrency.Task { await store.switchModel(model) }
                            } label: {
                                HStack {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(model.name)
                                            .foregroundStyle(.primary)
                                        Text(model.id)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    if model.matches(store.selectedSession?.model) {
                                        Image(systemName: "checkmark")
                                            .foregroundStyle(.tint)
                                    }
                                }
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }

                if store.capabilities.agentSwitching {
                    Section("Agent") {
                        if store.selectedSessionID == nil {
                            Text("先打开一个会话，再切换 agent。")
                                .font(.callout)
                                .foregroundStyle(.secondary)
                        } else if store.agents.isEmpty {
                            Text("没有读到 agent。")
                                .foregroundStyle(.secondary)
                        } else {
                            ForEach(store.agents) { agent in
                                Button {
                                    _Concurrency.Task { await store.switchAgent(agent) }
                                } label: {
                                    HStack {
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(agent.name)
                                                .foregroundStyle(.primary)
                                            if let description = agent.description, !description.isEmpty {
                                                Text(description)
                                                    .font(.caption)
                                                    .foregroundStyle(.secondary)
                                                    .lineLimit(2)
                                            }
                                        }
                                        Spacer()
                                        if store.selectedSession?.agent == agent.name {
                                            Image(systemName: "checkmark")
                                                .foregroundStyle(.tint)
                                        }
                                    }
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }

                Section("工具") {
                    if let directory = store.selectedSession?.directory {
                        NavigationLink {
                            RemoteFileTreeView(
                                store: store, directory: directory, mode: .browse
                            )
                        } label: {
                            Label("文件浏览", systemImage: "folder")
                        }
                    } else {
                        Text("先打开一个会话，再浏览文件。")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                    NavigationLink {
                        RemoteShellsView(store: store)
                    } label: {
                        Label("Shell 面板", systemImage: "terminal")
                    }
                }

                if store.server.provider == .kimiCode {
                    kimiMCPSection
                } else {
                    Section("MCP") {
                        if store.mcpServers.isEmpty {
                            Text("这台电脑没有配置 MCP server。")
                                .foregroundStyle(.secondary)
                        } else {
                            ForEach(store.mcpServers) { server in
                                if store.capabilities.mcpToggle {
                                    Toggle(server.name, isOn: Binding(
                                        get: { server.isConnected },
                                        set: { connected in
                                            _Concurrency.Task {
                                                await store.setMCPConnected(server, connected: connected)
                                            }
                                        }
                                    ))
                                } else {
                                    HStack {
                                        Text(server.name)
                                        Spacer()
                                        Text(server.status == "connected"
                                            ? "已启用"
                                            : server.status == "configured"
                                                ? "已启用（配置）"
                                                : server.status == "unknown" ? "状态未知" : "已停用")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                            }
                        }
                    }
                }

                if let error = store.controlError {
                    Section {
                        Text(error)
                            .font(.callout)
                            .foregroundStyle(.red)
                    }
                }
            }
            .navigationTitle("电脑控制")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    CloseButton { dismiss() }
                }
            }
            .task { await store.loadControlCatalog() }
            .alert(
                "信任此项目并开启 MCP？",
                isPresented: Binding(
                    get: { pendingTrustEntry != nil },
                    set: { if !$0 { pendingTrustEntry = nil } }
                )
            ) {
                Button("信任此项目并开启") {
                    guard let entry = pendingTrustEntry else { return }
                    let enabled = pendingTrustEnabled
                    pendingTrustEntry = nil
                    _Concurrency.Task {
                        let outcome = await store.trustKimiProjectAndEnableMCP(entry, enabled: enabled)
                        await MainActor.run { handleMCPOutcome(outcome) }
                    }
                }
                Button("取消", role: .cancel) { pendingTrustEntry = nil }
            } message: {
                Text("信任该项目后，将允许加载项目的 MCP server 与 hooks 配置。")
            }
        }
    }

    @ViewBuilder
    private var kimiMCPSection: some View {
        Section {
            if store.capabilities.mcpToggle && !store.kimiMCPEntries.isEmpty {
                kimiMCPEntriesContent
            } else {
                kimiMCPConfigStatusContent
            }
            if let errorMessage = kimiMCPError {
                Text(errorMessage)
                    .font(.caption)
                    .foregroundStyle(.red)
            }
        } header: {
            Text("MCP")
        } footer: {
            Text("这里的开关修改 Kimi Code 配置文件，执行重载或新开会话后生效；不展示运行时连接状态。")
        }
    }

    @ViewBuilder
    private var kimiMCPEntriesContent: some View {
        if let notice = kimiMCPNotice {
            VStack(alignment: .leading, spacing: 6) {
                Text(notice)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if notice == KimiMCPSupport.successNotice {
                    Button("立即重载会话") {
                        _Concurrency.Task {
                            let ok = await store.reloadSessionConfig()
                            await MainActor.run {
                                if ok {
                                    kimiMCPNotice = nil
                                    kimiMCPError = nil
                                } else {
                                    kimiMCPError = store.sendError ?? "重新加载会话失败"
                                }
                            }
                        }
                    }
                    .font(.caption.weight(.semibold))
                }
            }
        }
        ForEach(Array(store.kimiMCPEntries.enumerated()), id: \.offset) { pair in
            self.kimiMCPRow(pair.element)
        }
    }

    @ViewBuilder
    private var kimiMCPConfigStatusContent: some View {
        if store.mcpServers.isEmpty {
            Text("这台电脑没有配置 MCP server。")
                .foregroundStyle(.secondary)
        } else {
            ForEach(store.mcpServers) { server in
                HStack {
                    Text(server.name)
                    Spacer()
                    Text(KimiMCPSupport.statusLabel(server.status))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private func kimiMCPRow(_ entry: KimiMCPEntry) -> some View {
        let readOnly = !entry.editable || entry.managed
        let isBusy = busyMCPName == entry.name
        let subtitle = "\(entry.source.isEmpty ? "config" : entry.source) · \(entry.scope)\(readOnly ? " · 只读" : "")"
        return VStack(alignment: .leading, spacing: 2) {
            Toggle(isOn: Binding(
                get: { entry.enabled },
                set: { enabled in
                    _Concurrency.Task {
                        let outcome = await store.toggleKimiMCPEntry(entry, enabled: enabled)
                        await MainActor.run {
                            handleMCPOutcome(outcome, entry: entry, requestedEnabled: enabled)
                        }
                    }
                }
            )) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(entry.name)
                    Text(subtitle)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
            .disabled(readOnly || isBusy)
            if readOnly {
                Text(entry.managed || entry.source == "plugin" || entry.source == "managed"
                    ? KimiMCPSupport.readOnlyMessage
                    : "该配置项不可在此修改")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func handleMCPOutcome(
        _ outcome: KimiMCPToggleOutcome,
        entry: KimiMCPEntry? = nil,
        requestedEnabled: Bool? = nil
    ) {
        switch outcome {
        case .updated:
            kimiMCPNotice = KimiMCPSupport.successNotice
            kimiMCPError = nil
        case .readOnly:
            kimiMCPError = KimiMCPSupport.readOnlyMessage
        case let .needsTrust(workspaceID):
            kimiMCPError = KimiMCPSupport.needsTrustMessage
            let resolved = entry ?? store.kimiMCPEntries.first(where: {
                $0.projectId == workspaceID && $0.projectId != nil
            }) ?? store.kimiMCPEntries.first(where: { $0.projectId != nil })
            if let resolved {
                pendingTrustEnabled = requestedEnabled ?? !resolved.enabled
                pendingTrustEntry = resolved
            }
        case let .failed(message):
            kimiMCPError = message
        }
    }
}
