import SwiftUI

/// 输入为空时的麦克风：按住开始录、上滑取消、松手结束。
/// 录音期间这个视图不能被换掉，否则手指下的手势会丢；视觉只改颜色，不改结构。
struct VoiceHoldButton: View {
    let isActive: Bool
    let onPress: () -> Void
    let onDrag: (CGFloat) -> Void
    let onRelease: () -> Void

    private static let size: CGFloat = 38

    var body: some View {
        Image(systemName: "waveform")
            .font(.system(size: 17, weight: .medium))
            .foregroundStyle(isActive ? Color.white : Color.primary)
            .frame(width: Self.size, height: Self.size)
            .background {
                Circle().fill(isActive ? Color.red : Color.clear)
            }
            .overlay {
                Circle().strokeBorder(
                    isActive ? Color.red : Color.primary.opacity(0.75),
                    lineWidth: 1.5
                )
            }
            .modifier(
                HoldToTalkModifier(
                    onPress: onPress,
                    onDrag: onDrag,
                    onRelease: onRelease
                )
            )
            .accessibilityLabel("按住说话")
            .accessibilityAddTraits(.isButton)
    }
}
