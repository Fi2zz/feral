import FeralSharedCore
import AlertToast
import SwiftUI

extension View {
    /// 页面级 toast；样式与时长和聊天外壳共用一份。
    public func chatToast(_ toast: ChatToastModel) -> some View {
        self.toast(
            isPresenting: Binding(
                get: { toast.isPresenting },
                set: { toast.isPresenting = $0 }
            ),
            duration: 2
        ) {
            AlertToast(
                displayMode: .alert,
                type: .regular,
                title: toast.message ?? ""
            )
        }
    }
}
