import MarkdownUI
import SwiftUI
import UIKit

/// 聊天滚动容器：贴底跟随、回到底部、键盘避让与 Markdown 环境都在这里。
/// 内容与消息类型无关，本地聊天和远程会话共用。
struct ChatScrollSurface<Content: View, Signal: Equatable>: View {
    let signal: Signal
    let resetID: AnyHashable
    @Binding var scroll: ChatScrollModel
    var dismissesKeyboardOnScroll = true
    var bottomAnchorInset: CGFloat = 1
    @ViewBuilder let content: (CGFloat) -> Content

    @State private var userIsScrolling = false

    private let bottomAnchor = "chat-scroll-bottom"

    var body: some View {
        GeometryReader { outer in
            ScrollViewReader { proxy in
                ScrollView {
                    content(outer.size.width)
                    Color.clear
                        .frame(height: bottomAnchorInset)
                        .id(bottomAnchor)
                }
                .scrollDismissesKeyboard(dismissesKeyboardOnScroll ? .interactively : .never)
                .modifier(UserScrollPhaseObserver { scrolling in
                    userIsScrolling = scrolling
                })
                .modifier(ScrollDistanceObserver { distance in
                    scroll.update(
                        distanceToBottom: distance,
                        fromUser: userIsScrolling
                    )
                })
                .onReceive(NotificationCenter.default.publisher(
                    for: UIResponder.keyboardWillShowNotification
                )) { _ in
                    guard scroll.isFollowing else { return }
                    // 等键盘把安全区撑开、布局完成后再贴底。
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                        scrollToBottom(proxy, animated: false)
                    }
                }
                .markdownImageProvider(TapToLoadImageProvider())
                .markdownInlineImageProvider(PlaceholderInlineImageProvider())
                .markdownSoftBreakMode(.lineBreak)
                .textSelection(.enabled)
                .environment(\.openURL, OpenURLAction { url in
                    guard let scheme = url.scheme?.lowercased(),
                          scheme == "http" || scheme == "https" else {
                        return .discarded
                    }
                    return .systemAction
                })
                .overlay(alignment: .bottomTrailing) {
                    jumpToBottomButton(proxy)
                }
                .onAppear {
                    scroll.reset()
                    settleToBottom(proxy)
                }
                .onChange(of: resetID) { _, _ in
                    scroll.reset()
                    settleToBottom(proxy)
                }
                .onChange(of: signal) { _, _ in
                    scrollIfFollowing(proxy)
                }
                // 发送后强制跟随：用独立代际触发，避免和 signal 的 onChange 抢顺序。
                .onChange(of: scroll.followGeneration) { _, _ in
                    scrollToBottom(proxy, animated: false)
                }
            }
        }
    }

    private func scrollIfFollowing(_ proxy: ScrollViewProxy) {
        guard scroll.contentGrew() else { return }
        scrollToBottom(proxy, animated: false)
    }

    /// 打开长会话时滚到底部。`LazyVStack` 里的底部锚点要等布局才存在，
    /// 所以补两次延迟滚动；短会话内容不够一屏时 `scrollTo` 是空操作，保持顶对齐。
    private func settleToBottom(_ proxy: ScrollViewProxy) {
        scrollToBottom(proxy, animated: false)
        for delay in [0.12, 0.35] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                scrollToBottom(proxy, animated: false)
            }
        }
    }

    private func scrollToBottom(_ proxy: ScrollViewProxy, animated: Bool) {
        DispatchQueue.main.async {
            if animated {
                withAnimation(.easeOut(duration: 0.25)) {
                    proxy.scrollTo(bottomAnchor, anchor: .bottom)
                }
            } else {
                var transaction = Transaction()
                transaction.disablesAnimations = true
                withTransaction(transaction) {
                    proxy.scrollTo(bottomAnchor, anchor: .bottom)
                }
            }
        }
    }

    @ViewBuilder
    private func jumpToBottomButton(_ proxy: ScrollViewProxy) -> some View {
        if scroll.showsJumpToBottom {
            Button {
                scroll.reset()
                scrollToBottom(proxy, animated: true)
            } label: {
                Image(systemName: "chevron.down")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 40, height: 40)
                    .background(.regularMaterial, in: .circle)
                    .overlay {
                        Circle().strokeBorder(Color.secondary.opacity(0.15))
                    }
                    .shadow(color: .black.opacity(0.08), radius: 8, y: 2)
            }
            .buttonStyle(.plain)
            .padding(.trailing, 16)
            .padding(.bottom, 12)
            .accessibilityLabel("回到底部")
            .transition(.opacity)
        }
    }
}

/// 区分「用户滚动」和「布局变化」：只有前者能关闭贴底。
struct UserScrollPhaseObserver: ViewModifier {
    let onChange: (Bool) -> Void

    func body(content: Content) -> some View {
        content.onScrollPhaseChange { _, phase in
            let active = phase == .tracking || phase == .interacting || phase == .decelerating
            onChange(active)
        }
    }
}

struct ScrollDistanceObserver: ViewModifier {
    let onChange: (CGFloat) -> Void

    func body(content: Content) -> some View {
        content.onScrollGeometryChange(for: CGFloat.self) { geometry in
            max(0, geometry.contentSize.height - geometry.visibleRect.maxY)
        } action: { _, distance in
            onChange(distance)
        }
    }
}
