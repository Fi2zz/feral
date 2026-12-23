import Foundation
import UniformTypeIdentifiers

/// 文件树里的一个节点。目录的 id 带尾随 `/`，与展开集合和 UI 的 key 一致。
nonisolated struct RemoteFileNode: Identifiable, Equatable, Sendable {
    let id: String
    let path: String
    let absolutePath: String
    let name: String
    let isDirectory: Bool
    var children: [RemoteFileNode]?
    var byteCount: Int64? = nil
    var gitStatus: String? = nil
}

/// 文本预览读取结果（`fs:read` 截断信息保留给预览 sheet 提示）。
nonisolated struct RemoteFileTextRead: Equatable, Sendable {
    var text: String
    var truncated: Bool
    var size: Int64?

    init(text: String, truncated: Bool = false, size: Int64? = nil) {
        self.text = text
        self.truncated = truncated
        self.size = size
    }
}

/// 展开后的一行；depth 从 0 开始，用来做缩进。
nonisolated struct RemoteFileRow: Identifiable, Equatable {
    var node: RemoteFileNode
    var depth: Int

    var id: String { node.id }
}

/// 把 `fs/find` 的扁平路径拼成树，并提供排序、展开和大小汇总。
nonisolated enum RemoteFileTree {
    static func build(entries: [RemoteFileEntry], directory: String) -> [RemoteFileNode] {
        var roots: [String: Builder] = [:]
        for entry in entries {
            guard let node = Builder(entry: entry, directory: directory) else { continue }
            insert(node, into: &roots)
        }
        return sorted(roots.values.map { $0.node() })
    }

    static func fileCount(_ nodes: [RemoteFileNode]) -> Int {
        nodes.reduce(0) { total, node in
            total + (node.isDirectory ? fileCount(node.children ?? []) : 1)
        }
    }

    static func rows(_ nodes: [RemoteFileNode], expanded: Set<String>) -> [RemoteFileRow] {
        rows(nodes, expanded: expanded, depth: 0)
    }

    static func folderSize(_ node: RemoteFileNode, sizes: [String: Int64]) -> Int64? {
        if !node.isDirectory {
            return sizes[node.id] ?? node.byteCount
        }
        guard let children = node.children else { return nil }
        if children.isEmpty { return 0 }
        var total: Int64 = 0
        for child in children {
            guard let size = folderSize(child, sizes: sizes) else { return nil }
            total += size
        }
        return total
    }

    static func sizeText(_ bytes: Int64?) -> String? {
        guard let bytes else { return nil }
        if bytes == 0 { return "0 KB" }
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        formatter.allowsNonnumericFormatting = false
        return formatter.string(fromByteCount: bytes)
    }

    /// Unix 隐藏项：路径里任一段以 `.` 开头。
    static func isHidden(path: String) -> Bool {
        path.split(separator: "/").contains { $0.hasPrefix(".") }
    }

    static func isText(path: String) -> Bool {
        let ext = (path as NSString).pathExtension.lowercased()
        if ext.isEmpty {
            let name = (path as NSString).lastPathComponent
            if name == ".DS_Store" { return false }
            if name.hasPrefix(".") { return true }
            return textFileNames.contains(name.lowercased())
        }
        if textExtensions.contains(ext) { return true }
        guard let type = UTType(filenameExtension: ext) else { return false }
        return type.conforms(to: .text) || type.conforms(to: .sourceCode)
    }

    static func isMarkdown(path: String) -> Bool {
        let ext = (path as NSString).pathExtension.lowercased()
        return ext == "md" || ext == "markdown"
    }

    /// 规范化路径（合并 `..` / `.` / 重复斜杠）；相对路径保持原样。
    static func normalizedPath(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        guard trimmed.hasPrefix("/") else { return trimmed }
        return URL(fileURLWithPath: trimmed).standardizedFileURL.path
    }

    static func isWithinRoot(_ path: String, root: String) -> Bool {
        let cleanRoot = normalizedPath(root)
        let cleanPath = normalizedPath(path)
        guard !cleanRoot.isEmpty, !cleanPath.isEmpty else { return false }
        if cleanRoot == "/" { return cleanPath.hasPrefix("/") }
        return cleanPath == cleanRoot || cleanPath.hasPrefix(cleanRoot + "/")
    }

    /// 会话目录外的系统临时目录（agent 产物常见 `/tmp/...`）：允许回退全局 `fs:content` 读取。
    static func isTemporaryExternalPath(_ path: String) -> Bool {
        let clean = normalizedPath(path)
        guard clean.hasPrefix("/") else { return false }
        for root in ["/tmp", "/private/tmp", "/var/folders", "/private/var/folders"] {
            if clean == root || clean.hasPrefix(root + "/") { return true }
        }
        return false
    }

    /// Kimi 的 `fs:read` / `fs:content` 需要项目内绝对路径；OpenCode 保持相对路径。
    static func resolvedReadPath(
        _ path: String, directory: String, provider: RemoteProvider
    ) -> String {
        guard !path.hasPrefix("/"), provider == .kimiCode else { return path }
        let base = normalizedPath(directory)
        guard base.hasPrefix("/") else { return path }
        let joined = (base as NSString).appendingPathComponent(path)
        return (joined as NSString).standardizingPath
    }

    private static let textFileNames: Set<String> = [
        "makefile", "gnumakefile", "dockerfile", "containerfile", "license", "licence",
        "copying", "notice", "readme", "changelog", "authors", "contributors", "codeowners",
        "procfile", "gemfile", "rakefile", "vagrantfile", "brewfile", "podfile", "cartfile",
        "fastfile", "appfile", "justfile", "taskfile", "go.mod", "go.sum", "cargo.lock",
    ]

    private static let textExtensions: Set<String> = [
        "md", "markdown", "txt", "text", "json", "yaml", "yml", "toml", "log", "csv",
        "xml", "html", "htm", "css", "js", "ts", "tsx", "jsx", "swift", "kt", "kts",
        "py", "go", "rs", "java", "c", "cpp", "h", "m", "mm", "sh", "zsh", "bash",
        "sql", "ini", "conf", "cfg", "rb", "php", "pl", "lua", "r", "scala", "cs",
        "vb", "gradle", "properties", "env",
    ]

    private static func rows(
        _ nodes: [RemoteFileNode], expanded: Set<String>, depth: Int
    ) -> [RemoteFileRow] {
        var result: [RemoteFileRow] = []
        for node in nodes {
            result.append(RemoteFileRow(node: node, depth: depth))
            if node.isDirectory, expanded.contains(node.id), let children = node.children {
                result += rows(children, expanded: expanded, depth: depth + 1)
            }
        }
        return result
    }

    private static func insert(_ incoming: Builder, into roots: inout [String: Builder]) {
        let components = incoming.relativePath.split(separator: "/").map(String.init)
        guard let first = components.first else { return }
        if let existing = roots[first] {
            if components.count == 1 {
                if existing.isDirectory, incoming.isDirectory {
                    incoming.adopt(existing)
                    roots[first] = incoming
                } else if existing.isDirectory {
                    existing.insert(incoming, remaining: [incoming.name])
                } else {
                    roots[first] = incoming.isDirectory ? incoming : existing
                }
            } else {
                existing.insert(incoming, remaining: Array(components.dropFirst()))
            }
            return
        }

        if components.count == 1 {
            roots[first] = incoming
            return
        }
        let root = Builder(directoryNode: first, path: first, directory: incoming.directory)
        root.insert(incoming, remaining: Array(components.dropFirst()))
        roots[first] = root
    }

    private static func sorted(_ nodes: [RemoteFileNode]) -> [RemoteFileNode] {
        nodes.sorted(by: order).map { node in
            var copy = node
            copy.children = node.children.map { sorted($0) }
            return copy
        }
    }

    private static func order(_ lhs: RemoteFileNode, _ rhs: RemoteFileNode) -> Bool {
        if lhs.isDirectory != rhs.isDirectory { return lhs.isDirectory }
        let lhsHidden = lhs.name.hasPrefix(".")
        let rhsHidden = rhs.name.hasPrefix(".")
        if lhsHidden != rhsHidden { return !lhsHidden }
        return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
    }

    /// 建树用的引用类型，避免在递归里反复复制数组。
    private final class Builder {
        let directory: String
        let relativePath: String
        let name: String
        let isDirectory: Bool
        let gitStatus: String?
        private(set) var children: [String: Builder] = [:]

        init?(entry: RemoteFileEntry, directory: String) {
            let raw: String
            if entry.path.hasPrefix(directory + "/") {
                raw = String(entry.path.dropFirst(directory.count + 1))
            } else {
                raw = entry.path
            }
            let trimmed = raw.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            guard !trimmed.isEmpty else { return nil }
            self.directory = directory
            self.relativePath = trimmed
            self.name = (trimmed as NSString).lastPathComponent
            self.isDirectory = entry.isDirectory || entry.path.hasSuffix("/")
            self.gitStatus = entry.gitStatus
        }

        init(directoryNode name: String, path: String, directory: String) {
            self.directory = directory
            self.relativePath = path
            self.name = name
            self.isDirectory = true
            self.gitStatus = nil
        }

        func adopt(_ other: Builder) {
            for (key, value) in other.children {
                children[key] = value
            }
        }

        func insert(_ incoming: Builder, remaining: [String]) {
            guard let head = remaining.first else { return }
            if remaining.count == 1 {
                children[head] = incoming
                return
            }
            let childPath = relativePath + "/" + head
            let child = children[head]
                ?? Builder(directoryNode: head, path: childPath, directory: directory)
            child.insert(incoming, remaining: Array(remaining.dropFirst()))
            children[head] = child
        }

        func node() -> RemoteFileNode {
            let absolute = (directory as NSString).appendingPathComponent(relativePath)
            let id = isDirectory ? absolute + "/" : absolute
            let kids = isDirectory ? children.values.map { $0.node() } : nil
            return RemoteFileNode(
                id: id,
                path: relativePath,
                absolutePath: absolute,
                name: name,
                isDirectory: isDirectory,
                children: kids,
                gitStatus: gitStatus
            )
        }
    }
}
