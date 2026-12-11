import Foundation

/// Quick Look / 分享用的临时文件。一次预览一个 session 目录，关闭后整目录删。
final class PreviewTempStore {
    static let defaultRoot = FileManager.default.temporaryDirectory
        .appendingPathComponent("FeralPreview", isDirectory: true)

    private let root: URL
    private(set) var session: URL?

    init(root: URL = PreviewTempStore.defaultRoot) {
        self.root = root
    }

    func makeSession() throws -> URL {
        if let session { return session }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let directory = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        session = directory
        return directory
    }

    func write(_ data: Data, name: String) throws -> URL {
        let directory = try makeSession()
        let safeName = Self.safeName(name)
        let url = directory.appendingPathComponent(safeName)
        try data.write(to: url, options: .atomic)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var mutable = url
        try? mutable.setResourceValues(values)
        return url
    }

    func cleanup() {
        if let session {
            try? FileManager.default.removeItem(at: session)
        }
        session = nil
    }

    /// 启动时不可能有正在展示的预览，整批清掉上次进程留下的临时文件。
    static func cleanupAtLaunch(
        root: URL = defaultRoot,
        tempRoot: URL = FileManager.default.temporaryDirectory
    ) {
        try? FileManager.default.removeItem(at: root)
        guard let entries = try? FileManager.default.contentsOfDirectory(
            at: tempRoot, includingPropertiesForKeys: nil
        ) else { return }
        for entry in entries {
            let name = entry.lastPathComponent
            guard name.hasPrefix("feral-file-")
                    || name.hasPrefix("feral-files-")
                    || name.hasPrefix("feral-history-") else { continue }
            try? FileManager.default.removeItem(at: entry)
        }
    }

    private static func safeName(_ name: String) -> String {
        let last = (name as NSString).lastPathComponent
        let cleaned = RemoteFileUpload.sanitizedName(last)
        return cleaned.isEmpty ? "file" : cleaned
    }
}
