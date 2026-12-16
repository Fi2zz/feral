import Foundation
import Testing

@testable import Feral

@Suite("远程文件树构建")
struct RemoteFileTreeTests {
    private let entries = [
        RemoteFileEntry(path: "src/", type: "directory"),
        RemoteFileEntry(path: "src/a.swift", type: "file"),
        RemoteFileEntry(path: "README.md", type: "file"),
        RemoteFileEntry(path: ".hidden", type: "file"),
        RemoteFileEntry(path: "assets/", type: "directory"),
        RemoteFileEntry(path: "assets/logo.png", type: "file"),
    ]

    @Test("目录优先、隐藏文件靠后、路径正确")
    func buildsTree() {
        let tree = RemoteFileTree.build(entries: entries, directory: "/repo")

        #expect(tree.map(\.name) == ["assets", "src", "README.md", ".hidden"])
        #expect(tree[0].children?.first?.absolutePath == "/repo/assets/logo.png")
        #expect(tree[1].children?.first?.path == "src/a.swift")
        #expect(tree[1].children?.first?.absolutePath == "/repo/src/a.swift")
        #expect(RemoteFileTree.fileCount(tree) == 4)
    }

    @Test("展开行带深度")
    func flattensRows() {
        let tree = RemoteFileTree.build(entries: entries, directory: "/repo")
        let rows = RemoteFileTree.rows(tree, expanded: ["/repo/src/"])

        #expect(rows.map(\.node.name) == ["assets", "src", "a.swift", "README.md", ".hidden"])
        #expect(rows[2].depth == 1)
    }

    @Test("文件夹大小只在全部子项已知时返回")
    func aggregatesSizes() {
        let tree = RemoteFileTree.build(entries: entries, directory: "/repo")
        let sizes: [String: Int64] = ["/repo/src/a.swift": 100, "/repo/README.md": 50]

        #expect(RemoteFileTree.folderSize(tree[1], sizes: sizes) == 100)
        #expect(RemoteFileTree.folderSize(tree[0], sizes: sizes) == nil)
        #expect(RemoteFileTree.sizeText(19_037) == ByteCountFormatter.string(fromByteCount: 19_037, countStyle: .file))
        #expect(RemoteFileTree.sizeText(0) == "0 KB")
        #expect(RemoteFileTree.sizeText(nil) == nil)
    }

    @Test("文本类型判断")
    func classifiesText() {
        #expect(RemoteFileTree.isText(path: "README.md"))
        #expect(RemoteFileTree.isText(path: "a.swift"))
        #expect(RemoteFileTree.isText(path: "Makefile"))
        #expect(RemoteFileTree.isText(path: "Dockerfile"))
        #expect(RemoteFileTree.isText(path: "LICENSE"))
        #expect(RemoteFileTree.isText(path: ".gitignore"))
        #expect(!RemoteFileTree.isText(path: ".DS_Store"))
        #expect(!RemoteFileTree.isText(path: "photo.png"))
        #expect(!RemoteFileTree.isText(path: "archive.zip"))
    }

    @Test("Markdown 类型判断")
    func classifiesMarkdown() {
        #expect(RemoteFileTree.isMarkdown(path: "README.md"))
        #expect(RemoteFileTree.isMarkdown(path: "docs/guide.markdown"))
        #expect(RemoteFileTree.isMarkdown(path: "NOTES.MD"))
        #expect(RemoteFileTree.isMarkdown(path: "docs/Guide.Markdown"))
        #expect(!RemoteFileTree.isMarkdown(path: "notes.txt"))
        #expect(!RemoteFileTree.isMarkdown(path: "src/main.swift"))
        #expect(!RemoteFileTree.isMarkdown(path: "Makefile"))
        #expect(!RemoteFileTree.isMarkdown(path: "notes.md/README"))
    }

    @Test("隐藏文件/目录判断")
    func hiddenPaths() {
        #expect(RemoteFileTree.isHidden(path: ".git"))
        #expect(RemoteFileTree.isHidden(path: ".git/config"))
        #expect(RemoteFileTree.isHidden(path: "src/.env"))
        #expect(RemoteFileTree.isHidden(path: ".gitignore"))
        #expect(!RemoteFileTree.isHidden(path: "src/a.swift"))
        #expect(!RemoteFileTree.isHidden(path: "Makefile"))
    }

    @Test("目录条目在文件之后出现也不丢子项")
    func lateDirectoryKeepsChildren() {
        let tree = RemoteFileTree.build(entries: [
            RemoteFileEntry(path: "src/a.swift", type: "file"),
            RemoteFileEntry(path: "src/", type: "directory"),
        ], directory: "/repo")

        #expect(tree.map(\.name) == ["src"])
        #expect(tree[0].children?.map(\.name) == ["a.swift"])
    }
}
