import FeralSharedCore
import Foundation
import UIKit
import DeepSeekTools

/// 按住说话的提示/错误。界面只认这几种，测试也能直接比较。
public enum VoiceAlert: Identifiable, Equatable {
    case missingKey
    case permissionDenied
    case permissionGranted
    case emptyResult
    case failed(String)

    public var id: String {
        switch self {
        case .missingKey: "missingKey"
        case .permissionDenied: "permissionDenied"
        case .permissionGranted: "permissionGranted"
        case .emptyResult: "emptyResult"
        case .failed(let message): "failed-\(message)"
        }
    }

    public var title: String {
        switch self {
        case .missingKey: "还没有 DeepSeek 语音 Key"
        case .permissionDenied: "需要麦克风权限"
        case .permissionGranted: "麦克风已授权"
        case .emptyResult: "没有识别到内容"
        case .failed: "语音识别失败"
        }
    }

    public var message: String {
        switch self {
        case .missingKey: "去设置里填一把 DeepSeek 语音 Key（语音识别和语音播报共用）。"
        case .permissionDenied: "到系统设置里允许 Feral 使用麦克风。"
        case .permissionGranted: "再次按住麦克风即可说话。"
        case .emptyResult: "再说一次试试。"
        case .failed(let message): message
        }
    }

    /// 弹窗是否该提供「去设置」。
    public var opensSettings: Bool {
        self == .missingKey || self == .permissionDenied
    }
}

/// 按住说话的状态机：按住开始录、上滑取消、松手转写，成功后把文字交给宿主直接发送。
///
/// 录音期间 UI 不能替换手指下的视图，所以这里只发布状态，布局由 ChatComposer 自己保持稳定。
@MainActor
public final class VoiceInputController: ObservableObject {
    public enum Phase: Equatable {
        case idle
        case recording
        case transcribing
    }

    @Published public private(set) var phase: Phase = .idle
    @Published public private(set) var elapsed: TimeInterval = 0
    @Published public private(set) var cancelArmed = false
    @Published public private(set) var editArmed = false
    @Published public private(set) var autoStopped = false
    @Published public var alert: VoiceAlert?

    /// 转写成功后的回调。宿主写入输入框并立即发送。
    public var onTranscript: ((String) -> Void)?
    /// 转写完成但只放进输入框，不发送（录音面板的笔按钮）。
    public var onTranscriptForEditing: ((String) -> Void)?
    public var onRecordingStarted: (() -> Void)?

    private var recorder: VoiceRecording?
    private let hasKey: () -> Bool
    private let permission: () -> VoicePermission
    private let requestPermission: () async -> Bool
    private let transcribe: (URL) async throws -> String
    private let now: () -> Date

    private var startedAt: Date?
    private var ticker: Task<Void, Never>?
    private var transcribeTask: Task<Void, Never>?
    private var transcribeGeneration = 0

    deinit {
        ticker?.cancel()
        transcribeTask?.cancel()
    }

    nonisolated init(
        recorder: VoiceRecording? = nil,
        hasKey: @escaping () -> Bool = { DeepSeekKeyStore.isSaved() },
        permission: @escaping () -> VoicePermission = { VoicePermission.current },
        requestPermission: @escaping () async -> Bool = { await VoicePermission.request() },
        transcribe: @escaping (URL) async throws -> String = { url in
            guard let key = DeepSeekKeyStore.savedKey() else {
                throw DeepSeekToolsError(feature: .asr, kind: .http, status: 401, message: "缺少 Key")
            }
            return try await DeepSeekToolsClient(apiKey: key).transcribe(fileURL: url)
        },
        now: @escaping () -> Date = Date.init
    ) {
        self.recorder = recorder
        self.hasKey = hasKey
        self.permission = permission
        self.requestPermission = requestPermission
        self.transcribe = transcribe
        self.now = now
    }

    @MainActor
    public static func live() -> VoiceInputController { VoiceInputController() }

    nonisolated public convenience init() {
        // 显式传一个标签参数，避免重载解析再次选中这个零参数 convenience init 造成递归。
        self.init(recorder: nil)
    }

    public func press() {
        guard phase == .idle else { return }
        guard hasKey() else {
            alert = .missingKey
            return
        }

        switch permission() {
        case .denied:
            alert = .permissionDenied
        case .undetermined:
            Task { [weak self] in
                guard let self else { return }
                let granted = await requestPermission()
                alert = granted ? .permissionGranted : .permissionDenied
            }
        case .granted:
            startRecording()
        }
    }

    public func dragChanged(translation: CGSize) {
        guard phase == .recording else { return }
        cancelArmed = translation.height < -60
        editArmed = !cancelArmed && translation.width > 80
    }

