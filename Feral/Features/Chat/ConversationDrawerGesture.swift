import CoreGraphics

enum ConversationDrawerGesture {
    private static let completionRatio = 0.35

    static func panelOffset(presented: Bool, translation: CGFloat, width: CGFloat) -> CGFloat {
        let restingOffset = presented ? CGFloat(0) : -width
        return min(0, max(-width, restingOffset + translation))
    }

    static func contentOffset(panelOffset: CGFloat, width: CGFloat) -> CGFloat {
        width + panelOffset
    }

    static func contentScale(contentOffset: CGFloat, width: CGFloat) -> CGFloat {
        guard width > 0 else { return 1 }
        let progress = min(1, max(0, contentOffset / width))
        return 1 - progress * 0.04
    }

    static func presentedAfterDrag(
        presented: Bool,
        translation: CGSize,
        predictedTranslation: CGSize,
        width: CGFloat
    ) -> Bool {
        guard width > 0, horizontalIntent(translation) else { return presented }
        let threshold = width * completionRatio
        if presented {
            return predictedTranslation.width > -threshold
        }
        return predictedTranslation.width > threshold
    }

    static func horizontalIntent(_ translation: CGSize) -> Bool {
        abs(translation.width) > abs(translation.height)
    }
}
