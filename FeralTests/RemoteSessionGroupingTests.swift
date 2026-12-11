import Foundation
import Testing

@testable import Feral

@Suite("远程会话按项目分组")
struct RemoteSessionGroupingTests {
    @Test("按 projectID 分组，保留首次出现顺序")
    func groupsByProjectID() {
        let sessions = [
            session(id: "a", projectID: "p1", directory: "/work/feral"),
            session(id: "b", projectID: "p2", directory: "/work/notes"),
            session(id: "c", projectID: "p1", directory: "/work/feral"),
        ]

        let groups = RemoteSessionGrouping.groups(
            sessions: sessions,
            projects: [
                project(id: "p2", name: "Notes", directory: "/work/notes"),
                project(id: "p1", name: "Feral", directory: "/work/feral"),
            ]
        )

        #expect(groups.map(\.id) == ["p1", "p2"])
        #expect(groups.map(\.name) == ["Feral", "Notes"])
        #expect(groups.map(\.directory) == ["/work/feral", "/work/notes"])
        #expect(groups[0].sessions.map(\.id) == ["a", "c"])
        #expect(groups[1].sessions.map(\.id) == ["b"])
    }

    @Test("分组目录优先取项目目录")
    func prefersProjectDirectory() {
        let groups = RemoteSessionGrouping.groups(
            sessions: [session(id: "a", projectID: "p1", directory: "/work/feral/sub")],
            projects: [project(id: "p1", name: "Feral", directory: "/work/feral")]
        )

        #expect(groups[0].directory == "/work/feral")
    }

    @Test("没有项目名时回退到目录最后一段")
    func fallsBackToDirectoryName() {
        let groups = RemoteSessionGrouping.groups(
            sessions: [session(id: "a", projectID: "", directory: "/work/feral")],
            projects: []
        )

        #expect(groups.map(\.id) == ["/work/feral"])
        #expect(groups.map(\.name) == ["feral"])
        #expect(groups.map(\.directory) == ["/work/feral"])
    }

    @Test("置顶项目排最前，多个置顶保持原有顺序")
    func pinnedProjectsComeFirst() {
        let sessions = [
            session(id: "a", projectID: "p1", directory: "/work/one"),
            session(id: "b", projectID: "p2", directory: "/work/two"),
            session(id: "c", projectID: "p3", directory: "/work/three"),
            session(id: "d", projectID: "p4", directory: "/work/four"),
        ]

        let groups = RemoteSessionGrouping.groups(
            sessions: sessions,
            projects: [],
            pinnedProjects: ["p3", "p2"]
        )

        #expect(groups.map(\.id) == ["p2", "p3", "p1", "p4"])
    }

    private func session(
        id: String,
        projectID: String,
        directory: String
    ) -> RemoteSession {
        RemoteSession(
            id: id,
            projectID: projectID,
            title: id,
            directory: directory,
            updatedAt: .init(),
            idleMilliseconds: nil,
            viewedMilliseconds: nil,
            model: nil,
            parentID: nil
        )
    }

    private func project(id: String, name: String, directory: String) -> RemoteProject {
        RemoteProject(id: id, name: name, directory: directory)
    }
}
