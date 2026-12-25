import Foundation

/// 录音的硬规则：接口最长 120 秒、最大 8 MiB；太短的片段当误触丢弃。
/// 规则单独放这里，状态机与测试共用，不依赖 AVAudioRecorder。
public enum VoiceRecordingRules {
    static let minDuration: TimeInterval = 0.5
    static let maxDuration: TimeInterval = 120
    /// 自动停的阈值留半秒余量，避免上传时刚好越过接口的 120 秒上限。
    static let autoStopDuration: TimeInterval = maxDuration - 0.5
    static let maxBytes = 8 * 1024 * 1024

    public static func shouldTranscribe(_ duration: TimeInterval) -> Bool {
        duration >= minDuration
    }

    public static func fits(_ byteCount: Int) -> Bool {
        byteCount <= maxBytes
    }

    /// 录音计时 `m:ss`，向上取整：0.1 秒就显示 0:01，到 120 秒显示 2:00。
    public static func clock(_ elapsed: TimeInterval) -> String {
        let seconds = max(0, Int(elapsed.rounded(.up)))
        return "\(seconds / 60):\(String(format: "%02d", seconds % 60))"
    }
}
