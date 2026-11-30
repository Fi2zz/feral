import SwiftUI

/// 把「按住说话」的手势抽出来，麦克风按钮和输入框空白区共用。
///
/// `delay` 用来区分「轻点」和「按住」：输入框需要 250ms 延迟，轻点仍然聚焦打字；
/// 麦克风按钮延迟为 0，按下去立刻开始录。
struct HoldToTalkModifier: ViewModifier {
    var delay: Duration = .zero
    var enabled: Bool = true
    var onTouchDown: () -> Void = {}
    var onTouchUp: () -> Void = {}
    let onPress: () -> Void
    let onDrag: (CGFloat) -> Void
    let onRelease: () -> Void
    var onTap: () -> Void = {}

    @State private var starting = false
    @State private var holding = false
    @State private var startTask: Task<Void, Never>?

    func body(content: Content) -> some View {
        content
            .contentShape(Rectangle())
            .simultaneousGesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        guard enabled else { return }
                        if !starting && !holding {
                            starting = true
                            onTouchDown()
                            startTask = Task { @MainActor in
                                try? await Task.sleep(for: delay)
                                guard !Task.isCancelled else { return }
                                holding = true
                                onPress()
                            }
                        }
                        if holding {
                            onDrag(value.translation.height)
                        }
                    }
                    .onEnded { _ in
                        onTouchUp()
                        guard enabled else {
                            startTask?.cancel()
                            startTask = nil
                            starting = false
                            holding = false
                            return
                        }
                        startTask?.cancel()
                        startTask = nil
                        let wasHolding = holding
                        starting = false
                        holding = false
                        if wasHolding {
                            onRelease()
                        } else {
                            onTap()
                        }
                    }
            )
    }
}
