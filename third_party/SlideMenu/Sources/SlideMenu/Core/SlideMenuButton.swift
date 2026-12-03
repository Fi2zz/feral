import SwiftUI

/// A button that toggles the enclosing ``SlideMenu`` open or closed.
///
/// Place this view anywhere inside the `main` content of a ``SlideMenu``.
/// It reads the toggle action from the environment automatically — no
/// bindings or callbacks required.
///
/// ```swift
/// // Using an SF Symbol
/// SlideMenuButton(systemImage: "sidebar.leading")
///
/// // Using a custom label
/// SlideMenuButton {
///     Label("Menu", systemImage: "line.3.horizontal")
/// }
/// ```
public struct SlideMenuButton<Label: View>: View {
    @Environment(\.slideMenuToggle) private var toggle

    /// The content displayed inside the button.
    @ViewBuilder public let label: Label

    /// Creates a slide-menu button with a custom label view.
    ///
    /// - Parameter label: A view builder that produces the button's
    ///   visual content.
    public init(@ViewBuilder label: () -> Label) {
        self.label = label()
    }

    public var body: some View {
        Button(action: toggle) { label }
    }
}

extension SlideMenuButton where Label == Image {

    /// Creates a slide-menu button displaying an SF Symbol.
    ///
    /// - Parameter systemImage: The name of the system symbol image
    ///   (e.g. `"sidebar.leading"`).
    public init(systemImage: String) {
        self.label = Image(systemName: systemImage)
    }
}
