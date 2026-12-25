import FeralSharedVoice
import SwiftUI

/// 聊天页底部容器：语音提示条 + 页面横幅 + 输入区。
/// 横幅内容和输入区由调用方注入，本地聊天与远程会话共用间距和提示条。
public struct ChatBottomBar<Banners: View, Composer: View>: View {
    var notice: TtsNotice?
    var onDismissNotice: () -> Void = {}
    var onNoticeSettings: (() -> Void)? = nil
    var spacing: CGFloat = 6

    @ViewBuilder let banners: () -> Banners
    @ViewBuilder let composer: () -> Composer

    public init(
        notice: TtsNotice? = nil,
        onDismissNotice: @escaping () -> Void = {},
        onNoticeSettings: (() -> Void)? = nil,
        spacing: CGFloat = 6,
        @ViewBuilder banners: @escaping () -> Banners,
        @ViewBuilder composer: @escaping () -> Composer
    ) {
        self.notice = notice
        self.onDismissNotice = onDismissNotice
        self.onNoticeSettings = onNoticeSettings
        self.spacing = spacing
        self.banners = banners
        self.composer = composer
    }

    public var body: some View {
        VStack(spacing: spacing) {
            if let notice {
                TtsNoticeBar(
                    notice: notice,
                    onOpenSettings: onNoticeSettings,
                    onDismiss: onDismissNotice
                )
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }

            banners()
            composer()
        }
        .animation(.easeOut(duration: 0.18), value: notice)
    }
}
