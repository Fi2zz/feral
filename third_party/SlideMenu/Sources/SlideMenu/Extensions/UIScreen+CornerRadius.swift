import UIKit

extension UIScreen {

    /// The physical corner radius of the device display, in points.
    ///
    /// Falls back to `0` on devices or simulators that do not report
    /// a display corner radius.
    var displayCornerRadius: CGFloat {
        guard let cornerRadius = self.value(forKey: "_displayCornerRadius") as? CGFloat else {
            return 0
        }
        return cornerRadius
    }
}
