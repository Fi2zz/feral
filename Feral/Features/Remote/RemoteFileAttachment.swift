import Foundation

/// 输入条里的远程文件 chip：上传中、已就绪、失败。
struct RemoteFileAttachment: Identifiable, Equatable {
    enum Status: Equatable {
        case uploading(sent: Int64)
        case ready
        case failed(String)
    }

    let id: UUID
    let name: String
    let mime: String
    var absolutePath: String?
    var relativePath: String?
    var sourceURL: URL?
    var byteCount: Int64?
    var status: Status
    var uploadedReference: RemoteFileReference?

    init(
        id: UUID = UUID(),
        name: String,
        mime: String,
        absolutePath: String? = nil,
        relativePath: String? = nil,
        sourceURL: URL? = nil,
        byteCount: Int64? = nil,
        status: Status,
        uploadedReference: RemoteFileReference? = nil
    ) {
        self.id = id
        self.name = name
        self.mime = mime
        self.absolutePath = absolutePath
        self.relativePath = relativePath
        self.sourceURL = sourceURL
        self.byteCount = byteCount
        self.status = status
        self.uploadedReference = uploadedReference
    }

    var reference: RemoteFileReference? {
        if let uploadedReference { return uploadedReference }
        guard status == .ready, let absolutePath else { return nil }
        return RemoteFileReference(name: name, mime: mime, path: absolutePath)
    }

    var blocksSend: Bool {
        if case .ready = status { return false }
        return true
    }

    var progress: Double? {
        guard case let .uploading(sent) = status, let byteCount, byteCount > 0 else {
            return nil
        }
        return min(1, Double(sent) / Double(byteCount))
    }
}
