import SwiftUI

/// 思考正文的统一样式：浅灰面板 + 次级文字。
///
/// 聊天流的折叠条和远程电脑流的活动展开共用，保证两边读起来一致。
struct ReasoningText: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.callout)
            .foregroundStyle(.secondary)
            .lineSpacing(5)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
            .background(Color.secondary.opacity(0.07), in: .rect(cornerRadius: 12))
            .textSelection(.enabled)
    }
}
