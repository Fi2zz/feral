import SwiftUI
import UIKit

/// 系统分享面板：文本或文件。
struct RemoteShareSheet: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

struct RemoteSharePayload: Identifiable {
    let id = UUID()
    var text: String?
    var fileURL: URL?
}
