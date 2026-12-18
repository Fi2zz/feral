import Testing
import UIKit

@testable import Feral

@Suite("输入框长按菜单")
struct ComposerEditMenuTests {
    @Test("移除写作工具与自动填充，保留其他系统菜单")
    func removesWritingToolsAndAutoFill() {
        let writingTools = UICommand(
            title: "Writing Tools",
            image: nil,
            action: #selector(UIResponder.showWritingTools(_:)),
            propertyList: nil
        )
        let replace = UICommand(
            title: "替换…",
            image: nil,
            action: #selector(UIResponder.paste(_:)),
            propertyList: nil
        )
        let scanText = UIAction(title: "扫描文本") { _ in }
        let autoFill = UIMenu(
            title: "AutoFill",
            identifier: .autoFill,
            children: [scanText]
        )
        let replaceMenu = UIMenu(
            identifier: .replace,
            children: [replace, writingTools, autoFill]
        )
        let standardEdit = UIMenu(
            identifier: .standardEdit,
            children: [UIAction(title: "粘贴") { _ in }]
        )

        let filtered = ComposerEditMenu.systemActions(from: [standardEdit, replaceMenu])
        let menus = filtered.compactMap { $0 as? UIMenu }

        #expect(menus.count == 2)
        let filteredReplace = menus.first { $0.identifier == .replace }
        #expect(filteredReplace?.children.count == 1)
        #expect(filteredReplace?.children.first?.title == "替换…")
        let filteredStandard = menus.first { $0.identifier == .standardEdit }
        #expect(filteredStandard?.children.first?.title == "粘贴")
    }

    @Test("只含写作工具和自动填充的菜单整组移除")
    func dropsEmptyMenu() {
        let writingTools = UICommand(
            title: "Writing Tools",
            image: nil,
            action: #selector(UIResponder.showWritingTools(_:)),
            propertyList: nil
        )
        let autoFill = UIMenu(
            title: "AutoFill",
            identifier: .autoFill,
            children: [UIAction(title: "扫描文本") { _ in }]
        )
        let replaceMenu = UIMenu(
            identifier: .replace,
            children: [writingTools, autoFill]
        )

        #expect(ComposerEditMenu.systemActions(from: [replaceMenu]).isEmpty)
    }
}
