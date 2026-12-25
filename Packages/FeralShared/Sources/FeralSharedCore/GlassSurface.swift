import SwiftUI

/// 全 App 统一的 Liquid Glass 入口：形状、着色和交互差异都收在这里。
public struct GlassSurface<S: Shape>: ViewModifier {
    let shape: S
    var tint: Color?
    var interactive = false

    public func body(content: Content) -> some View {
        content.glassEffect(glass, in: shape)
    }

    private var glass: Glass {
        var glass = interactive ? Glass.regular.interactive() : .regular
        if let tint {
            glass = glass.tint(tint)
        }
        return glass
    }
}

extension View {
    /// 给视图铺一层系统 Liquid Glass；`interactive` 只给可点击的按钮用。
    public func glassSurface<S: Shape>(
        in shape: S,
        tint: Color? = nil,
        interactive: Bool = false
    ) -> some View {
        modifier(GlassSurface(shape: shape, tint: tint, interactive: interactive))
    }
}
