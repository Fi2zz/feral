import Foundation
import KimiKit

/// Kimi 会话导出、诊断包校验与附件文件名的纯逻辑（可单测，不依赖 UI）。
nonisolated enum RemoteKimiExport {
    static let diagnosticZipFailureMessage = "导出失败：服务器未返回压缩包"
    static let expiredAttachmentMessage = "文件已过期或已被清理"

    /// 清洗会话标题为安全的文件名片段：替换路径/控制字符，去掉首尾点与下划线，限制长度。
    static func sanitizedFilename(
        _ raw: String,
        fallback: String = "会话",
        maxLength: Int = 60
    ) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return fallback }
        let forbidden = CharacterSet(charactersIn: "/\\:*?\"<>|")
            .union(.controlCharacters)
            .union(.newlines)
        let replaced = String(trimmed.unicodeScalars.map { scalar -> String in
            forbidden.contains(scalar) ? "_" : String(scalar)
        }.joined())
        let collapsed = replaced
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: " ._"))
        var result = collapsed
        if result.count > maxLength {
            result = String(result.prefix(maxLength))
                .trimmingCharacters(in: CharacterSet(charactersIn: " ._"))
        }
        return result.isEmpty || result == "." || result == ".." ? fallback : result
    }

    /// 附件展示/预览用文件名：只取最后一段并去掉控制字符，防 `../../etc/passwd` 路径穿越。
    static func safeAttachmentFilename(_ raw: String, fallback: String = "附件") -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return fallback }
        let unified = trimmed.replacingOccurrences(of: "\\", with: "/")
        let last = (unified as NSString).lastPathComponent
        guard !last.isEmpty, last != "/", last != ".", last != ".." else { return fallback }
        let forbidden = CharacterSet(charactersIn: "/:").union(.controlCharacters)
        let cleaned = String(last.unicodeScalars.map { scalar -> String in
            forbidden.contains(scalar) ? "_" : String(scalar)
        }.joined())
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty || cleaned == "." || cleaned == ".." ? fallback : cleaned
    }

    static func markdownFileName(
        title: String,
        date: Date = Date(),
        timeZone: TimeZone = .current
    ) -> String {
        let safe = sanitizedFilename(title)
        return "\(safe)-\(dateStamp(date, timeZone: timeZone)).md"
    }

    static func markdownFileName(
        title: String,
        sessionID: String,
        date: Date = Date(),
        timeZone: TimeZone = .current
    ) -> String {
        let safe = sanitizedFilename(title)
        let short = shortSessionID(sessionID)
        return "\(safe)-\(dateStamp(date, timeZone: timeZone))-\(short).md"
    }

    static func diagnosticZipFileName(title: String, sessionID: String) -> String {
        let safe = sanitizedFilename(title)
        return "\(safe)-\(shortSessionID(sessionID)).zip"
    }

    static func isZip(_ data: Data) -> Bool {
        guard data.count >= 4 else { return false }
        let prefix = data.prefix(4)
        return prefix == Data([0x50, 0x4B, 0x03, 0x04])
    }

    /// 校验诊断包响应：PK 魔数通过；HTTP 200 JSON 错误信封抛服务端 code/msg；其他非 ZIP 抛统一中文错误。
    static func validateDiagnosticResponse(
        status: Int,
        contentType: String?,
        body: Data
    ) throws -> Data {
        if isZip(body) { return body }
        let trimmed = body.drop(while: { [9, 10, 13, 32].contains($0) })
        if !trimmed.isEmpty, trimmed.first == UInt8(ascii: "{"),
           let object = try? JSONSerialization.jsonObject(
               with: body, options: [.fragmentsAllowed]
           ) as? [String: Any] {
            let rawCode = object["code"]
            let code: Int?
            if let value = rawCode as? Int {
                code = value
            } else if let number = rawCode as? NSNumber {
                code = number.intValue
            } else if let string = rawCode as? String {
                code = Int(string)
            } else {
                code = nil
            }
            if let code, code != 0 {
                let message = (object["msg"] as? String)?
                    .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                throw KimiError(
                    code: code,
                    message: message.isEmpty ? "导出失败" : message,
                    httpStatus: status
                )
            }
        }
        throw KimiError(
            code: nil,
            message: diagnosticZipFailureMessage,
            httpStatus: status,
            kind: .invalidResponse
        )
    }

    static func writeMarkdownExport(
        _ markdown: String,
        title: String,
        sessionID: String,
        date: Date = Date()
    ) throws -> URL {
        let filename = markdownFileName(title: title, sessionID: sessionID, date: date)
        return try writeTemporaryFile(Data(markdown.utf8), filename: filename)
    }

    static func writeDiagnosticZip(
        _ data: Data,
        title: String,
        sessionID: String
    ) throws -> URL {
        let filename = diagnosticZipFileName(title: title, sessionID: sessionID)
        return try writeTemporaryFile(data, filename: filename)
    }

    static func isExpiredAttachmentError(_ error: any Error) -> Bool {
        let code = (error as? KimiError)?.code ?? (error as? RemoteError)?.code
        return code == 41_003 || code == 40_407
    }

    static func attachmentErrorMessage(_ error: any Error) -> String {
        if isExpiredAttachmentError(error) { return expiredAttachmentMessage }
        return errorMessage(for: error)
    }

    static func errorMessage(for error: any Error) -> String {
        if let kimi = error as? KimiError, !kimi.message.isEmpty { return kimi.message }
        if let remote = error as? RemoteError, !remote.message.isEmpty { return remote.message }
        let description = error.localizedDescription
        return description.isEmpty ? "操作失败" : description
    }

    private static func dateStamp(_ date: Date, timeZone: TimeZone) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(
            format: "%04d%02d%02d",
            parts.year ?? 1970, parts.month ?? 1, parts.day ?? 1
        )
    }

    private static func shortSessionID(_ sessionID: String) -> String {
        let cleaned = sessionID.filter { $0.isLetter || $0.isNumber }
        let tail = String(cleaned.suffix(6))
        return tail.isEmpty ? "session" : tail
    }

    private static func writeTemporaryFile(_ data: Data, filename: String) throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("feral-export-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent(filename)
        try data.write(to: url, options: .atomic)
        return url
    }
}
