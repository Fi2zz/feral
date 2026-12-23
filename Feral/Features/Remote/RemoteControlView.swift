import SwiftUI

/// 远程控制面：当前会话的模型/agent，以及电脑上的 MCP server。
struct RemoteControlView: View {
    let store: RemoteMonitorStore

    @Environment(\.dismiss) private var dismiss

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
        }
    }
}
