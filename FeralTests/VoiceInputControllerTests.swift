@testable import FeralSharedVoice
import Foundation
import Testing
import DeepSeekTools

@testable import Feral

@MainActor
private final class FakeRecorder: VoiceRecording {
    var started = false
    var cancelled = false
    var stopCount = 0
    var startError: Error?
    var clipDuration: TimeInterval = 1.0
    let fileURL = FileManager.default.temporaryDirectory
        .appendingPathComponent("voice-test-\(UUID().uuidString).wav")

    func start() throws -> URL {
        if let startError { throw startError }
        started = true
        try Data(repeating: 0x11, count: 16).write(to: fileURL)
        return fileURL
    }

    func stop() -> (url: URL, duration: TimeInterval)? {
        stopCount += 1
        if !FileManager.default.fileExists(atPath: fileURL.path) {
            try? Data(repeating: 0x11, count: 16).write(to: fileURL)
        }
        return (fileURL, clipDuration)
    }

    func cancel() {
        cancelled = true
        try? FileManager.default.removeItem(at: fileURL)
    }
}

@MainActor
private final class TestClock {
    var now = Date(timeIntervalSince1970: 1_000)
}

@MainActor
private final class Spy {
    var transcribedURLs: [URL] = []
    var transcripts: [String] = []
    var requestPermissionCount = 0
}

@MainActor
private func waitUntil(
    timeout: TimeInterval = 1,
    _ condition: @MainActor () -> Bool
) async {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
        if condition() { return }
        try? await Task.sleep(for: .milliseconds(10))
    }
    Issue.record("等待条件超时")
}

@Suite("语音输入状态机", .serialized)
@MainActor
struct VoiceInputControllerTests {
    @Test("transcribing 中取消后，非协作迟到结果不回调也不写 alert")
    func cancelTranscriptionDropsLateResult() async {
        let recorder = FakeRecorder()
        let spy = Spy()
        var continuation: CheckedContinuation<String, Never>?
        let controller = VoiceInputController(
            recorder: recorder,
            hasKey: { true },
            permission: { .granted },
            transcribe: { _ in
                await withCheckedContinuation { continuation = $0 }
            }
        )
        controller.onTranscript = { spy.transcripts.append($0) }
        controller.press()
        controller.release()
        #expect(controller.phase == .transcribing)

        controller.cancel()
        continuation?.resume(returning: "迟到的文本")
        try? await Task.sleep(for: .milliseconds(50))

        #expect(spy.transcripts.isEmpty)
        #expect(controller.alert == nil)
        #expect(controller.phase == .idle)
    }

    @Test("transcribing 中取消后，迟到失败不弹错误")
    func cancelTranscriptionDropsLateError() async {
        let recorder = FakeRecorder()
        var continuation: CheckedContinuation<String, any Error>?
        let controller = VoiceInputController(
            recorder: recorder,
            hasKey: { true },
            permission: { .granted },
            transcribe: { _ in
                try await withCheckedThrowingContinuation { continuation = $0 }
            }
        )
        controller.press()
        controller.release()
        controller.cancel()
        continuation?.resume(throwing: URLError(.timedOut))
        try? await Task.sleep(for: .milliseconds(50))

        #expect(controller.alert == nil)
        #expect(controller.phase == .idle)
    }

    @Test("没有 Key：不录音，提示去设置")
    func missingKey() {
        let recorder = FakeRecorder()
        let controller = VoiceInputController(recorder: recorder, hasKey: { false })

        controller.press()

        #expect(recorder.started == false)
        #expect(controller.phase == .idle)
        #expect(controller.alert == .missingKey)
    }

    @Test("权限被拒：不录音")
    func deniedPermission() {
        let recorder = FakeRecorder()
        let controller = VoiceInputController(
            recorder: recorder,
            hasKey: { true },
            permission: { .denied }
        )

        controller.press()

        #expect(recorder.started == false)
        #expect(controller.alert == .permissionDenied)
    }

    @Test("首次未授权：发起请求，本次不录音")
    func asksPermissionOnce() async {
        let recorder = FakeRecorder()
        let spy = Spy()
        let controller = VoiceInputController(
            recorder: recorder,
            hasKey: { true },
            permission: { .undetermined },
            requestPermission: { spy.requestPermissionCount += 1; return true }
        )

        controller.press()
        await waitUntil { controller.alert == .permissionGranted }

        #expect(spy.requestPermissionCount == 1)
        #expect(recorder.started == false)
        #expect(controller.phase == .idle)
    }

    @Test("上滑取消：不转写、删文件")
    func cancelBySliding() {
        let recorder = FakeRecorder()
        let spy = Spy()
        let controller = VoiceInputController(
            recorder: recorder,
            hasKey: { true },
            permission: { .granted },
            transcribe: { url in spy.transcribedURLs.append(url); return "不该出现" }
        )

        controller.press()
        controller.dragChanged(translation: CGSize(width: 0, height: -80))
        controller.release()

        #expect(recorder.cancelled)
        #expect(spy.transcribedURLs.isEmpty)
        #expect(controller.phase == .idle)
        #expect(FileManager.default.fileExists(atPath: recorder.fileURL.path) == false)
    }

