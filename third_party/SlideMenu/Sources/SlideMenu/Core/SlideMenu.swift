import SwiftUI

/// A container view that reveals a side menu by sliding the main content aside.
///
/// `SlideMenu` supports both left and right directions, drag gestures,
/// and tap-to-dismiss. Appearance is fully customizable through
/// environment-based view modifiers.
///
/// ```swift
/// SlideMenu(direction: .left) {
///     NavigationStack {
///         Text("Main Content")
///             .toolbar {
///                 ToolbarItem(placement: .topBarLeading) {
///                     SlideMenuButton(systemImage: "sidebar.leading")
///                 }
///             }
///     }
/// } menu: {
///     VStack {
///         Text("Menu Item 1")
///         Text("Menu Item 2")
///     }
/// }
/// .slideMenuWidth(300)
/// .slideMenuBackground(.ultraThinMaterial)
/// .slideMenuAnimation(.bouncy)
/// ```
public struct SlideMenu<Main: View, Menu: View>: View {

    /// The edge from which the menu appears.
    let direction: SlideMenuDirection

    /// The width of the touch zone along the screen edge that
    /// recognizes a swipe to open the menu (in points).
    let edgeZoneWidth: CGFloat

    /// Called whenever the menu opens or closes, including drag and tap.
    let onOpenChanged: (Bool) -> Void

    @ViewBuilder let main: Main
    @ViewBuilder let menu: Menu

    /// Creates a slide menu with the given direction and content.
    ///
    /// - Parameters:
    ///   - direction: The edge the menu slides from. Defaults to ``SlideMenuDirection/left``.
    ///   - edgeZoneWidth: The width in points of the invisible touch zone
    ///     along the screen edge that recognizes a swipe to open the menu.
    ///     Defaults to `30`.
    ///   - main: A view builder that produces the primary content.
    ///     The toggle action is injected into this content's environment
    ///     so that ``SlideMenuButton`` works automatically.
    ///   - menu: A view builder that produces the menu content revealed
    ///     behind the main surface.
    public init(
        direction: SlideMenuDirection = .left,
        edgeZoneWidth: CGFloat = 30,
        onOpenChanged: @escaping (Bool) -> Void = { _ in },
        @ViewBuilder main: () -> Main,
        @ViewBuilder menu: () -> Menu
    ) {
        self.direction = direction
        self.edgeZoneWidth = edgeZoneWidth
        self.onOpenChanged = onOpenChanged
        self.main = main()
        self.menu = menu()
    }

    // MARK: - Environment

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.slideMenuWidth) private var menuWidth
    @Environment(\.slideMenuBackground) private var background
    @Environment(\.slideMenuOverlayColor) private var overlayColor
    @Environment(\.slideMenuOverlayOpacity) private var overlayOpacity
    @Environment(\.slideMenuBorderColor) private var borderColor
    @Environment(\.slideMenuBorderWidth) private var borderWidth
    @Environment(\.slideMenuAnimation) private var animation

    // MARK: - State

    @State private var offsetX: CGFloat = 0
    @State private var isOpen = false
    @State private var isDragging = false
    @State private var dragAxis: Axis?
    @State private var dragStartX: CGFloat = 0

    // MARK: - Computed

    private var cornerRadius: CGFloat {
        (UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .first?.screen ?? UIScreen())
            .displayCornerRadius
    }

    private var resolvedOverlayColor: Color {
        overlayColor ?? (colorScheme == .dark ? .black : .white)
    }

    // MARK: - Body

    public var body: some View {
        let sign = direction.sign
        let clamped = min(max(offsetX, 0), menuWidth)
        let progress = clamped / menuWidth
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        let zAlignment = Alignment(horizontal: direction.alignment, vertical: .center)

        GeometryReader { geo in
            ZStack(alignment: zAlignment) {
                menu
                    .environment(\.slideMenuToggle, toggle)
                    .opacity(progress)
                    .frame(width: menuWidth)
                    .simultaneousGesture(dragGesture(geo: geo))

                main
                    .environment(\.slideMenuToggle, toggle)
                    .background(background)
                    .scaleEffect(1 - progress * 0.04, anchor: .leading)
                    .clipShape(shape)
                    .shadow(color: .black.opacity(progress * 0.15), radius: 12, x: -4 * sign)
                    .overlay(
                        shape
                            .stroke(borderColor.opacity((isDragging || isOpen) ? 0.2 : 0), lineWidth: borderWidth)
                    )
                    .overlay(
                        resolvedOverlayColor
                            .opacity(progress * overlayOpacity)
                            .clipShape(shape)
                            .accessibilityIdentifier("conversationDrawer.dismissalArea")
                            .accessibilityLabel("关闭历史会话")
                            .accessibilityAddTraits(.isButton)
                            .allowsHitTesting(isOpen)
                            .onTapGesture { toggle() }
                            .simultaneousGesture(dragGesture(geo: geo))
                    )
                    .padding(.vertical, progress * 16)
                    .offset(x: clamped * sign)
                    .simultaneousGesture(dragGesture(geo: geo))
            }
        }
        .background(background)
        .ignoresSafeArea()
    }

    private func dragGesture(geo: GeometryProxy) -> some Gesture {
        DragGesture(minimumDistance: 10, coordinateSpace: .global)
            .onChanged { value in updateDrag(value, geo: geo) }
            .onEnded(finishDrag)
    }

    private func updateDrag(_ value: DragGesture.Value, geo: GeometryProxy) {
        if dragAxis == nil {
            dragStartX = value.startLocation.x
            let dx = abs(value.translation.width)
            let dy = abs(value.translation.height)
            guard dx > 5 || dy > 5 else { return }
            guard dx > dy else {
                dragAxis = .vertical
                return
            }
            if !isOpen {
                let inEdge: Bool
                switch direction {
                case .left:
                    inEdge = dragStartX < edgeZoneWidth
                case .right:
                    inEdge = dragStartX > geo.size.width - edgeZoneWidth
                }
                guard inEdge else {
                    dragAxis = .vertical
                    return
                }
            }
            dragAxis = .horizontal
        }
        guard dragAxis == .horizontal else { return }
        isDragging = true
        offsetX = (isOpen ? menuWidth : 0) + value.translation.width * direction.sign
    }

    private func finishDrag(_ value: DragGesture.Value) {
        defer { dragAxis = nil }
        guard isDragging else { return }
        isDragging = false
        let velocity = (value.predictedEndTranslation.width - value.translation.width) * direction.sign
        let shouldOpen = (offsetX + velocity * 0.3) > menuWidth * 0.5
        withAnimation(animation) {
            isOpen = shouldOpen
            offsetX = shouldOpen ? menuWidth : 0
        }
        onOpenChanged(shouldOpen)
    }

    // MARK: - Toggle

    private func toggle() {
        withAnimation(animation) {
            isOpen.toggle()
            offsetX = isOpen ? menuWidth : 0
        }
        onOpenChanged(isOpen)
    }
}
