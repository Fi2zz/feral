@testable import FeralSharedVoice
import Testing

@testable import Feral

@Suite("语音转写落点")
struct VoiceTranscriptDeliveryTests {
    @Test("空闲时直接发送")
    func sendsWhenIdle() {
        #expect(VoiceTranscriptDelivery.action(isSending: false, isSearching: false) == .send)
    }

    @Test("生成或搜索中保留草稿，不静默丢掉")
    func keepsDraftWhenBusy() {
        #expect(VoiceTranscriptDelivery.action(isSending: true, isSearching: false) == .keepDraft)
        #expect(VoiceTranscriptDelivery.action(isSending: false, isSearching: true) == .keepDraft)
        #expect(VoiceTranscriptDelivery.action(isSending: true, isSearching: true) == .keepDraft)
    }
}
