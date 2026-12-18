import SwiftUI
import UIKit

/// 按输入框实际排版宽度估算文本行数，用于决定是否显示放大入口。
enum ComposerTextMetrics {
    static func exceedsTwoLines(_ text: String, width: CGFloat, font: UIFont) -> Bool {
        guard !text.isEmpty, width > 0 else { return false }

        let storage = NSTextStorage(
            string: text,
            attributes: [.font: font]
        )
        let layoutManager = NSLayoutManager()
        storage.addLayoutManager(layoutManager)

        let container = NSTextContainer(
            size: CGSize(width: width, height: .greatestFiniteMagnitude)
        )
        container.lineFragmentPadding = 0
        container.maximumNumberOfLines = 0
        container.lineBreakMode = .byWordWrapping
        layoutManager.addTextContainer(container)
        layoutManager.ensureLayout(for: container)

        let glyphRange = layoutManager.glyphRange(for: container)
        var lineCount = 0
        var glyphIndex = glyphRange.location
        let glyphEnd = NSMaxRange(glyphRange)
        while glyphIndex < glyphEnd {
            var lineRange = NSRange()
            layoutManager.lineFragmentRect(forGlyphAt: glyphIndex, effectiveRange: &lineRange)
            lineCount += 1
            if lineCount > 2 { return true }
            guard lineRange.length > 0 else { break }
            glyphIndex = NSMaxRange(lineRange)
        }
        if layoutManager.extraLineFragmentRect.height > 0 {
            lineCount += 1
        }
        return lineCount > 2
    }
}

/// 过滤系统编辑菜单里不需要的入口，避免 AI/自动填充项混进聊天输入框。
enum ComposerEditMenu {
    static func systemActions(from suggestedActions: [UIMenuElement]) -> [UIMenuElement] {
        suggestedActions.compactMap(sanitized)
    }

    private static func sanitized(_ element: UIMenuElement) -> UIMenuElement? {
        if let command = element as? UICommand,
           command.action == #selector(UIResponder.showWritingTools(_:)) {
            return nil
        }
        guard let menu = element as? UIMenu else { return element }
        if menu.identifier == .autoFill {
            return nil
        }
        let children = menu.children.compactMap(sanitized)
        guard !children.isEmpty else { return nil }
        return UIMenu(
            title: menu.title,
            image: menu.image,
            identifier: menu.identifier,
            options: menu.options,
            children: children
        )
    }
}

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
        view.returnKeyType = .send
        // 发送校验交给 onSend（附件也可以单独发送），不在空文本时让系统禁用回车。
        view.enablesReturnKeyAutomatically = false
        view.writingToolsBehavior = .none
        view.text = text
        return view
    }

    func updateUIView(_ view: PasteInterceptingTextView, context: Context) {
        context.coordinator.parent = self
        if view.text != text {
            view.text = text
        }
        view.returnKeyType = .send
        view.writingToolsBehavior = .none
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
        private var isInsertingNewline = false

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

        func textView(
            _ textView: UITextView,
            shouldChangeTextIn range: NSRange,
            replacementText text: String
        ) -> Bool {
            guard text == "\n", !isInsertingNewline else { return true }
            parent.onSend()
            return false
        }

        /// 系统在「只有图片」的粘贴板上不一定给「粘贴」；这里直接加一个明确的条目。
        /// 长按菜单同时提供「换行」，键盘回车则用于发送。
        func textView(
            _ textView: UITextView,
            editMenuForTextIn range: NSRange,
            suggestedActions: [UIMenuElement]
        ) -> UIMenu? {
            var actions: [UIMenuElement] = []
            if parent.allowsImages, UIPasteboard.general.hasImages {
                let pasteImage = UIAction(
                    title: "粘贴图片",
                    image: UIImage(systemName: "photo.on.rectangle")
                ) { _ in
                    textView.paste(nil)
                }
                actions.append(pasteImage)
            }
            let insertNewline = UIAction(
                title: "换行",
                image: UIImage(systemName: "return")
            ) { [weak self, weak textView] _ in
                guard let self, let textView else { return }
                self.insertNewline(in: textView)
            }
            actions.append(insertNewline)
            return UIMenu(children: actions + ComposerEditMenu.systemActions(from: suggestedActions))
        }

        private func insertNewline(in textView: UITextView) {
            // 长按通常会选中一个词；在选区末尾插入换行，避免把原文本替换掉。
            let location = NSMaxRange(textView.selectedRange)
            textView.selectedRange = NSRange(location: location, length: 0)
            isInsertingNewline = true
            defer { isInsertingNewline = false }
            textView.insertText("\n")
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
        if action == #selector(UIResponder.showWritingTools(_:)) {
            return false
        }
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
