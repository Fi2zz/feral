import Foundation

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
