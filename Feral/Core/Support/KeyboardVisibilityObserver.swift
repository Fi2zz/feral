import SwiftUI
import UIKit

/// 键盘可见性观察：聊天页共用同一套通知订阅。
struct KeyboardVisibilityObserver: ViewModifier {
    @Binding var isVisible: Bool

    func body(content: Content) -> some View {
        content
            .onReceive(NotificationCenter.default.publisher(
                for: UIResponder.keyboardWillShowNotification
            )) { _ in
                isVisible = true
            }
            .onReceive(NotificationCenter.default.publisher(
                for: UIResponder.keyboardWillHideNotification
            )) { _ in
                isVisible = false
            }
    }
}

extension View {
    func observesKeyboardVisibility(_ isVisible: Binding<Bool>) -> some View {
        modifier(KeyboardVisibilityObserver(isVisible: isVisible))
    }
}
