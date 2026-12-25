import Testing
import FeralSharedVoice

@MainActor
struct SharedVoicePublicInitTests {
    @Test("VoiceInputController 零参数 public init 正常构造")
    func voiceControllerDefaultInit() {
        let controller = VoiceInputController()
        #expect(controller.phase == .idle)
    }

    @Test("TtsSpeaker 零参数 public init 正常构造")
    func ttsSpeakerDefaultInit() {
        let speaker = TtsSpeaker()
        #expect(speaker.phase == .idle)
    }
}
