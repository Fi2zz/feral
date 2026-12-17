import Foundation
import Testing

@testable import Feral

@Suite("轮次文档识别")
struct RemoteTurnDocumentsTests {
    @Test("只保留项目内文档并按首次出现去重")
    func extractsDocuments() {
        let documents = RemoteTurnDocuments.documents(
            paths: [
                "docs/guide.md",
                "slides/deck.pptx",
                "/repo/assets/chart.png",
                "/repo/src/main.swift",
                "/repo/.hidden/a.png",
                "/repo/../secret.pdf",
                "/other/doc.pdf",
                "/repo2/doc.pdf",
                "docs/guide.md",
                "/repo/README.MD",
                "/repo/data/sheet.xlsx",
                "/repo/notes.unknown",
            ],
            directory: "/repo"
        )

        #expect(documents.map(\.path) == [
            "docs/guide.md",
            "slides/deck.pptx",
            "assets/chart.png",
            "README.MD",
            "data/sheet.xlsx",
        ])
        #expect(documents[0].name == "guide.md")
        #expect(documents[0].title == "guide")
        #expect(documents[0].typeLabel == "MD")
        #expect(documents[0].kind == .document)
        #expect(documents[1].kind == .presentation)
        #expect(documents[2].kind == .image)
        #expect(documents[3].title == "README")
        #expect(documents[3].typeLabel == "MD")
        #expect(documents[4].kind == .spreadsheet)
    }

    @Test("文档卡片按扩展名选择文本预览或 QuickLook")
    func routesPreviewMode() {
        let textExtensions = ["md", "markdown", "txt", "html", "htm", "tex"]
        let quickLookExtensions = [
            "png", "jpg", "jpeg", "webp", "gif", "heic", "heif",
            "bmp", "tiff", "tif", "svg", "avif",
            "pdf", "doc", "docx", "rtf", "pages", "epub", "odt",
            "ppt", "pptx", "key", "odp",
            "xls", "xlsx", "csv", "numbers", "ods",
        ]
        let documents = RemoteTurnDocuments.documents(
            paths: (textExtensions + quickLookExtensions).map { "sample.\($0)" },
            directory: "/repo"
        )
        let modes = Dictionary(
            uniqueKeysWithValues: documents.map {
                ($0.typeLabel.lowercased(), $0.prefersTextPreview)
            }
        )

        for ext in textExtensions {
            #expect(modes[ext] == true)
        }
        for ext in quickLookExtensions {
            #expect(modes[ext] == false)
        }
    }

    @Test("Kimi 相对路径补成项目绝对路径，其他 provider 保持原样")
    func resolvesReadPath() {
        #expect(
            RemoteSessionView.resolvedReadPath(
                "docs/a.md", directory: "/repo", provider: .kimiCode
            ) == "/repo/docs/a.md"
        )
        #expect(
            RemoteSessionView.resolvedReadPath(
                "docs/a.md", directory: "/repo", provider: .opencode
            ) == "docs/a.md"
        )
        #expect(
            RemoteSessionView.resolvedReadPath(
                "/repo/a.md", directory: "/repo", provider: .kimiCode
            ) == "/repo/a.md"
        )
    }

    @Test("成功工具改动的文档与 diff 路径合并去重")
    func mergesTurnToolsAndDiff() {
        func tool(
            _ id: String,
            status: RemoteTool.Status,
            changedFiles: [String]
        ) -> RemoteTool {
            RemoteTool(
                id: id,
                name: "write",
                status: status,
                input: nil,
                output: nil,
                changedFiles: changedFiles
            )
        }

        let turn = RemoteTurn(
            id: "a1",
            assistants: [
                RemoteMessage(
                    id: "a1",
                    role: .assistant,
                    tools: [
                        tool("t1", status: .succeeded, changedFiles: ["out/a.pdf", "src/x.swift"]),
                        tool("t2", status: .failed, changedFiles: ["out/failed.pptx"]),
                        tool("t3", status: .succeeded, changedFiles: ["out/a.pdf"]),
                    ]
                ),
            ],
            userMessageID: "u1"
        )

        let documents = RemoteTurnDocuments.documents(
            for: turn,
            directory: "/repo",
            diffPaths: ["out/b.png", "out/a.pdf"]
        )

        #expect(documents.map(\.path) == ["out/a.pdf", "out/b.png"])
        #expect(documents[0].kind == .document)
        #expect(documents[1].kind == .image)
    }
}