    public func release() {
        guard phase == .recording else { return }
        if cancelArmed {
            recorder?.cancel()
            reset()
            return
        }
        finishRecording(forEditing: editArmed)
    }

    /// 松手时用最终位移决定发送 / 取消 / 编辑，避免拖动过程中的状态丢失。
    public func release(translation: CGSize) {
        dragChanged(translation: translation)
        release()
    }

    /// 松手时用屏幕坐标命中面板上的取消（左）或铅笔（右）区域。
    public func release(location: CGPoint) {
        guard phase == .recording else { return }
        let size = UIScreen.main.bounds.size
        let lowerHalf = location.y > size.height * 0.55
        if lowerHalf, location.x < size.width * 0.4 {
            cancel()
            return
        }
        if lowerHalf, location.x > size.width * 0.6 {
            finishRecording(forEditing: true)
            return
        }
        finishRecording()
    }

    public func dragChanged(location: CGPoint) {
        guard phase == .recording else { return }
        let size = UIScreen.main.bounds.size
        let lowerHalf = location.y > size.height * 0.55
        cancelArmed = lowerHalf && location.x < size.width * 0.4
        editArmed = lowerHalf && location.x > size.width * 0.6
    }

    /// 停止录音，转写后只交给输入框编辑，不发送。
    public func finishForEditing() {
        guard phase == .recording else { return }
        finishRecording(forEditing: true)
    }

    /// 手势被系统取消、App 退到后台或来电打断时调用：停录音、删文件、不发送。
    public func cancel() {
        transcribeGeneration += 1
        transcribeTask?.cancel()
        transcribeTask = nil
        ticker?.cancel()
        ticker = nil
        if phase == .recording {
            recorder?.cancel()
        }
        reset()
    }

    public func dismissAlert() {
        alert = nil
    }

    /// 测试可驱动的时间推进；真实运行时由 0.1 秒的循环调用。
    public func tick() {
        guard phase == .recording, let startedAt else { return }
        elapsed = now().timeIntervalSince(startedAt)
        if elapsed >= VoiceRecordingRules.autoStopDuration {
            elapsed = VoiceRecordingRules.maxDuration
            autoStopped = true
            finishRecording()
        }
    }

    private func startRecording() {
        do {
            _ = try engine().start()
            startedAt = now()
            elapsed = 0
            cancelArmed = false
            editArmed = false
            phase = .recording
            onRecordingStarted?()
            startTicker()
        } catch {
            alert = .failed(error.localizedDescription)
        }
    }

    private func startTicker() {
        ticker?.cancel()
        ticker = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(100))
                guard !Task.isCancelled else { break }
                self?.tick()
            }
        }
    }

    private func finishRecording(forEditing: Bool = false) {
        ticker?.cancel()
        ticker = nil
        guard let clip = recorder?.stop() else {
            reset()
            return
        }
        elapsed = min(clip.duration, VoiceRecordingRules.maxDuration)

        guard VoiceRecordingRules.shouldTranscribe(clip.duration) else {
            try? FileManager.default.removeItem(at: clip.url)
            reset()
            return
        }

        phase = .transcribing
        transcribeGeneration += 1
        let generation = transcribeGeneration
        transcribeTask = Task { [weak self] in
            guard let self else { return }
            do {
                let text = try await transcribe(clip.url)
                try? FileManager.default.removeItem(at: clip.url)
                guard !Task.isCancelled, generation == self.transcribeGeneration else { return }
                transcribeTask = nil
                deliver(text, forEditing: forEditing)
            } catch {
                try? FileManager.default.removeItem(at: clip.url)
                guard !Task.isCancelled, generation == self.transcribeGeneration else { return }
                transcribeTask = nil
                alert = .failed(DeepSeekVoiceErrorText.message(for: error))
                reset()
            }
        }
    }

    private func deliver(_ text: String, forEditing: Bool) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        reset()
        guard !trimmed.isEmpty else {
            alert = .emptyResult
            return
        }
        if forEditing {
            onTranscriptForEditing?(trimmed)
        } else {
            onTranscript?(trimmed)
        }
    }

    /// 第一次真正录音时才创建 AVAudioRecorder，让 init 保持 nonisolated，方便 `@StateObject` 初始化。
    private func engine() -> VoiceRecording {
        if let recorder { return recorder }
        let made = VoiceRecorder()
        made.onInterruption = { [weak self] in self?.cancel() }
        recorder = made
        return made
    }

    private func reset() {
        ticker?.cancel()
        ticker = nil
        phase = .idle
        elapsed = 0
        cancelArmed = false
        editArmed = false
        autoStopped = false
        startedAt = nil
    }
}
