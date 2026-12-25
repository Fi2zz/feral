import SwiftUI
import UIKit

/// 全局聊天页背景：浅色跟随系统，暗色固定为接近纯黑的 #0D0D0D。
public enum FeralTheme {
    public static let chatBackground = Color(uiColor: UIColor { traits in
        if traits.userInterfaceStyle == .dark {
            return UIColor(red: 13.0 / 255, green: 13.0 / 255, blue: 13.0 / 255, alpha: 1)
        }
        return .systemBackground
    })

    /// 输入框卡片：暗色 #2A2A2A，浅色透明，继续显示玻璃。
    public static let composerBackground = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(white: 42.0 / 255, alpha: 1)
            : .clear
    })

    /// 输入框左右圆形按钮：暗色 #3A3A3A。
    public static let composerControl = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(white: 58.0 / 255, alpha: 1)
            : .secondarySystemFill
    })

    /// 列表行分隔线：与系统 List 的行分隔线一致。
    public static let listSeparator = Color(uiColor: .opaqueSeparator)
}
