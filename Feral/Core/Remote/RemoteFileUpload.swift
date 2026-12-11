import Foundation

nonisolated enum RemoteFileUpload {
    /// 服务端按目录隔离上传，文件名只保留可读部分，避免路径穿越。
    static func sanitizedName(_ name: String) -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let forbidden = CharacterSet(charactersIn: "/:").union(.controlCharacters)
        let result = trimmed.unicodeScalars
            .map { forbidden.contains($0) ? "_" : String($0) }
            .joined()
        return result.isEmpty ? "file" : result
    }

    static func targetPath(tmp: String, name: String, id: UUID = UUID()) -> String {
        let base = tmp.hasSuffix("/") ? String(tmp.dropLast()) : tmp
        return "\(base)/uploads/\(id.uuidString.lowercased())/\(sanitizedName(name))"
    }
}
