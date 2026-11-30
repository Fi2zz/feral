import SwiftUI

/// 按住说话时从底部升起的整块面板：蓝色渐变、白色文案与波形。
/// 它只负责显示，不拦截触摸——手指仍按在下面的输入框占位区上。
struct VoiceRecordingPanel: View {
    let phase: VoiceInputController.Phase
    let elapsed: TimeInterval
    let cancelArmed: Bool
    let autoStopped: Bool
    let recognizedText: String

    private let blue = Color(red: 0.16, green: 0.42, blue: 0.98)

    var body: some View {
        VStack(spacing: 10) {
            Spacer(minLength: 60)

            if recognizedText.isEmpty {
                Text(caption)
                    .font(.headline)
                    .foregroundStyle(.white)

                Text(VoiceRecordingRules.clock(elapsed))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.white.opacity(0.75))
            } else {
                Label("已识别", systemImage: "checkmark.circle.fill")
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.8))

                Text(recognizedText)
                    .font(.headline)
                    .multilineTextAlignment(.center)
                    .lineLimit(4)
                    .foregroundStyle(.white)
                    .padding(.horizontal, 28)
            }

            Spacer(minLength: 20)

            waveform
                .frame(height: 32)
                .padding(.horizontal, 32)

            Spacer().frame(height: 56)
        }
        .frame(maxWidth: .infinity)
        .frame(height: 320)
        .background { gradient }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private var caption: String {
        if phase == .transcribing {
            return autoStopped ? "已达 2 分钟，正在识别…" : "正在识别…"
        }
        return cancelArmed ? "松开取消" : "松手发送，上滑取消"
    }

    private var gradient: some View {
        LinearGradient(
            stops: [
                .init(color: .clear, location: 0),
                .init(color: blue.opacity(0.35), location: 0.34),
                .init(color: blue.opacity(0.92), location: 1),
            ],
            startPoint: .top,
            endPoint: .bottom
        )
    }

    private var waveform: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { context in
            let time = context.date.timeIntervalSinceReferenceDate
            HStack(spacing: 4) {
                ForEach(0..<48, id: \.self) { index in
                    Capsule()
                        .fill(tint.opacity(0.9))
                        .frame(width: 2, height: barHeight(index, time))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var tint: Color {
        cancelArmed ? Color(red: 1, green: 0.45, blue: 0.45) : .white
    }

    private func barHeight(_ index: Int, _ time: TimeInterval) -> CGFloat {
        let wave = sin(time * 3.2 + Double(index) * 0.55)
        return 4 + CGFloat(14 * (0.5 + 0.5 * wave))
    }
}
