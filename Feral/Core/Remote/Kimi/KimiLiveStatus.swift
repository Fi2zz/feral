import Foundation

struct KimiLiveStatus: Equatable, Sendable {
    var openRequested: Bool
    var lastFrameAt: Date?
    var subscriptionPending: Bool
    var subscriptionAcknowledged: Bool
    var lastError: String?
}
