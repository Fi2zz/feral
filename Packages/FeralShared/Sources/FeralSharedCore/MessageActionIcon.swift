import SwiftUI

/// 回答下方小按钮的统一图标槽。
///
/// `doc.on.doc`、`speaker.wave.2`、`waveform` 在同一个字号下固有比例不同
/// （12pt 时高度分别是 17 / 13 / 15），直接并排会看起来一大一小。这里先把
/// 所有图标按同一高度等比缩放，再放进同一个宽度的槽里，行内不会左右跳。
public struct MessageActionIcon: View {
    public let systemName: String
    /// 播报中的声波才需要 variableColor；其余图标传 false。
    public var isAnimating = false

    private let height: CGFloat = 15
    /// 槽宽按最宽的 `speaker.wave.2`（15 高时约 20.8 宽）留。
    private let slotWidth: CGFloat = 21

    public init(systemName: String, isAnimating: Bool = false) {
        self.systemName = systemName
        self.isAnimating = isAnimating
    }

    public var body: some View {
        Image(systemName: systemName)
            .resizable()
            .scaledToFit()
            .frame(height: height)
            .frame(width: slotWidth)
            // 播报中用主题蓝，和输入框主按钮同色；其余状态保持次级灰。
            .foregroundStyle(isAnimating ? Color.accentColor : Color.secondary)
            .symbolEffect(.variableColor.iterative, isActive: isAnimating)
            .contentTransition(.symbolEffect(.replace))
    }
}
