import Foundation
import Testing

@testable import Feral

@Suite("远程文件附件状态")
struct RemoteFileAttachmentTests {
    @Test("ready 才生成引用，上传中/失败阻止发送")
    func states() {
        let ready = RemoteFileAttachment(
            id: UUID(), name: "a.txt", mime: "text/plain",
            absolutePath: "/tmp/oc/a.txt", relativePath: nil, status: .ready
        )
        #expect(ready.reference?.path == "/tmp/oc/a.txt")
        #expect(!ready.blocksSend)

        let uploading = RemoteFileAttachment(
            id: UUID(), name: "a.txt", mime: "text/plain",
            absolutePath: nil, relativePath: nil, status: .uploading(sent: 10)
        )
        #expect(uploading.reference == nil)
        #expect(uploading.blocksSend)

        let failed = RemoteFileAttachment(
            id: UUID(), name: "a.txt", mime: "text/plain",
            absolutePath: nil, relativePath: nil, status: .failed("offline")
        )
        #expect(failed.blocksSend)
    }
}
