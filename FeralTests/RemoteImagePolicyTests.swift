@testable import FeralSharedUI
import Foundation
import Testing

@testable import Feral

@Suite("远程图片策略")
struct RemoteImagePolicyTests {
    @Test("http / https 允许点击加载")
    func httpAllowed() {
        #expect(RemoteImagePolicy.canLoad(URL(string: "https://e.com/a.png")))
        #expect(RemoteImagePolicy.canLoad(URL(string: "http://e.com/a.png")))
    }

    @Test("其它 scheme 与 nil 一律拒绝")
    func othersRejected() {
        #expect(!RemoteImagePolicy.canLoad(URL(string: "ftp://e.com/a.png")))
        #expect(!RemoteImagePolicy.canLoad(URL(string: "file:///tmp/a.png")))
        #expect(!RemoteImagePolicy.canLoad(nil))
    }
}
