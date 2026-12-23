import Foundation
import KimiKit

/// 小桥接 enum：把 Feral 图片/文件模型转成 KAP `content` 数组 JSON Data。
/// 返回格式与旧版完全一致（`[[String: Any]]` JSON 数组），内部走包内 `KimiPromptBuilder`（含图片 file_id 修复）。
nonisolated enum KimiPromptContentBuilder {
    static func data(
        text: String, images: [RemoteImage], files: [RemoteFileReference],
        skills: [KimiSkillRef] = []
    ) throws -> Data {
        let content = try blocks(text: text, images: images, files: files, skills: skills)
        return try JSONSerialization.data(withJSONObject: content)
    }

    static func blocks(
        text: String, images: [RemoteImage], files: [RemoteFileReference],
        skills: [KimiSkillRef] = []
    ) throws -> [[String: Any]] {
        let input = KimiPromptInput(
            text: text,
            images: images.map { image in
                KimiPromptImage(
                    data: image.data,
                    fileID: image.remote?.fileID,
                    mime: image.mime,
                    name: image.name
                )
            },
            files: files.map { file in
                KimiPromptFile(
                    fileID: file.fileID,
                    path: file.path.isEmpty ? nil : file.path,
                    name: file.name,
                    mime: file.mime,
                    byteCount: file.byteCount.map(Int64.init)
                )
            },
            skills: skills
        )
        do {
            return try KimiPromptBuilder.contentBlocks(input: input)
        } catch {
            throw KimiBridgeError.map(error, isDirect: false)
        }
    }
}
