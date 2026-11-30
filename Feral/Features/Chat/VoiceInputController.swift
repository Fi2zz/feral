import Foundation

/// 按住说话的提示/错误。界面只认这几种，测试也能直接比较。
enum VoiceAlert: Identifiable, Equatable {
    case missingKey
    case permissionDenied
    case permissionGranted
    case emptyResult
    case failed(String)

    var id: String {
        switch self {
        case .missingKey: "missingKey"
        case .permissionDenied: "permissionDenied"
        case .permissionGranted: "permissionGranted"
        case .emptyResult: "emptyResult"
        case .failed(let message): "failed-\(message)"
        }
    }

    var title: String {
        switch self {
        case .missingKey: "还没有语音识别 Key"
        case .permissionDenied: "需要麦克风权限"
        case .permissionGranted: "麦克风已授权"
        case .emptyResult: "没有识别到内容"
        case .failed: "语音识别失败"
        }
    }

    var message: String {
        switch self {
        case .missingKey: "去设置里填一把 DeepSeek ASR Key（和对话用的 Key 分开保存）。"
        case .permissionDenied: "到系统设置里允许 Feral 使用麦克风。"
        case .permissionGranted: "再次按住麦克风即可说话。"
        case .emptyResult: "再说一次试试。"
        case .failed(let message): message
        }
    }

    /// 弹窗是否该提供「去设置」。
    var opensSettings: Bool {
        self == .missingKey || self == .permissionDenied
    }
}

/// 按住说话的状态机：按住开始录、上滑取消、松手转写，成功后把文字交给宿主直接发送。
///
/// 录音期间 UI 不能替换手指下的视图，所以这里只发布状态，布局由 ChatComposer 自己保持稳定。
@MainActor
final class VoiceInputController: ObservableObject {
    enum Phase: Equatable {
        case idle
        case recording
        case transcribing
    }

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var elapsed: TimeInterval = 0
    @Published private(set) var cancelArmed = false
    @Published private(set) var autoStopped = false
    /// 识别结果：在蓝色面板里先给用户看到，同时已经发送上屏。
    @Published private(set) var recognizedText = ""
    @Published var alert: VoiceAlert?

    /// 转写成功后的回调。宿主写入输入框并立即发送。
    var onTranscript: ((String) -> Void)?

    private var recorder: VoiceRecording?
    private let hasKey: () -> Bool
    private let permission: () -> VoicePermission
    private let requestPermission: () async -> Bool
    private let transcribe: (URL) async throws -> String
    private let now: () -> Date

    private var startedAt: Date?
    private var ticker: Task<Void, Never>?

    nonisolated init(
        recorder: VoiceRecording? = nil,
        hasKey: @escaping () -> Bool = { AsrKeyStore.isSaved() },
        permission: @escaping () -> VoicePermission = { VoicePermission.current },
        requestPermission: @escaping () async -> Bool = { await VoicePermission.request() },
        transcribe: @escaping (URL) async throws -> String = { url in
            guard let key = AsrKeyStore.savedKey() else {
                throw AsrError.http(status: 401, message: "缺少 ASR Key")
            }
            return try await DeepSeekAsrClient(apiKey: key).transcribe(fileURL: url)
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
    static func live() -> VoiceInputController { VoiceInputController() }

    func press() {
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

    func dragChanged(translationY: CGFloat) {
        guard phase == .recording else { return }
        cancelArmed = translationY < -60
    }

    func release() {
        guard phase == .recording else { return }
        if cancelArmed {
            recorder?.cancel()
            reset()
            return
        }
        finishRecording()
    }

    /// 手势被系统取消、App 退到后台或来电打断时调用：停录音、删文件、不发送。
    func cancel() {
        ticker?.cancel()
        ticker = nil
        if phase == .recording {
            recorder?.cancel()
        }
        reset()
    }

    func dismissAlert() {
        alert = nil
    }

    /// 测试可驱动的时间推进；真实运行时由 0.1 秒的循环调用。
    func tick() {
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
            phase = .recording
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

    private func finishRecording() {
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
        Task { [weak self] in
            guard let self else { return }
            do {
                let text = try await transcribe(clip.url)
                try? FileManager.default.removeItem(at: clip.url)
                deliver(text)
            } catch {
                try? FileManager.default.removeItem(at: clip.url)
                alert = .failed(error.localizedDescription)
                reset()
            }
        }
    }

    private func deliver(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            reset()
            alert = .emptyResult
            return
        }
        recognizedText = trimmed
        // 先上屏发送，面板保留一小会儿让用户看清识别结果，再收起。
        onTranscript?(trimmed)
        Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(600))
            self?.reset()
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
        autoStopped = false
        recognizedText = ""
        startedAt = nil
    }
}
