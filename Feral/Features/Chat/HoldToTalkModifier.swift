import SwiftUI

/// 把「按住说话」的手势抽出来给输入框占位区用。
///
/// `delay` 用来区分「轻点」和「按住」：轻点聚焦打字，按住到时间才开始录音。
/// 手势被系统取消（权限弹窗、来电、控制中心）时 SwiftUI 不会回调 `onEnded`，
/// 所以用 `@GestureState` 观察手指是否还按着，取消时走 `onCancel` 把状态清干净。
struct HoldToTalkModifier: ViewModifier {
    var delay: Duration = .zero
    var enabled: Bool = true
    var onTouchDown: () -> Void = {}
    var onTouchUp: () -> Void = {}
    let onPress: () -> Void
    let onDrag: (CGFloat) -> Void
    let onRelease: () -> Void
    var onTap: () -> Void = {}
    var onCancel: () -> Void = {}

    @GestureState private var pressing = false
    @State private var starting = false
    @State private var holding = false
    @State private var endedNormally = false
    @State private var startTask: Task<Void, Never>?

    func body(content: Content) -> some View {
        content
            .contentShape(Rectangle())
            .simultaneousGesture(
                DragGesture(minimumDistance: 0)
                    .updating($pressing) { _, state, _ in state = true }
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
                        guard enabled else {
                            resetGesture()
                            return
                        }
                        endedNormally = true
                        startTask?.cancel()
                        startTask = nil
                        let wasHolding = holding
                        starting = false
                        holding = false
                        onTouchUp()
                        if wasHolding {
                            onRelease()
                        } else {
                            onTap()
                        }
                    }
            )
            .onChange(of: pressing) { _, isPressing in
                guard !isPressing else { return }
                // 让正常结束的 onEnded 先跑完；没跑到就是被系统取消了。
                Task { @MainActor in
                    await Task.yield()
                    if !endedNormally {
                        resetGesture()
                        onCancel()
                    }
                    endedNormally = false
                }
            }
    }

    private func resetGesture() {
        startTask?.cancel()
        startTask = nil
        starting = false
        holding = false
        onTouchUp()
    }
}
