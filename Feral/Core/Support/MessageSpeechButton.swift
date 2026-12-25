import FeralSharedVoice
import FeralSharedCore
import SwiftUI

/// 回答下方的喇叭：点一下朗读整条正文，再点停止。聊天流和远程电脑流共用。
///
/// 生成中的流式行不挂这个按钮；纯代码 / 纯图片消息没有可读文字，
/// 按钮保留但置灰，避免行高跳动。只留图标、不带底色，含义交给无障碍标签；
/// 播报中换成会动的声波，点一下仍然停止。
struct MessageSpeechButton: View {
    @ObservedObject var speaker: TtsSpeaker
    let item: TtsSpeechItem

    var body: some View {
        Button {
            speaker.toggle(item)
        } label: {
            MessageActionIcon(
                systemName: isSpeaking ? "waveform" : "speaker.wave.2",
                isAnimating: isSpeaking
            )
            .padding(8)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .disabled(!canSpeak)
        .opacity(canSpeak ? 1 : 0.4)
        .accessibilityIdentifier("message.speech.\(item.id)")
        .accessibilityLabel(isSpeaking ? "停止播报" : "朗读")
    }

    private var isSpeaking: Bool {
        speaker.speakingMessageID == item.id
    }

    private var canSpeak: Bool {
        TtsSpeechText.hasSpeakableContent(item.text)
    }
}
