import FeralSharedCore
import SwiftUI
import UIKit

/// 远程图片全屏预览（用户历史图、工具 media 图、Markdown 图共用；K14 统一查看器在此基础上升级）。
struct RemoteImagePreview: View {
    let image: RemoteImage
    @Environment(\.dismiss) private var dismiss

    init(image: RemoteImage) {
        self.image = image
    }

    var body: some View {
        Group {
            if let data = image.data, let uiImage = UIImage(data: data) {
                Image(uiImage: uiImage)
                    .resizable()
                    .scaledToFit()
            } else {
                Text("这张图片读不出来。")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.black)
        .overlay(alignment: .topTrailing) {
            CloseButton(style: .glass) {
                dismiss()
            }
            .buttonStyle(.plain)
            .tint(.primary)
            .padding(16)
        }
        .statusBarHidden()
    }
}
