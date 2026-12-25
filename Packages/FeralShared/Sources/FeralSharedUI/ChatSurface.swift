import FeralSharedCore
import SwiftUI

/// 聊天详情的外壳：背景、底部安全区、系统导航栏和 toast。
/// 内容与底栏由调用方注入，本地聊天与远程会话共用这一层。
public struct ChatSurface<Content: View, Bottom: View>: View {
    let toast: ChatToastModel
    var background: Color = FeralTheme.chatBackground

    @ViewBuilder let content: () -> Content
    @ViewBuilder let bottom: () -> Bottom

    public init(
        toast: ChatToastModel,
        background: Color = FeralTheme.chatBackground,
        @ViewBuilder content: @escaping () -> Content,
        @ViewBuilder bottom: @escaping () -> Bottom
    ) {
        self.toast = toast
        self.background = background
        self.content = content
        self.bottom = bottom
    }

    public var body: some View {
        content()
            .background(background)
            .safeAreaInset(edge: .bottom, spacing: 0) { bottom() }
            .toolbar(.visible, for: .navigationBar)
            // 导航栏只保留浮动按钮：不要 bar 底色，也不要滚动时的顶部边缘模糊。
            .toolbarBackgroundVisibility(.hidden, for: .navigationBar)
            .scrollEdgeEffectHidden(true, for: .top)
            .chatToast(toast)
    }
}
