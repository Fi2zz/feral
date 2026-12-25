@testable import FeralSharedVoice
import Foundation
import Testing

@testable import Feral

@Suite("语音录音规则")
struct VoiceRecordingRulesTests {
    @Test("短于 0.5 秒丢弃，0.5 秒起转写")
    func minimumDuration() {
        #expect(VoiceRecordingRules.shouldTranscribe(0) == false)
        #expect(VoiceRecordingRules.shouldTranscribe(0.49) == false)
        #expect(VoiceRecordingRules.shouldTranscribe(0.5))
        #expect(VoiceRecordingRules.shouldTranscribe(1.2))
        #expect(VoiceRecordingRules.shouldTranscribe(120))
    }

    @Test("接口上限：120 秒、8 MiB；自动停在 119.5 秒")
    func limits() {
        #expect(VoiceRecordingRules.maxDuration == 120)
        #expect(VoiceRecordingRules.autoStopDuration == 119.5)
        #expect(VoiceRecordingRules.autoStopDuration < VoiceRecordingRules.maxDuration)
        #expect(VoiceRecordingRules.maxBytes == 8 * 1024 * 1024)
        #expect(VoiceRecordingRules.fits(0))
        #expect(VoiceRecordingRules.fits(VoiceRecordingRules.maxBytes))
        #expect(VoiceRecordingRules.fits(VoiceRecordingRules.maxBytes + 1) == false)
    }

    @Test("计时显示 m:ss，向上取整")
    func clock() {
        #expect(VoiceRecordingRules.clock(0) == "0:00")
        #expect(VoiceRecordingRules.clock(0.1) == "0:01")
        #expect(VoiceRecordingRules.clock(59.2) == "1:00")
        #expect(VoiceRecordingRules.clock(65) == "1:05")
        #expect(VoiceRecordingRules.clock(120) == "2:00")
        #expect(VoiceRecordingRules.clock(-3) == "0:00")
    }
}
