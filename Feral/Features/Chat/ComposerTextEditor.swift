import SwiftUI
import UIKit

/// 输入框的多行文本编辑：粘贴板里是图片时交给附件逻辑，其余粘贴照常。
///
/// SwiftUI 的 `TextField` 拿不到粘贴事件（图片会被丢掉），所以这里用 `UITextView`
/// 接管；高度、回车换行、焦点同步都按聊天输入框的行为补齐。
struct ComposerTextEditor: UIViewRepresentable {
    @Binding var text: String
    @Binding var isFocused: Bool
    /// 模型不支持图片时不拦截粘贴，避免悄悄吞掉用户的图片。
    var allowsImages = true
    var onSend: () -> Void
    var onPasteImages: ([UIImage]) -> Void
    /// 默认最多 6 行，超过后在框内滚动；全屏编辑传 `nil` 表示不封顶。
    var maxLines: Int? = 6
    /// 全屏编辑时占满给到的高度，超出后滚动。
    var fixedHeight: CGFloat? = nil
    /// 为右上角的放大按钮让出一块，避免文字压住图标。
    var avoidsTopTrailingControl = false
    /// 给 UI 测试定位用；为空时沿用系统默认。
    var accessibilityIdentifier: String? = nil

    func makeUIView(context: Context) -> PasteInterceptingTextView {
        let view = PasteInterceptingTextView()
        view.delegate = context.coordinator
        view.font = .preferredFont(forTextStyle: .body)
        view.adjustsFontForContentSizeCategory = true
        view.backgroundColor = .clear
        view.textColor = .label
        view.textContainerInset = .zero
        view.textContainer.lineFragmentPadding = 0
        view.isScrollEnabled = fixedHeight != nil
        view.avoidsTopTrailingControl = avoidsTopTrailingControl
        view.accessibilityIdentifier = accessibilityIdentifier
        view.returnKeyType = .default
        // 回车是换行，不靠键盘上的回车发送，所以不让系统在空文本时置灰。
        view.enablesReturnKeyAutomatically = false
        view.text = text
        return view
    }

    func updateUIView(_ view: PasteInterceptingTextView, context: Context) {
        context.coordinator.parent = self
        if view.text != text {
            view.text = text
        }
        view.onPasteImages = allowsImages ? onPasteImages : nil
        if fixedHeight != nil {
            view.isScrollEnabled = true
        }
        view.avoidsTopTrailingControl = avoidsTopTrailingControl
        guard isFocused != view.isFirstResponder else { return }
        DispatchQueue.main.async {
            if isFocused {
                view.becomeFirstResponder()
            } else {
                view.resignFirstResponder()
            }
        }
    }

    func sizeThatFits(
        _ proposal: ProposedViewSize,
        uiView: PasteInterceptingTextView,
        context: Context
    ) -> CGSize? {
        let width = proposal.width ?? uiView.bounds.width
        guard width > 0 else { return nil }
        if let fixedHeight {
            return CGSize(width: width, height: fixedHeight)
        }
        let fitting = uiView.sizeThatFits(
            CGSize(width: width, height: .greatestFiniteMagnitude)
        )
        let lineHeight = uiView.font?.lineHeight ?? 20
        let maxHeight = maxLines.map { max(Self.minHeight, (lineHeight * CGFloat($0)).rounded(.up)) }
            ?? fitting.height
        uiView.isScrollEnabled = fitting.height > maxHeight
        return CGSize(width: width, height: min(max(fitting.height, Self.minHeight), maxHeight))
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    static let minHeight: CGFloat = 42

    final class Coordinator: NSObject, UITextViewDelegate {
        var parent: ComposerTextEditor

        init(_ parent: ComposerTextEditor) {
            self.parent = parent
        }

        func textViewDidChange(_ textView: UITextView) {
            guard textView.text != parent.text else { return }
            parent.text = textView.text
            // 行数超过上限、输入框变成可滚动后，保证新输入的光标仍在可见区域里。
            DispatchQueue.main.async {
                if textView.isScrollEnabled {
                    textView.scrollRangeToVisible(textView.selectedRange)
                }
            }
        }

        func textViewDidBeginEditing(_ textView: UITextView) {
            if !parent.isFocused { parent.isFocused = true }
        }

        func textViewDidEndEditing(_ textView: UITextView) {
            if parent.isFocused { parent.isFocused = false }
        }

        /// 系统在「只有图片」的粘贴板上不一定给「粘贴」；这里直接加一个明确的条目。
        func textView(
            _ textView: UITextView,
            editMenuForTextIn range: NSRange,
            suggestedActions: [UIMenuElement]
        ) -> UIMenu? {
            guard parent.allowsImages, UIPasteboard.general.hasImages else { return nil }
            let pasteImage = UIAction(
                title: "粘贴图片",
                image: UIImage(systemName: "photo.on.rectangle")
            ) { _ in
                textView.paste(nil)
            }
            return UIMenu(children: [pasteImage] + suggestedActions)
        }
    }
}

/// 只有粘贴板里是图片时才走 `onPasteImages`；文字粘贴保持系统行为。
final class PasteInterceptingTextView: UITextView {
    var onPasteImages: (([UIImage]) -> Void)?
    /// 为右上角的放大按钮让位；只在底部输入框开启。
    var avoidsTopTrailingControl = false {
        didSet {
            if oldValue != avoidsTopTrailingControl { setNeedsLayout() }
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let rect = CGRect(x: max(0, bounds.width - 34), y: 0, width: 34, height: 30)
        if avoidsTopTrailingControl, bounds.width > 60 {
            if textContainer.exclusionPaths.first?.bounds != rect {
                textContainer.exclusionPaths = [UIBezierPath(rect: rect)]
            }
        } else if !textContainer.exclusionPaths.isEmpty {
            textContainer.exclusionPaths = []
        }
    }

    /// 系统默认只在粘贴板有文本时给「粘贴」；只有图片时也要让菜单出现。
    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
        if action == #selector(paste(_:)),
           onPasteImages != nil,
           UIPasteboard.general.hasImages {
            return true
        }
        return super.canPerformAction(action, withSender: sender)
    }

    override func paste(_ sender: Any?) {
        if let onPasteImages, UIPasteboard.general.hasImages {
            let board = UIPasteboard.general
            let images = board.images ?? board.image.map { [$0] } ?? []
            if !images.isEmpty {
                onPasteImages(images)
                return
            }
        }
        super.paste(sender)
    }
}
