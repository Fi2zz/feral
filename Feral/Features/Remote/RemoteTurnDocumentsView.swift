import SwiftUI
import UIKit

/// 一轮任务产出的文档卡片列表，末尾带「全部文件」入口。
struct RemoteTurnDocumentsView: View {
    let documents: [RemoteDocumentFile]
    let onPreview: (RemoteDocumentFile) -> Void
    let onOpenAllFiles: () -> Void

    var body: some View {
        VStack(spacing: 12) {
            ForEach(documents) { document in
                Button {
                    onPreview(document)
                } label: {
                    card(
                        icon: documentIcon(document.kind),
                        title: document.title,
                        subtitle: document.typeLabel,
                        actionTitle: "预览"
                    )
                }
                .buttonStyle(.plain)
                .accessibilityLabel("预览 \(document.name)")
                .accessibilityHint("打开文件预览")
                .accessibilityIdentifier("remote.turnDocument.\(document.path)")
            }
            Button(action: onOpenAllFiles) {
                card(
                    icon: folderIcon,
                    title: "全部文件",
                    subtitle: "预览或者下载文件",
                    actionTitle: "打开"
                )
            }
            .buttonStyle(.plain)
            .accessibilityLabel("打开全部文件")
            .accessibilityHint("打开项目文件树")
            .accessibilityIdentifier("remote.turnDocuments.allFiles")
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func card<Icon: View>(
        icon: Icon,
        title: String,
        subtitle: String,
        actionTitle: String
    ) -> some View {
        HStack(spacing: 14) {
            icon
                .frame(width: 48, height: 58)
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.headline.weight(.medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Text(subtitle)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            Text(actionTitle)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.primary)
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(CardStyle.actionBackground, in: .rect(cornerRadius: 14))
                .fixedSize()
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, minHeight: 84, alignment: .leading)
        .background(CardStyle.background, in: .rect(cornerRadius: 22))
        .overlay {
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .strokeBorder(CardStyle.border, lineWidth: 1)
        }
        .contentShape(.rect(cornerRadius: 22))
    }

    private func documentIcon(_ kind: RemoteDocumentKind) -> some View {
        ZStack {
            Image(systemName: "doc")
                .font(.system(size: 48, weight: .ultraLight))
            Image(systemName: glyph(for: kind))
                .font(.system(size: 15, weight: .regular))
                .offset(y: 1)
        }
        .foregroundStyle(.secondary)
    }

    private var folderIcon: some View {
        Image(systemName: "folder")
            .font(.system(size: 44, weight: .ultraLight))
            .foregroundStyle(.secondary)
    }

    private func glyph(for kind: RemoteDocumentKind) -> String {
        switch kind {
        case .image: "photo"
        case .presentation: "play.rectangle"
        case .spreadsheet: "tablecells"
        case .document, .other: "doc.text"
        }
    }
}

private enum CardStyle {
    static let background = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(white: 20.0 / 255, alpha: 1)
            : .secondarySystemGroupedBackground
    })

    static let border = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(white: 46.0 / 255, alpha: 1)
            : UIColor.separator.withAlphaComponent(0.45)
    })

    static let actionBackground = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(white: 38.0 / 255, alpha: 1)
            : .tertiarySystemFill
    })
}
