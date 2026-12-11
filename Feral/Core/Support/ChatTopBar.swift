import SwiftUI

/// 本地聊天和远程会话共用的顶部栏容器：统一左右 16pt、上下 4pt。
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

/// 聊天页顶栏：返回、中间槽和尾部槽。本地聊天与远程会话共用同一套间距。
struct ChatHeader<Center: View, Trailing: View>: View {
    let onBack: () -> Void
    var backAccessibilityID = "chat.back"

    @ViewBuilder let center: () -> Center
    @ViewBuilder let trailing: () -> Trailing

    init(
        onBack: @escaping () -> Void,
        backAccessibilityID: String = "chat.back",
        @ViewBuilder center: @escaping () -> Center,
        @ViewBuilder trailing: @escaping () -> Trailing
    ) {
        self.onBack = onBack
        self.backAccessibilityID = backAccessibilityID
        self.center = center
        self.trailing = trailing
    }

    var body: some View {
        ChatTopBar {
            ChatBackButton(action: onBack)
                .accessibilityIdentifier(backAccessibilityID)
            center()
            Spacer(minLength: 8)
            trailing()
        }
    }
}

/// 顶栏返回按钮：图标、点击区和无障碍标签只在这里定义一次。
struct ChatBackButton: View {
    let action: () -> Void

    var body: some View {
        GlassCircleButton(systemImage: "chevron.left", label: "返回", action: action)
    }
}
