import Testing

@testable import Feral

@Suite("远程文件预览")
struct RemoteFilePreviewTests {
    @Test("按文件类型和内容状态选择渲染方式")
    func selectsPreviewMode() {
        #expect(
            RemoteFilePreviewContent.loading.mode(forPath: "README.md") == .loading
        )
        #expect(
            RemoteFilePreviewContent.text("# 标题\n\n**正文**").mode(forPath: "README.md")
                == .markdown("# 标题\n\n**正文**")
        )
        #expect(
            RemoteFilePreviewContent.text("# 标题").mode(forPath: "docs/NOTES.MD")
                == .markdown("# 标题")
        )
        #expect(
            RemoteFilePreviewContent.text("# 标题").mode(forPath: "notes.txt")
                == .plainText("# 标题")
        )
        #expect(
            RemoteFilePreviewContent.text("").mode(forPath: "README.md") == .markdown("")
        )
    }

    @Test("读取失败按纯文本展示，不进入 Markdown 渲染")
    func failureStaysPlainText() {
        #expect(
            RemoteFilePreviewContent.failure("读取失败 # 不是标题").mode(forPath: "README.md")
                == .plainText("读取失败 # 不是标题")
        )
        #expect(
            RemoteFilePreviewContent.failure("404").mode(forPath: "notes.txt")
                == .plainText("404")
        )
    }

    @Test("异步读取完成后从加载态切到 Markdown")
    func loadingSwitchesToMarkdown() {
        let loading = RemoteFilePreviewContent.loading.mode(forPath: "README.md")
        let loaded = RemoteFilePreviewContent.text("# 标题").mode(forPath: "README.md")
        #expect(loading == .loading)
        #expect(loaded == .markdown("# 标题"))
    }

    @Test("同一路径的预览请求身份稳定")
    func requestIdentityIsStable() {
        let first = RemoteFilePreviewRequest(path: "docs/README.md")
        let second = RemoteFilePreviewRequest(path: "docs/README.md")
        let other = RemoteFilePreviewRequest(path: "docs/OTHER.md")
        #expect(first.id == second.id)
        #expect(first.id != other.id)
    }
}
