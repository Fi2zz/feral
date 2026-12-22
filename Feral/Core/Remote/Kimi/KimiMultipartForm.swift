import Foundation

nonisolated enum KimiMultipartForm {
    static func make(
        fileData: Data, filename: String, mime: String
    ) -> (data: Data, contentType: String) {
        let boundary = "Feral-\(UUID().uuidString)"
        let safeName = RemoteFileUpload.sanitizedName(filename)
            .replacingOccurrences(of: "\"", with: "_")
            .replacingOccurrences(of: "\r", with: "_")
            .replacingOccurrences(of: "\n", with: "_")
        var body = Data()
        body.append(contentsOf: "--\(boundary)\r\n".utf8)
        body.append(contentsOf: "Content-Disposition: form-data; name=\"file\"; filename=\"\(safeName)\"\r\n".utf8)
        body.append(contentsOf: "Content-Type: \(mime)\r\n\r\n".utf8)
        body.append(fileData)
        body.append(contentsOf: "\r\n--\(boundary)--\r\n".utf8)
        return (body, "multipart/form-data; boundary=\(boundary)")
    }
}
