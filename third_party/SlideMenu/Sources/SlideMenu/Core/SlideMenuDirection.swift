import SwiftUI

/// The edge from which the menu slides into view.
///
/// Use this type to specify which side of the screen the ``SlideMenu``
/// reveals its menu content from.
///
/// ```swift
/// SlideMenu(direction: .right) {
///     // main content
/// } menu: {
///     // menu content
/// }
/// ```
public enum SlideMenuDirection: Hashable {

    /// The menu slides in from the **left** edge (leading side).
    case left

    /// The menu slides in from the **right** edge (trailing side).
    case right

    /// Sign multiplier used to flip offset and gesture math.
    /// `+1` for left (positive offset moves main content right),
    /// `−1` for right (positive offset moves main content left).
    var sign: CGFloat { self == .left ? 1 : -1 }

    /// The horizontal alignment used to position the menu
    /// inside the ``SlideMenu`` container.
    var alignment: HorizontalAlignment { self == .left ? .leading : .trailing }
}
