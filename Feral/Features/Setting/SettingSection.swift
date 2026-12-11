import SwiftUI

/// 设置页的通用 Section 外壳：标题、加载完成后的刷新按钮和 footer。
/// 内容、加载状态和刷新动作仍由各设置区提供。
struct SettingSection<Value: Equatable, Content: View>: View {
    let title: String
    let footer: String
    let state: UsageLoadState<Value>
    let refresh: () async -> Void

    private let content: Content

    init(
        title: String,
        footer: String,
        state: UsageLoadState<Value>,
        refresh: @escaping () async -> Void,
        @ViewBuilder content: () -> Content
    ) {
        self.title = title
        self.footer = footer
        self.state = state
        self.refresh = refresh
        self.content = content()
    }

    var body: some View {
        Section {
            content
        } header: {
            HStack {
                Text(title)
                Spacer()
                if case .loaded = state.phase {
                    UsageRefreshButton(isRefreshing: state.isRefreshing, action: refresh)
                }
            }
        } footer: {
            Text(footer)
        }
    }
}
