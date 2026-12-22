import Foundation

extension KimiClient {
    func uploadPromptAttachment(
        server: RemoteServer, sourceURL: URL, name: String, mime: String
    ) async throws -> RemoteUploadedFile {
        let fileData = try Data(contentsOf: sourceURL)
        let form = KimiMultipartForm.make(
            fileData: fileData, filename: name, mime: mime
        )
        let (data, status) = try await perform(
            "/api/v1/files", method: "POST", body: form.data, contentType: form.contentType
        )
        guard status == 200,
              let envelope = try? JSONDecoder().decode(UploadEnvelope.self, from: data),
              envelope.code == 0,
              let payload = envelope.data
        else { throw KimiError.map(status: status, data: data) }
        return RemoteUploadedFile(
            fileID: payload.id, size: payload.size,
            name: payload.name, mime: payload.mediaType
        )
    }
}

private nonisolated struct UploadEnvelope: Decodable {
    var code: Int
    var msg: String?
    var data: UploadPayload?
}

private nonisolated struct UploadPayload: Decodable {
    var id: String
    var name: String
    var mediaType: String
    var size: Int

    private enum CodingKeys: String, CodingKey {
        case id, name, size
        case mediaType = "media_type"
    }
}
