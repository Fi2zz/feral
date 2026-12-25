@testable import FeralSharedVoice
import Testing
import DeepSeekTools
@testable import Feral

@Suite("DeepSeek 语音错误文案")
struct DeepSeekVoiceErrorTextTests {
    @Test("ASR 401 说 Key 无效，不重复状态码")
    func asrUnauthorized() {
        let error = DeepSeekToolsError(
            feature: .asr, kind: .http, status: 401, code: nil, message: "invalid key"
        )
        let text = DeepSeekVoiceErrorText.message(for: error)
        #expect(text.contains("Key 无效"))
        #expect(text.contains("401") == false)
    }

    @Test("TTS 内容审核说未通过审核")
    func ttsContentFilter() {
        let error = DeepSeekToolsError(
            feature: .tts, kind: .server, status: nil, code: "content_filter", message: ""
        )
        #expect(DeepSeekVoiceErrorText.message(for: error).contains("未通过审核"))
    }

    @Test("服务端原文附在括号里，但绝不带 Key")
    func serverMessage() {
        let error = DeepSeekToolsError(
            feature: .asr, kind: .http, status: 503, code: nil, message: "busy"
        )
        let text = DeepSeekVoiceErrorText.message(for: error)
        #expect(text.contains("服务繁忙"))
        #expect(text.contains("busy"))
        #expect(text.contains("sk-") == false)
    }
}
