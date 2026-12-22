import Foundation

nonisolated struct KimiCapabilities: Decodable, Equatable, Sendable {
    var websocket: Bool? = nil
    var fileUpload: Bool? = nil
    var fsQuery: Bool? = nil
    var sessionContinue: Bool? = nil

    private enum CodingKeys: String, CodingKey {
        case websocket
        case fileUpload = "file_upload"
        case fsQuery = "fs_query"
        case sessionContinue = "session_continue"
    }
}
