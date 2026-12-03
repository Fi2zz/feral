import SwiftUI

// MARK: - Environment Keys

struct SlideMenuWidthKey: EnvironmentKey {
    static let defaultValue: CGFloat = 290
}

struct SlideMenuBackgroundKey: EnvironmentKey {
    static let defaultValue: AnyShapeStyle = AnyShapeStyle(.background)
}

struct SlideMenuOverlayColorKey: EnvironmentKey {
    static let defaultValue: Color? = nil
}

struct SlideMenuOverlayOpacityKey: EnvironmentKey {
    static let defaultValue: CGFloat = 0.6
}

struct SlideMenuBorderColorKey: EnvironmentKey {
    static let defaultValue: Color = .primary
}

struct SlideMenuBorderWidthKey: EnvironmentKey {
    static let defaultValue: CGFloat = 1
}

struct SlideMenuAnimationKey: EnvironmentKey {
    static let defaultValue: Animation = .spring(response: 0.35, dampingFraction: 0.85)
}

struct SlideMenuToggleKey: EnvironmentKey {
    nonisolated(unsafe) static let defaultValue: @MainActor @Sendable () -> Void = {}
}


// MARK: - Environment Values

extension EnvironmentValues {

    /// The width of the menu panel in points.
    ///
    /// Defaults to `290`.
    public var slideMenuWidth: CGFloat {
        get { self[SlideMenuWidthKey.self] }
        set { self[SlideMenuWidthKey.self] = newValue }
    }

    /// The background style applied to both the menu and the main content panels.
    ///
    /// Accepts any `ShapeStyle` wrapped in `AnyShapeStyle`.
    /// Defaults to the system `.background`.
    public var slideMenuBackground: AnyShapeStyle {
        get { self[SlideMenuBackgroundKey.self] }
        set { self[SlideMenuBackgroundKey.self] = newValue }
    }

    /// An optional color used for the dimming overlay drawn on top
    /// of the main content while the menu is open.
    ///
    /// When `nil` (the default), the overlay color is resolved automatically
    /// based on the current `colorScheme` — black in dark mode, white in light mode.
    public var slideMenuOverlayColor: Color? {
        get { self[SlideMenuOverlayColorKey.self] }
        set { self[SlideMenuOverlayColorKey.self] = newValue }
    }

    /// The maximum opacity the dimming overlay reaches when the menu
    /// is fully open.
    ///
    /// Ranges from `0` (fully transparent) to `1` (fully opaque).
    /// Defaults to `0.6`.
    public var slideMenuOverlayOpacity: CGFloat {
        get { self[SlideMenuOverlayOpacityKey.self] }
        set { self[SlideMenuOverlayOpacityKey.self] = newValue }
    }

    /// The color of the thin border stroke drawn around the main content
    /// while the menu is open or being dragged.
    ///
    /// Defaults to `.primary`.
    public var slideMenuBorderColor: Color {
        get { self[SlideMenuBorderColorKey.self] }
        set { self[SlideMenuBorderColorKey.self] = newValue }
    }

    /// The line width of the border stroke drawn around the main content.
    ///
    /// Defaults to `1`.
    public var slideMenuBorderWidth: CGFloat {
        get { self[SlideMenuBorderWidthKey.self] }
        set { self[SlideMenuBorderWidthKey.self] = newValue }
    }

    /// The animation used when the menu opens or closes.
    ///
    /// Defaults to `.spring(response: 0.35, dampingFraction: 0.85)`.
    public var slideMenuAnimation: Animation {
        get { self[SlideMenuAnimationKey.self] }
        set { self[SlideMenuAnimationKey.self] = newValue }
    }

    /// A closure that toggles the menu open or closed.
    ///
    /// Injected automatically by ``SlideMenu`` into its `main` content,
    /// allowing any descendant view (e.g. ``SlideMenuButton``) to trigger
    /// the menu without needing a binding.
    public var slideMenuToggle: @MainActor @Sendable () -> Void {
        get { self[SlideMenuToggleKey.self] }
        set { self[SlideMenuToggleKey.self] = newValue }
    }

}
