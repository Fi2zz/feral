import Foundation
import MarkdownUI
import SwiftUI

/// 聊天滚动容器：贴底跟随、回到底部、键盘避让与 Markdown 环境都在这里。
/// 内容与消息类型无关，本地聊天和远程会话共用。
struct ChatScrollSurface<Content: View, Signal: Equatable>: View {
    let signal: Signal
    let resetID: AnyHashable
    @Binding var scroll: ChatScrollModel
    var dismissesKeyboardOnScroll = true
    var bottomAnchorInset: CGFloat = 1
    @ViewBuilder let content: (CGFloat) -> Content

    @State private var scheduler = ScrollRequestScheduler()
    @State private var metrics = ScrollMetrics()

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
                .onScrollPhaseChange { _, phase, _ in
                    updateInteraction(phase)
                }
                // `onScrollPhaseChange` 在部分手势组合下不一定补发 .idle。
                // 再挂一个同时识别的手势，松手时用最新几何补一次收尾判定。
                .simultaneousGesture(
                    DragGesture(minimumDistance: 1)
                        .onChanged { _ in
                            scroll.beginUserInteraction(
                                contentOffsetY: metrics.contentOffsetY
                            )
                        }
                        .onEnded { _ in
                            updateInteraction(.idle)
                        }
                )
                .onScrollGeometryChange(for: ScrollGeometry.self) { geometry in
                    geometry
                } action: { old, new in
                    metrics.contentOffsetY = new.contentOffset.y
                    metrics.distanceToBottom = distanceToBottom(new)

                    // 键盘、输入框展开、横幅出现会改可视区；首屏加载和流式内容会改内容高度。
                    // 两者都只负责“请求滚动”，用户是否接管由状态机在执行时判断。
                    guard old.containerSize.height != new.containerSize.height
                            || old.contentSize.height != new.contentSize.height else {
                        return
                    }
                    scheduleScroll(proxy)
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
                    scheduler.cancel()
                    scheduleScroll(proxy, force: true)
                }
                .onChange(of: resetID) { _, _ in
                    scroll.reset()
                    scheduler.cancel()
                    scheduleScroll(proxy, force: true)
                }
                .onChange(of: signal) { _, _ in
                    scheduleScroll(proxy)
                }
                // ConversationKit 的 Push and Pin：新用户消息出现时钉在顶部。
                .onChange(of: scroll.pinnedID) { _, pinnedID in
                    guard pinnedID != nil else { return }
                    scheduler.cancel()
                    scheduleScroll(proxy, force: true)
                }
                // 发送后强制跟随：用独立代际触发，避免和 signal 的 onChange 抢顺序。
                .onChange(of: scroll.followGeneration) { _, _ in
                    scheduler.cancel()
                    scheduleScroll(proxy, force: true)
                }
            }
        }
    }

    private func updateInteraction(_ phase: ScrollPhase) {
        switch phase {
        case .tracking, .interacting:
            scroll.beginUserInteraction(contentOffsetY: metrics.contentOffsetY)
        case .idle:
            scroll.endUserInteraction(
                distanceToBottom: metrics.distanceToBottom,
                contentOffsetY: metrics.contentOffsetY
            )
        default:
            // .decelerating 仍算用户操作；.animating 是程序滚动，不改变跟随状态。
            break
        }
    }

    private func distanceToBottom(_ geometry: ScrollGeometry) -> CGFloat {
        max(0, geometry.contentSize.height - geometry.visibleRect.maxY)
    }

    /// 所有滚动请求都走这里：同一轮只保留最后一次，执行前再检查用户是否已经接管。
    /// 「钉住顶部」的语义来自 fork 的 ConversationKit，见 `Packages/ConversationKit/FORK.md`。
    private func scheduleScroll(
        _ proxy: ScrollViewProxy,
        force: Bool = false,
        animated: Bool = false
    ) {
        scheduler.schedule {
            // 用户已经接管手势时，任何排队的自动滚动都作废。
            guard !scroll.isUserInteracting else { return }

            if let pinnedID = scroll.pinnedID {
                var transaction = Transaction()
                transaction.disablesAnimations = true
                withTransaction(transaction) {
                    proxy.scrollTo(pinnedID, anchor: .top)
                }
                return
            }

            guard force || scroll.shouldFollowContentGrowth() else { return }
            var transaction = Transaction()
            transaction.disablesAnimations = !animated
            withTransaction(transaction) {
                proxy.scrollTo(bottomAnchor, anchor: .bottom)
            }
        }
    }

    @ViewBuilder
    private func jumpToBottomButton(_ proxy: ScrollViewProxy) -> some View {
        if scroll.showsJumpToBottom {
            Button {
                scroll.reset()
                scheduler.cancel()
                scheduleScroll(proxy, force: true, animated: true)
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

/// 最新滚动几何。放在引用类型里，避免每帧滚动都触发 SwiftUI 重绘。
private final class ScrollMetrics {
    var contentOffsetY: CGFloat = 0
    var distanceToBottom: CGFloat = 0
}

/// 合并同一轮里的多次贴底请求。滚动状态本身不参与 SwiftUI diff，
/// 避免流式期间每来一个增量就重建滚动视图。
private final class ScrollRequestScheduler {
    private var work: DispatchWorkItem?

    func schedule(_ action: @escaping () -> Void) {
        work?.cancel()
        let item = DispatchWorkItem(block: action)
        work = item
        DispatchQueue.main.async(execute: item)
    }

    func cancel() {
        work?.cancel()
        work = nil
    }
}
