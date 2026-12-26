import Foundation

nonisolated struct RemoteConnectionTiming: Equatable, Identifiable, Sendable {
    var stage: String
    var label: String
    var milliseconds: Int
    var detail: String

    var id: String { stage }

    init(stage: String, label: String, milliseconds: Int, detail: String = "") {
        self.stage = stage
        self.label = label
        self.milliseconds = milliseconds
        self.detail = detail
    }
}
