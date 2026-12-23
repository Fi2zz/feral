import SwiftUI

/// 电脑目录浏览器：只列文件夹，支持返回上级；Kimi 支持在当前目录下新建文件夹。
/// 通过 onPick 回调返回选中目录的绝对路径，由外部控制导航返回，避免多层 dismiss 歧义。
struct RemoteDirectoryPickerView: View {
    let store: RemoteMonitorStore
    let initialPath: String?
    let onPick: (String) -> Void

    @State private var page: RemoteDirectoryPage?
    @State private var loading = false
    @State private var errorText: String?
    @State private var showingNewFolder = false
    @State private var newFolderName = ""

    var body: some View {
        List {
            if let current = page?.path {
                Section {
                    Label(current, systemImage: "folder.fill")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                }
            }
            if loading {
                HStack { Spacer(); ProgressView(); Spacer() }
            } else if let errorText {
                Section {
                    Text(errorText).font(.callout).foregroundStyle(.secondary)
                    Button("重试") {
                        _Concurrency.Task { await load(page?.path ?? initialPath) }
                    }
                }
            } else {
                Section("子目录") {
                    if let parent = page?.parentPath {
                        Button {
                            _Concurrency.Task { await load(parent) }
                        } label: {
                            Label("上级目录", systemImage: "arrow.up.to.line")
                                .foregroundStyle(.primary)
                        }
                    }
                    if directoryEntries.isEmpty {
                        Text("没有子文件夹").font(.caption).foregroundStyle(.secondary)
                    }
                    ForEach(directoryEntries) { entry in
                        Button {
                            _Concurrency.Task { await load(entry.path) }
                        } label: {
                            Label(
                                (entry.path as NSString).lastPathComponent,
                                systemImage: "folder"
                            )
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        }
                    }
                }
            }
        }
        .navigationTitle("选择目录")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if store.server.provider == .kimiCode {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        newFolderName = ""
                        showingNewFolder = true
                    } label: {
                        Image(systemName: "folder.badge.plus")
                    }
                    .disabled(page == nil || loading)
                    .accessibilityIdentifier("remote.newFolderButton")
                }
            }
        }
        .safeAreaInset(edge: .bottom) {
            Button {
                if let path = page?.path, !path.isEmpty { onPick(path) }
            } label: {
                Text("使用此目录")
                    .font(.headline)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
            }
            .buttonStyle(.borderedProminent)
            .disabled(page == nil || loading)
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(.bar)
        }
        .task { await load(initialPath) }
        .alert("新建文件夹", isPresented: $showingNewFolder) {
            TextField("文件夹名称", text: $newFolderName)
            Button("取消", role: .cancel) {}
            Button("创建") { createFolder() }
                .disabled(newFolderName.trimmingCharacters(in: .whitespaces).isEmpty)
        }
    }

    private var directoryEntries: [RemoteFileEntry] {
        (page?.entries ?? []).sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
    }

    private func load(_ path: String?) async {
        loading = true
        errorText = nil
        defer { loading = false }
        do {
            page = try await store.browseDirectories(path: path)
        } catch {
            errorText = (error as? RemoteError)?.message ?? error.localizedDescription
        }
    }

    private func createFolder() {
        guard let current = page?.path else { return }
        let name = newFolderName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, !name.contains("/") else { return }
        let target = URL(fileURLWithPath: current).appending(path: name).path
        _Concurrency.Task {
            do {
                _ = try await store.createDirectory(path: target)
                await load(current)
            } catch {
                errorText = (error as? RemoteError)?.message ?? error.localizedDescription
            }
        }
    }
}
