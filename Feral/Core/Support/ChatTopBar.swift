import SwiftUI

/// 根页顶部栏容器：统一左右 16pt、上下 4pt。
struct ChatTopBar<Content: View>: View {
    @ViewBuilder let content: () -> Content

    init(@ViewBuilder content: @escaping () -> Content) {
        self.content = content
    }

    var body: some View {
        HStack(spacing: 10) {
            content()
        }
        .padding(.horizontal, 16)
        .padding(.vertical, ChatTopBarMetrics.verticalPadding)
    }
}

/// 根页顶栏的高度。顶栏画在导航栈外，列表要自己让出这一段，
/// 否则滚动到顶部时分组标题会被玻璃按钮盖住。
enum ChatTopBarMetrics {
    static let verticalPadding: CGFloat = 4
    static let height: CGFloat = 44 + verticalPadding * 2
}

/// 顶部栏的玻璃圆按钮：18pt medium、44pt 点击区。
struct GlassCircleButton: View {
    let systemImage: String
    let label: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 18, weight: .medium))
                .frame(width: 44, height: 44)
                .contentShape(Circle())
                .glassSurface(in: Circle(), interactive: true)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }
}
