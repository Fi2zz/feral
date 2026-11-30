import SwiftUI

/// 输入为空时的麦克风：按住开始录、上滑取消、松手结束。
/// 录音期间这个视图不能被换掉，否则手指下的手势会丢；视觉只改颜色，不改结构。
struct VoiceHoldButton: View {
    let isActive: Bool
    let onPress: () -> Void
    let onDrag: (CGFloat) -> Void
    let onRelease: () -> Void

    private static let size: CGFloat = 38

    @State private var pressed = false

    var body: some View {
        Image(systemName: "mic")
            .font(.system(size: 17, weight: .medium))
            .foregroundStyle(highlighted ? Color.white : Color.secondary)
            .frame(width: Self.size, height: Self.size)
            .background {
                Circle().fill(highlighted ? Color.red : Color.clear)
            }
            .overlay {
                Circle().strokeBorder(
                    highlighted ? Color.red : Color.secondary.opacity(0.35),
                    lineWidth: 1.5
                )
            }
            .contentShape(Circle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        if !pressed {
                            pressed = true
                            onPress()
                        }
                        onDrag(value.translation.height)
                    }
                    .onEnded { _ in
                        pressed = false
                        onRelease()
                    }
            )
            .accessibilityLabel("按住说话")
            .accessibilityAddTraits(.isButton)
    }

    private var highlighted: Bool { pressed || isActive }
}
