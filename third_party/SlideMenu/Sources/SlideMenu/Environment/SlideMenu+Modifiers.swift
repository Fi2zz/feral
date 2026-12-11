import SwiftUI

extension View {

    /// Sets the width of the ``SlideMenu`` panel.
    ///
    /// - Parameter width: The width in points. Defaults to `290` when
    ///   this modifier is not applied.
    /// - Returns: A view with the updated menu width.
    public func slideMenuWidth(_ width: CGFloat) -> some View {
        environment(\.slideMenuWidth, width)
    }

    /// Sets the background style for the ``SlideMenu`` panels.
    ///
    /// Both the menu and the main content surfaces use this style.
    ///
    /// - Parameter style: Any `ShapeStyle` — for example a solid `Color`,
    ///   a `Material`, or a custom gradient.
    /// - Returns: A view with the updated background.
    public func slideMenuBackground(_ style: some ShapeStyle) -> some View {
        environment(\.slideMenuBackground, AnyShapeStyle(style))
    }

    /// Overrides the color of the dimming overlay shown on top of the
    /// main content while the menu is open.
    ///
    /// By default the overlay resolves to black in dark mode and white
    /// in light mode. Use this modifier to force a specific color.
    ///
    /// - Parameter color: The overlay tint color.
    /// - Returns: A view with the updated overlay color.
    public func slideMenuOverlayColor(_ color: Color) -> some View {
        environment(\.slideMenuOverlayColor, color)
    }

    /// Sets the maximum opacity the dimming overlay reaches when the
    /// menu is fully open.
    ///
    /// - Parameter opacity: A value between `0` (transparent) and `1`
    ///   (opaque). Defaults to `0.6`.
    /// - Returns: A view with the updated overlay opacity.
    public func slideMenuOverlayOpacity(_ opacity: CGFloat) -> some View {
        environment(\.slideMenuOverlayOpacity, opacity)
    }

    /// Sets the color of the border stroke drawn around the main content
    /// while the menu is open or being dragged.
    ///
    /// - Parameter color: The border color. Defaults to `.primary`.
    /// - Returns: A view with the updated border color.
    public func slideMenuBorderColor(_ color: Color) -> some View {
        environment(\.slideMenuBorderColor, color)
    }

    /// Sets the line width of the border stroke drawn around the main
    /// content while the menu is visible.
    ///
    /// - Parameter width: The stroke width in points. Defaults to `1`.
    /// - Returns: A view with the updated border width.
    public func slideMenuBorderWidth(_ width: CGFloat) -> some View {
        environment(\.slideMenuBorderWidth, width)
    }

    /// Sets the animation used when the ``SlideMenu`` opens or closes.
    ///
    /// - Parameter animation: The animation to use. Defaults to
    ///   `.spring(response: 0.35, dampingFraction: 0.85)`.
    /// - Returns: A view with the updated animation.
    public func slideMenuAnimation(_ animation: Animation) -> some View {
        environment(\.slideMenuAnimation, animation)
    }
}
