import SwiftUI
import UIKit

/// SwiftUI 没有暴露 `enablesReturnKeyAutomatically`，但 UIKit 有：输入为空时 return 键自动禁用。
/// 这里放一个零尺寸的桥接视图，找到当前窗口的第一响应者把开关打开。
///
/// 只影响键盘上的 return 键，不改变输入框本身的可用性；找不到响应者时静默不做，
/// 发送逻辑本身仍有空内容守卫。
struct EmptyReturnKeyDisabler: UIViewRepresentable {
    func makeUIView(context: Context) -> UIView {
        let view = UIView(frame: .zero)
        view.isUserInteractionEnabled = false
        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        // 键盘和第一响应者可能比 SwiftUI 的这次更新晚一步就位，补一次延迟。
        DispatchQueue.main.async { apply(in: uiView) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { apply(in: uiView) }
    }

    private func apply(in view: UIView) {
        guard let window = view.window else { return }
        (window.firstResponder as? UITextField)?.enablesReturnKeyAutomatically = true
        (window.firstResponder as? UITextView)?.enablesReturnKeyAutomatically = true
    }
}

private extension UIView {
    var firstResponder: UIView? {
        if isFirstResponder { return self }
        for subview in subviews {
            if let found = subview.firstResponder { return found }
        }
        return nil
    }
}
