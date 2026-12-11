import AlertToast
import SwiftUI

/// 聊天页的外壳：背景、顶部/底部安全区、隐藏导航栏、右滑返回和 toast。
/// 内容、顶栏和底栏都由调用方注入，本地聊天与远程会话共用这一层。
struct ChatSurface<Header: View, Content: View, Bottom: View>: View {
    let toast: ChatToastModel
    var background: Color = FeralTheme.chatBackground

    @ViewBuilder let header: () -> Header
    @ViewBuilder let content: () -> Content
    @ViewBuilder let bottom: () -> Bottom

    init(
        toast: ChatToastModel,
        background: Color = FeralTheme.chatBackground,
        @ViewBuilder header: @escaping () -> Header,
        @ViewBuilder content: @escaping () -> Content,
        @ViewBuilder bottom: @escaping () -> Bottom
    ) {
        self.toast = toast
        self.background = background
        self.header = header
        self.content = content
        self.bottom = bottom
    }

    var body: some View {
        content()
            .background(background)
            .safeAreaInset(edge: .top, spacing: 0) { header() }
            .safeAreaInset(edge: .bottom, spacing: 0) { bottom() }
            .toolbar(.hidden, for: .navigationBar)
            .enablesInteractivePopGesture()
            .toast(isPresenting: toastBinding, duration: 2) {
                AlertToast(
                    displayMode: .alert,
                    type: .regular,
                    title: toast.message ?? ""
                )
            }
    }

    private var toastBinding: Binding<Bool> {
        Binding(
            get: { toast.isPresenting },
            set: { toast.isPresenting = $0 }
        )
    }
}
