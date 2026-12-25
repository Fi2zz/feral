import FeralSharedCore
import SwiftUI

/// 电脑上正在运行的 shell；只看输出和停止。
struct RemoteShellsView: View {
    let store: RemoteMonitorStore
    @State private var selected: RemoteShell?

    var body: some View {
        List {
            if store.shells.isEmpty {
                ContentUnavailableView(
                    "没有正在运行的 shell",
                    systemImage: "terminal",
                    description: Text("agent 启动的命令会出现在这里。")
                )
                .listRowBackground(Color.clear)
            } else {
                ForEach(store.shells) { shell in
                    Button {
                        selected = shell
                        _Concurrency.Task { await store.loadShellOutput(shell.id) }
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(shell.command)
                                    .font(.system(.caption, design: .monospaced))
                                    .lineLimit(2)
                                Text(shell.status)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button(role: .destructive) {
                                _Concurrency.Task { await store.stopShell(shell.id) }
                            } label: {
                                Image(systemName: "stop.circle")
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .buttonStyle(.plain)
                }
            }

            if !store.jobs.isEmpty {
                Section("后台任务") {
                    ForEach(store.jobs) { job in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(job.kind)
                                Text(job.status)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button(role: .destructive) {
                                _Concurrency.Task { await store.cancelJob(job.id) }
                            } label: {
                                Image(systemName: "xmark.circle")
                            }
                            .buttonStyle(.plain)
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
        .navigationTitle("Shell")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            await store.loadShells()
            await store.loadJobs()
        }
        .refreshable {
            await store.loadShells()
            await store.loadJobs()
        }
        .sheet(item: $selected) { shell in
            NavigationStack {
                ScrollView {
                    Text(store.shellOutputs[shell.id] ?? "读取输出…")
                        .font(.system(.caption, design: .monospaced))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding()
                        .textSelection(.enabled)
                }
                .navigationTitle(shell.command)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        CloseButton { selected = nil }
                    }
                }
            }
        }
    }
}
