import SwiftUI
import UIKit

/// 消息列表底部的免责声明；内容可以从下方穿过。
struct ChatDisclaimerBar: View {
    var body: some View {
        let background = Color(uiColor: .systemBackground)

        Text("回答由 AI 生成，仅供参考")
            .font(.caption2)
            .foregroundStyle(.tertiary)
            .frame(maxWidth: .infinity)
            .padding(.top, 6)
            .padding(.bottom, 18)
            .background(background.opacity(0.95))
            .overlay(alignment: .top) {
                LinearGradient(
                    stops: [
                        .init(color: background.opacity(0), location: 0),
                        .init(color: background, location: 0.35),
                        .init(color: background, location: 1)
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .frame(height: 14)
                .offset(y: -14)
            }
            .ignoresSafeArea(.container, edges: .bottom)
    }
}
