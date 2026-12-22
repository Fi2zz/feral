import Foundation

nonisolated enum KimiPromptContentBuilder {
    static func data(
        text: String, images: [RemoteImage], files: [RemoteFileReference]
    ) throws -> Data {
        let blocks = try blocks(text: text, images: images, files: files)
        return try JSONSerialization.data(withJSONObject: blocks)
    }

    static func blocks(
        text: String, images: [RemoteImage], files: [RemoteFileReference]
    ) throws -> [[String: Any]] {
        var result: [[String: Any]] = text.isEmpty ? [] : [["type": "text", "text": text]]
        for image in images {
            guard let data = image.data else { continue }
            result.append([
                "type": "image",
                "source": [
                    "kind": "base64", "media_type": image.mime,
                    "data": data.base64EncodedString(),
                ],
            ])
        }
        for file in files { result.append(try fileBlock(file)) }
        return result
    }

    private static func fileBlock(_ file: RemoteFileReference) throws -> [String: Any] {
        if let fileID = file.fileID {
            guard let size = file.byteCount else {
                throw RemoteError("附件信息不完整，请重新选择附件。")
            }
            if file.mime.lowercased().hasPrefix("video/") {
                return [
                    "type": "video",
                    "source": ["kind": "file", "file_id": fileID],
                    "name": file.name,
                ]
            }
            return [
                "type": "file", "file_id": fileID, "name": file.name,
                "media_type": file.mime, "size": size,
            ]
        }
        guard file.path.hasPrefix("/") else {
            throw RemoteError("文件路径无效，请重新选择文件。")
        }
        return [
            "type": "file", "path": file.path, "name": file.name, "media_type": file.mime,
        ]
    }
}
