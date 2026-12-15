import Foundation
import Testing

@testable import Feral

@Suite("项目选择列表排序")
struct RemoteProjectOrderingTests {
    @Test("置顶项目排最前，并保持各自原有顺序")
    func pinnedProjectsComeFirst() {
        let projects = [
            project("p1"), project("p2"), project("p3"), project("p4"),
        ]

        let ordered = RemoteProjectOrdering.ordered(
            projects: projects, pinned: ["p3", "p1", "stale"]
        )

        #expect(ordered.map(\.id) == ["p1", "p3", "p2", "p4"])
    }

    @Test("没有置顶时保持服务器返回顺序")
    func preservesServerOrder() {
        let projects = [project("p2"), project("p1")]

        let ordered = RemoteProjectOrdering.ordered(projects: projects, pinned: [])

        #expect(ordered.map(\.id) == ["p2", "p1"])
    }

    private func project(_ id: String) -> RemoteProject {
        RemoteProject(id: id, name: id, directory: "/work/\(id)")
    }
}
