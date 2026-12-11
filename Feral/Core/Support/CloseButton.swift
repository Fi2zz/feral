import SwiftUI

/// 统一的关闭按钮：工具栏和浮层共用同一套图标与无障碍标签。
struct CloseButton: View {
    enum Style {
        /// 工具栏 / 导航栏里的默认样式。
        case toolbar
        /// 浮在图片或深色背景上的 44pt 玻璃圆钮。
        case glass
    }

    var style: Style = .toolbar
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            label
        }
        .accessibilityLabel("关闭")
    }

    @ViewBuilder
    private var label: some View {
        switch style {
        case .toolbar:
            Image(systemName: "xmark")
        case .glass:
            Image(systemName: "xmark")
                .font(.system(size: 16, weight: .semibold))
                .frame(width: 44, height: 44)
                .contentShape(Circle())
                .glassSurface(in: Circle(), interactive: true)
        }
    }
}
