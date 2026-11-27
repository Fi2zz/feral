import Foundation

/// 纯同步状态机：根据已发送的消息与当前输入，给出有序的 Web 命令。
/// `reset` 会清空 Web 的 stream/status，因此每次全量重置都必须补发当前完整状态。
struct TranscriptSyncPlanner {
    private var lastSentIDs: [UUID] = []
    private var lastStream: TranscriptCommand?
    private var lastStatus: TranscriptCommand?
    private var lastTheme: TranscriptCommand?
    private(set) var needsFullReset = false

    mutating func commands(
        snapshot: TranscriptSnapshot,
        stream: TranscriptCommand,
        status: TranscriptCommand,
        theme: TranscriptCommand,
        forceReset: Bool = false
    ) -> [TranscriptCommand] {
        let diff = forceReset || needsFullReset
            ? TranscriptDiff.reset(snapshot.messages)
            : TranscriptDiffing.diff(sentIDs: lastSentIDs, payloads: snapshot.messages)

        if case .reset(let messages) = diff {
            lastSentIDs = []
            lastStream = nil
            lastStatus = nil
            lastTheme = nil

            lastSentIDs = messages.map(\.id)
            lastStream = stream
            lastStatus = status
            lastTheme = theme
            return [.reset(TranscriptSnapshot(
                messages: messages,
                theme: snapshot.theme,
                fontScale: snapshot.fontScale
            )), stream, status, theme]
        }

        var commands: [TranscriptCommand] = []
        if case .append(let messages) = diff {
            commands.append(.append(messages))
            lastSentIDs = snapshot.messages.map(\.id)
        }
        if stream != lastStream {
            commands.append(stream)
            lastStream = stream
        }
        if status != lastStatus {
            commands.append(status)
            lastStatus = status
        }
        if theme != lastTheme {
            commands.append(theme)
            lastTheme = theme
        }
        return commands
    }

    mutating func noteSendFailure() {
        needsFullReset = true
    }

    mutating func noteFullSyncSucceeded() {
        needsFullReset = false
    }
}
