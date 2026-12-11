import AVFoundation
import DeepSeekTools
import StreamTTSCore

/// 一次播报的生命周期：准备好音频会话 → 开始合成 → 边收边播 → 收尾 / 取消。
@MainActor
protocol TtsPlayback: AnyObject {
    func start() async throws
    func yield(text: String)
    func finish() async
    func cancel()
}

/// `StreamTTSCore` 的播放适配层：管 App 的音频会话，并把中断 / 拔线转成取消。
///
/// 会话固定 `.playback` + `.spokenAudio` + `.duckOthers`，结束或取消时用
/// `.notifyOthersOnDeactivation` 把其他 App 的声音还回去。中断和路由变化只取消
/// 当前播报，不自动续播——续播由上层决定。
@MainActor
final class StreamTtsPlayback: TtsPlayback {
    private let controller: StreamingTTSController
    private let audioSession: AVAudioSession
    private var isActive = false
    private var observers: [NSObjectProtocol] = []

    init(provider: any TTSProvider) {
        self.controller = StreamingTTSController(provider: provider)
        self.audioSession = .sharedInstance()
    }

    func start() async throws {
        try activateSession()
        isActive = true
        observeSession()

        do {
            try await controller.start()
        } catch {
            releaseSession()
            throw Self.mapped(error)
        }
    }

    func yield(text: String) {
        controller.yield(text: text)
    }

    func finish() async {
        controller.finish()
        await controller.waitUntilFinished()
        releaseSession()
    }

    func cancel() {
        controller.cancel()
        releaseSession()
    }

    // MARK: - Audio session

    private func activateSession() throws {
        do {
            try audioSession.setCategory(.playback, mode: .spokenAudio, options: [.duckOthers])
            try audioSession.setActive(true)
        } catch {
            throw DeepSeekToolsError(
                feature: .tts,
                kind: .audio,
                message: error.localizedDescription
            )
        }
    }

    private func releaseSession() {
        guard isActive else { return }
        isActive = false

        for observer in observers {
            NotificationCenter.default.removeObserver(observer)
        }
        observers.removeAll()

        try? audioSession.setActive(false, options: [.notifyOthersOnDeactivation])
    }

    /// 只取消当前播报，不自动续播。
    private func observeSession() {
        let center = NotificationCenter.default

        observers.append(center.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: audioSession,
            queue: .main
        ) { [weak self] notification in
            guard let rawValue = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                  AVAudioSession.InterruptionType(rawValue: rawValue) == .began
            else { return }
            Task { @MainActor [weak self] in
                self?.cancel()
            }
        })

        observers.append(center.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: audioSession,
            queue: .main
        ) { [weak self] notification in
            let rawValue = notification.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt
            guard Self.shouldCancel(for: rawValue.flatMap(AVAudioSession.RouteChangeReason.init)) else {
                return
            }
            Task { @MainActor [weak self] in
                self?.cancel()
            }
        })
    }

    /// 新设备接入和切换分类不打断当前播报；其余路由变化（拔耳机、覆盖路由等）直接取消。
    nonisolated private static func shouldCancel(for reason: AVAudioSession.RouteChangeReason?) -> Bool {
        switch reason {
        case .newDeviceAvailable, .categoryChange:
            return false
        default:
            return true
        }
    }

    private static func mapped(_ error: Error) -> DeepSeekToolsError {
        if let error = error as? DeepSeekToolsError { return error }
        if let error = error as? StreamTTSError {
            return DeepSeekToolsError(
                feature: .tts,
                kind: .audio,
                message: String(describing: error)
            )
        }
        return DeepSeekToolsError(
            feature: .tts,
            kind: .audio,
            message: error.localizedDescription
        )
    }
}
