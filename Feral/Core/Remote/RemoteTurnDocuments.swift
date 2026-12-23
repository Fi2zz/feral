import Foundation
import KimiKit

/// 轮次文档的展示类型，用来选择卡片图标。
nonisolated enum RemoteDocumentKind: Hashable, Sendable {
    case image
    case document
    case presentation
    case spreadsheet
    case other
}

/// 一轮任务产出的一个可预览文档。
nonisolated struct RemoteDocumentFile: Identifiable, Equatable, Hashable, Sendable {
    let path: String
    let name: String
    let title: String
    let typeLabel: String
    let kind: RemoteDocumentKind

    var id: String { path }
}

extension RemoteDocumentFile {
    /// 文本类文档用 Markdown / 纯文本预览，其余（含 SVG、RTF）交给 QuickLook。
    var prefersTextPreview: Bool {
        switch kind {
        case .image, .presentation, .spreadsheet:
            return false
        case .document, .other:
            let ext = (path as NSString).pathExtension.lowercased()
            return Self.textPreviewExtensions.contains(ext)
        }
    }

    private static let textPreviewExtensions: Set<String> = [
        "md", "markdown", "txt", "html", "htm", "tex",
    ]
}

/// 从工具改动路径与轮次 diff 路径里提取项目内的文档，规范化、分类并去重。
nonisolated enum RemoteTurnDocuments {
    static func documents(
        paths: [String], directory: String
    ) -> [RemoteDocumentFile] {
        var seen: Set<String> = []
        var result: [RemoteDocumentFile] = []
        for raw in paths {
            guard let path = relativePath(raw, directory: directory),
                  !RemoteFileTree.isHidden(path: path)
            else { continue }
            let ext = (path as NSString).pathExtension.lowercased()
            guard !ext.isEmpty, let kind = kind(for: ext),
                  seen.insert(path).inserted
            else { continue }
            let name = (path as NSString).lastPathComponent
            let stem = (name as NSString).deletingPathExtension
            result.append(RemoteDocumentFile(
                path: path,
                name: name,
                title: stem.isEmpty ? name : stem,
                typeLabel: ext.uppercased(),
                kind: kind
            ))
        }
        return result
    }

    static func documents(
        for turn: RemoteTurn, directory: String, diffPaths: [String] = []
    ) -> [RemoteDocumentFile] {
        var paths: [String] = []
        for tool in turn.tools where tool.status == .succeeded {
            paths.append(contentsOf: tool.changedFiles)
        }
        paths.append(contentsOf: diffPaths)
        return documents(paths: paths, directory: directory)
    }

    /// 工具记录兜底：从成功的 `Edit`/`Write` 工具合并同文件起止内容并计算增删。
    /// 失败的运行工具不计入；同路径保持首次出现顺序合并为一个 change。
    static func changesFromTools(in turn: RemoteTurn) -> [KimiTurnFileChange] {
        var order: [String] = []
        var merged: [String: MergedToolEdit] = [:]
        for tool in turn.tools {
            guard tool.status == .succeeded,
                  let edit = toolEdit(from: tool)
            else { continue }
            if var existing = merged[edit.path] {
                existing.after = edit.after
                merged[edit.path] = existing
            } else {
                order.append(edit.path)
                merged[edit.path] = MergedToolEdit(
                    before: edit.before,
                    after: edit.after,
                    hadBefore: edit.before != nil,
                    isWrite: edit.isWrite
                )
            }
        }
        return order.compactMap { path in
            guard let entry = merged[path] else { return nil }
            let start = entry.before ?? ""
            let end = entry.after
            let lines = KimiDiff.lines(before: start, after: end)
            let additions = lines.filter { $0.kind == .add }.count
            let deletions = lines.filter { $0.kind == .delete }.count
            let status: String = {
                if !entry.hadBefore && (entry.isWrite || !end.isEmpty) { return "added" }
                return "modified"
            }()
            return KimiTurnFileChange(
                path: path, status: status, additions: additions, deletions: deletions,
                isBinary: false, isOversize: false
            )
        }
    }

    /// 工具记录兜底的红绿 diff 行（`path` 匹配已合并的 Edit/Write 记录）。
    static func toolDiffLines(in turn: RemoteTurn, path: String) -> [KimiDiffLine] {
        let changes = changesFromTools(in: turn)
        guard changes.contains(where: { $0.path == path }) else { return [] }
        var before: String?
        var after = ""
        var seen = false
        for tool in turn.tools {
            guard tool.status == .succeeded,
                  let edit = toolEdit(from: tool),
                  edit.path == path
            else { continue }
            if !seen {
                before = edit.before
                seen = true
            }
            after = edit.after
        }
        guard seen else { return [] }
        return KimiDiff.lines(before: before ?? "", after: after)
    }

    private struct MergedToolEdit {
        var before: String?
        var after: String
        var hadBefore: Bool
        var isWrite: Bool
    }

    private static func toolEdit(
        from tool: RemoteTool
    ) -> (path: String, before: String?, after: String, isWrite: Bool)? {
        let lower = tool.name.lowercased()
        let isWrite = lower == "write"
        let isEdit = lower == "edit"
        guard isWrite || isEdit else { return nil }
        let path = (tool.files + tool.changedFiles)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty }
        guard let path else { return nil }
        let after: String
        if isWrite {
            after = tool.writeContent ?? tool.afterText ?? ""
        } else {
            after = tool.afterText ?? ""
        }
        return (path, tool.beforeText, after, isWrite)
    }

    private static func relativePath(_ raw: String, directory: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let rootURL = URL(fileURLWithPath: directory, isDirectory: true)
            .standardizedFileURL
        var root = rootURL.path
        if root.count > 1, root.hasSuffix("/") { root.removeLast() }
        let candidateURL = trimmed.hasPrefix("/")
            ? URL(fileURLWithPath: trimmed).standardizedFileURL
            : rootURL.appendingPathComponent(trimmed).standardizedFileURL
        let candidate = candidateURL.path
        guard candidate.hasPrefix(root + "/") else { return nil }
        let relative = String(candidate.dropFirst(root.count + 1))
        return relative.isEmpty ? nil : relative
    }

    private static func kind(for ext: String) -> RemoteDocumentKind? {
        if imageExtensions.contains(ext) { return .image }
        if documentExtensions.contains(ext) { return .document }
        if presentationExtensions.contains(ext) { return .presentation }
        if spreadsheetExtensions.contains(ext) { return .spreadsheet }
        return nil
    }

    private static let imageExtensions: Set<String> = [
        "png", "jpg", "jpeg", "webp", "gif", "heic", "heif",
        "bmp", "tiff", "tif", "svg", "avif",
    ]

    private static let documentExtensions: Set<String> = [
        "pdf", "doc", "docx", "rtf", "pages", "txt", "md",
        "markdown", "epub", "odt", "html", "htm", "tex",
    ]

    private static let presentationExtensions: Set<String> = [
        "ppt", "pptx", "key", "odp",
    ]

    private static let spreadsheetExtensions: Set<String> = [
        "xls", "xlsx", "csv", "numbers", "ods",
    ]
}
