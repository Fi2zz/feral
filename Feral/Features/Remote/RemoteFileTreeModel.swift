import Foundation
import Observation

/// 文件树 sheet 的状态：树、展开集合、大小缓存。
/// 网络请求走 store；建树放到后台，主线程只接收结果。
@MainActor
@Observable
final class RemoteFileTreeModel {
    let directory: String
    private let store: RemoteMonitorStore

    private(set) var nodes: [RemoteFileNode] = []
    private(set) var expanded: Set<String> = []
    private(set) var sizes: [String: Int64] = [:]
    private(set) var isLoading = false
    private(set) var error: String?
    private(set) var isTruncated = false
    private(set) var showsHiddenAndIgnored = false

    private var sizeTasks: [String: Task<Void, Never>] = [:]
    private var loadedDirectories: Set<String> = []
    private var usedFallback = false
    private var ignoreRules: [RemoteGitignore.Rule] = []
    private let sizeSemaphore = AsyncSemaphore(limit: 6)

    init(store: RemoteMonitorStore, directory: String) {
        self.store = store
        self.directory = directory
    }

    var rows: [RemoteFileRow] {
        RemoteFileTree.rows(nodes, expanded: expanded)
    }

    var fileCount: Int {
        RemoteFileTree.fileCount(nodes)
    }

    func row(for id: String) -> RemoteFileRow? {
        rows.first { $0.id == id }
    }

    func load() async {
        isLoading = true
        error = nil
        isTruncated = false
        usedFallback = false
        loadedDirectories = []
        defer { isLoading = false }

        do {
            ignoreRules = await loadIgnoreRules()
            let entries = filtered(try await loadEntries())
            let directory = directory
            let built = await Task.detached(priority: .userInitiated) {
                RemoteFileTree.build(entries: entries, directory: directory)
            }.value
            nodes = built
            expanded = []
            sizes = [:]
            isTruncated = entries.count >= 5000
        } catch {
            self.error = Self.message(error)
        }
    }

    func setShowsHiddenAndIgnored(_ value: Bool) async {
        guard value != showsHiddenAndIgnored else { return }
        showsHiddenAndIgnored = value
        await load()
    }

    func toggle(_ node: RemoteFileNode) async {
        guard node.isDirectory else { return }
        if expanded.contains(node.id) {
            expanded.remove(node.id)
            return
        }
        expanded.insert(node.id)

        // OpenCode 一次拿到了整棵树；只有 Kimi/旧 server/find 失败时展开才补读。
        guard usedFallback || !store.supportsFileFind,
              !loadedDirectories.contains(node.id) else { return }
        loadedDirectories.insert(node.id)
        do {
            let listing = try await store.listFiles(
                directory: directory, path: node.absolutePath
            )
            let entries = filtered(listing.entries)
            let directory = directory
            let built = await Task.detached(priority: .userInitiated) {
                RemoteFileTree.build(entries: entries, directory: directory)
            }.value
            let children = findNode(in: built, id: node.id)?.children ?? built
            setChildren(children, for: node.id)
        } catch {
            loadedDirectories.remove(node.id)
            self.error = Self.message(error)
        }
    }

    func loadSize(_ node: RemoteFileNode) async {
        guard !node.isDirectory, node.byteCount == nil, sizeTasks[node.id] == nil else { return }
        let id = node.id
        let path = node.path
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.sizeSemaphore.wait()
            defer {
                self.sizeTasks[id] = nil
                _Concurrency.Task { await self.sizeSemaphore.signal() }
            }
            guard !Task.isCancelled else { return }
            guard let size = try? await self.store.fileSize(
                directory: self.directory, path: path
            ) else {
                return
            }
            self.sizes[id] = size
            self.updateNode(id: id) { $0.byteCount = size }
        }
        sizeTasks[id] = task
        await task.value
    }

    /// 文件夹：全部子项大小已知时显示总大小，否则显示文件数，避免空白。
    func sizeText(for node: RemoteFileNode) -> String? {
        if node.isDirectory {
            guard node.children != nil else { return nil }
            if let size = RemoteFileTree.folderSize(node, sizes: sizes) {
                return RemoteFileTree.sizeText(size)
            }
            return "\(descendantFileCount(node)) 项"
        }
        return RemoteFileTree.sizeText(node.byteCount)
    }

    func descendantFileCount(_ node: RemoteFileNode) -> Int {
        guard node.isDirectory, let children = node.children else {
            return node.isDirectory ? 0 : 1
        }
        return children.reduce(0) { $0 + descendantFileCount($1) }
    }

    func cancel() {
        for task in sizeTasks.values { task.cancel() }
        sizeTasks.removeAll()
    }

    private func loadIgnoreRules() async -> [RemoteGitignore.Rule] {
        let path = store.server.provider == .kimiCode
            ? (directory as NSString).appendingPathComponent(".gitignore")
            : ".gitignore"
        guard let text = try? await store.readFile(directory: directory, path: path) else {
            return []
        }
        return RemoteGitignore.parse(text)
    }

    private func filtered(_ entries: [RemoteFileEntry]) -> [RemoteFileEntry] {
        entries.filter { entry in
            let path = entry.path.hasPrefix(directory + "/")
                ? String(entry.path.dropFirst(directory.count + 1))
                : entry.path
            // .git 是内部数据，永远不展示。
            if path == ".git" || path.hasPrefix(".git/") { return false }
            if !showsHiddenAndIgnored, RemoteFileTree.isHidden(path: path) {
                return false
            }
            guard !showsHiddenAndIgnored, !ignoreRules.isEmpty else { return true }
            return !RemoteGitignore.isIgnored(
                entry: entry, directory: directory, rules: ignoreRules
            )
        }
    }

    private func loadEntries() async throws -> [RemoteFileEntry] {
        if store.supportsFileFind {
            do {
                return try await store.findFiles(directory: directory)
            } catch {
                // find 不可用时退回逐层 list；list 再失败才把错误抛出去。
                usedFallback = true
            }
        } else {
            usedFallback = true
        }
        return try await store.listFiles(directory: directory, path: directory).entries
    }

    private func findNode(in nodes: [RemoteFileNode], id: String) -> RemoteFileNode? {
        for node in nodes {
            if node.id == id { return node }
            if let children = node.children, let found = findNode(in: children, id: id) {
                return found
            }
        }
        return nil
    }

    private func setChildren(_ children: [RemoteFileNode], for id: String) {
        updateNode(id: id) { $0.children = children }
    }

    private func updateNode(id: String, _ change: (inout RemoteFileNode) -> Void) {
        func walk(_ nodes: inout [RemoteFileNode]) -> Bool {
            for index in nodes.indices {
                if nodes[index].id == id {
                    change(&nodes[index])
                    return true
                }
                if var children = nodes[index].children, walk(&children) {
                    nodes[index].children = children
                    return true
                }
            }
            return false
        }
        _ = walk(&nodes)
    }

    private static func message(_ error: any Error) -> String {
        (error as? RemoteError)?.message ?? error.localizedDescription
    }
}

private actor AsyncSemaphore {
    private var available: Int
    private var waiters: [CheckedContinuation<Void, Never>] = []

    init(limit: Int) {
        available = limit
    }

    func wait() async {
        if available > 0 {
            available -= 1
            return
        }
        await withCheckedContinuation { waiters.append($0) }
    }

    func signal() {
        if let waiter = waiters.first {
            waiters.removeFirst()
            waiter.resume()
        } else {
            available += 1
        }
    }
}
