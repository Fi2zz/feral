import Foundation
import Testing

@testable import Feral

@Suite("远程会话路径替换")
struct RemoteSessionPathTests {
    @Test("把路径里的当前会话原地替换成新会话")
    func replacesCurrent() {
        let path = [session("old"), session("current")]

        let updated = RemoteSessionPath.replacingCurrent(
            in: path, currentID: "current", with: session("new")
        )

        #expect(updated.map(\.id) == ["old", "new"])
    }

    @Test("路径里找不到当前会话时追加新会话")
    func appendsWhenMissing() {
        let path = [session("old")]

        let updated = RemoteSessionPath.replacingCurrent(
            in: path, currentID: "missing", with: session("new")
        )

        #expect(updated.map(\.id) == ["old", "new"])
    }

    private func session(_ id: String) -> RemoteSession {
        RemoteSession(
            id: id,
            projectID: "p1",
            title: id,
            directory: "/work/p1",
            updatedAt: .init(),
            idleMilliseconds: nil,
            viewedMilliseconds: nil,
            model: nil,
            parentID: nil
        )
    }
}