    @Test("右滑到铅笔：转写后只放进输入框，不发送")
    func editBySliding() async {
        let recorder = FakeRecorder()
        let controller = VoiceInputController(
            recorder: recorder,
            hasKey: { true },
            permission: { .granted },
            transcribe: { _ in "编辑内容" }
        )
        var edited: String?
        var sent: String?
        controller.onTranscript = { sent = $0 }
        controller.onTranscriptForEditing = { edited = $0 }

        controller.press()
        controller.release(translation: CGSize(width: 100, height: 0))

        await waitUntil { edited != nil }
        #expect(edited == "编辑内容")
        #expect(sent == nil)
    }

    @Test("短于 0.5 秒丢弃")
    func tooShort() {
        let recorder = FakeRecorder()
        recorder.clipDuration = 0.3
        let spy = Spy()
        let controller = VoiceInputController(
            recorder: recorder,
            hasKey: { true },
            permission: { .granted },
            transcribe: { url in spy.transcribedURLs.append(url); return "不该出现" }
        )

        controller.press()
        controller.release()

        #expect(spy.transcribedURLs.isEmpty)
        #expect(controller.phase == .idle)
        #expect(FileManager.default.fileExists(atPath: recorder.fileURL.path) == false)
    }

    @Test("正常松手：转写后回调文本，文件删掉")
    func happyPath() async {
        let recorder = FakeRecorder()
        recorder.clipDuration = 1.2
        let spy = Spy()
        let controller = VoiceInputController(
            recorder: recorder,
            hasKey: { true },
            permission: { .granted },
            transcribe: { url in spy.transcribedURLs.append(url); return "你好" }
        )
        controller.onTranscript = { spy.transcripts.append($0) }

        controller.press()
        controller.release()
        await waitUntil { spy.transcripts.isEmpty == false }

        #expect(spy.transcripts == ["你好"])
        #expect(controller.phase == .idle)
        #expect(FileManager.default.fileExists(atPath: recorder.fileURL.path) == false)
    }

    @Test("识别结果为空：不发送，提示重试")
    func emptyTranscript() async {
        let recorder = FakeRecorder()
        let spy = Spy()
        let controller = VoiceInputController(
            recorder: recorder,
            hasKey: { true },
            permission: { .granted },
            transcribe: { _ in "   " }
        )
        controller.onTranscript = { spy.transcripts.append($0) }

        controller.press()
        controller.release()
        await waitUntil { controller.alert == .emptyResult }

        #expect(spy.transcripts.isEmpty)
        #expect(controller.phase == .idle)
    }

    @Test("转写失败：报错且不发送")
    func failure() async {
        let recorder = FakeRecorder()
        let spy = Spy()
        let controller = VoiceInputController(
            recorder: recorder,
            hasKey: { true },
            permission: { .granted },
            transcribe: { _ in
                throw DeepSeekToolsError(feature: .asr, kind: .http, status: 503, message: "")
            }
        )
        controller.onTranscript = { spy.transcripts.append($0) }

        controller.press()
        controller.release()
        await waitUntil {
            if case .failed = controller.alert { return true }
            return false
        }

        #expect(spy.transcripts.isEmpty)
        if case .failed(let message) = controller.alert {
            #expect(message.contains("服务繁忙"))
        }
        #expect(controller.phase == .idle)
    }

    @Test("手势被系统取消：停录音、删文件、不转写")
    func cancelFromGesture() {
        let recorder = FakeRecorder()
        let spy = Spy()
        let controller = VoiceInputController(
            recorder: recorder,
            hasKey: { true },
            permission: { .granted },
            transcribe: { url in spy.transcribedURLs.append(url); return "不该出现" }
        )

        controller.press()
        #expect(controller.phase == .recording)
        controller.cancel()

        #expect(controller.phase == .idle)
        #expect(recorder.cancelled)
        #expect(spy.transcribedURLs.isEmpty)
        #expect(FileManager.default.fileExists(atPath: recorder.fileURL.path) == false)
    }

    @Test("到 120 秒自动停：只转写一次、只发送一次")
    func autoStopAtTwoMinutes() async {
        let recorder = FakeRecorder()
        recorder.clipDuration = 120
        let spy = Spy()
        let clock = TestClock()
        let controller = VoiceInputController(
            recorder: recorder,
            hasKey: { true },
            permission: { .granted },
            transcribe: { url in spy.transcribedURLs.append(url); return "很长的语音" },
            now: { clock.now }
        )
        controller.onTranscript = { spy.transcripts.append($0) }

        controller.press()
        #expect(controller.phase == .recording)

        clock.now = clock.now.addingTimeInterval(120)
        controller.tick()
        #expect(controller.autoStopped, "自动停要标记出来，面板显示已达 2 分钟")
        #expect(controller.phase == .transcribing)
        #expect(VoiceRecordingRules.clock(controller.elapsed) == "2:00", "不能显示 2:01")
        controller.tick()
        controller.release()
        await waitUntil { spy.transcripts.isEmpty == false }

        #expect(recorder.stopCount == 1)
        #expect(spy.transcribedURLs.count == 1)
        #expect(spy.transcripts == ["很长的语音"])
        #expect(controller.phase == .idle)
    }
}
