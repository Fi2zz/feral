import AVFoundation
import Foundation

/// 录音器抽象：状态机只依赖这几个动作，测试可以换成假的，不碰真实麦克风。
@MainActor
protocol VoiceRecording: AnyObject {
    func start() throws -> URL
    func stop() -> (url: URL, duration: TimeInterval)?
    func cancel()
}

enum VoicePermission: Equatable, Sendable {
    case granted
    case denied
    case undetermined

    static var current: VoicePermission {
        switch AVAudioApplication.shared.recordPermission {
        case .granted: .granted
        case .denied: .denied
        case .undetermined: .undetermined
        @unknown default: .denied
        }
    }

    static func request() async -> Bool {
        await withCheckedContinuation { continuation in
            AVAudioApplication.requestRecordPermission { granted in
                continuation.resume(returning: granted)
            }
        }
    }
}

enum VoiceRecorderError: LocalizedError {
    case cannotStart

    var errorDescription: String? {
        switch self {
        case .cannotStart: "无法开始录音，请检查麦克风权限"
        }
    }
}

/// 真实录音器：16 kHz、单声道、16 位 PCM WAV，正好对上 DeepSeek ASR 的输入规格。
/// 120 秒上限和临时文件清理由状态机负责，这里只管一段录音的开始与结束。
@MainActor
final class VoiceRecorder: VoiceRecording {
    private var recorder: AVAudioRecorder?
    private var fileURL: URL?

    func start() throws -> URL {
        guard VoicePermission.current == .granted else { throw VoiceRecorderError.cannotStart }

        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.record, mode: .default)
        try session.setActive(true)

        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("feral-voice-\(UUID().uuidString).wav")
        let settings: [String: Any] = [
            AVFormatIDKey: Int(kAudioFormatLinearPCM),
            AVSampleRateKey: 16_000.0,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
        ]

        let recorder = try AVAudioRecorder(url: url, settings: settings)
        guard recorder.record() else { throw VoiceRecorderError.cannotStart }

        self.recorder = recorder
        fileURL = url
        return url
    }

    func stop() -> (url: URL, duration: TimeInterval)? {
        guard let recorder, let fileURL else { return nil }
        let duration = recorder.currentTime
        recorder.stop()
        deactivateSession()
        self.recorder = nil
        self.fileURL = nil
        return (fileURL, duration)
    }

    func cancel() {
        guard let recorder, let fileURL else { return }
        recorder.stop()
        deactivateSession()
        try? FileManager.default.removeItem(at: fileURL)
        self.recorder = nil
        self.fileURL = nil
    }

    private func deactivateSession() {
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }
}
