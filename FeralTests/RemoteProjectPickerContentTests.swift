import Foundation
import Testing

@testable import Feral

@Suite("项目选择弹窗内容状态")
struct RemoteProjectPickerContentTests {
    private let project = RemoteProject(id: "p1", name: "Feral", directory: "/work/feral")

    @Test("有项目时优先展示列表，即使正在刷新")
    func listWinsWhileRefreshing() {
        let state = RemoteProjectPickerContent.state(
            projects: [project], isRefreshing: true, error: nil
        )
        #expect(state == .list([project]))
    }

    @Test("空列表刷新中显示加载")
    func loadingWhenEmptyAndRefreshing() {
        let state = RemoteProjectPickerContent.state(
            projects: [], isRefreshing: true, error: nil
        )
        #expect(state == .loading)
    }

    @Test("空列表刷新失败显示错误与重试")
    func failedWhenEmptyAndError() {
        let state = RemoteProjectPickerContent.state(
            projects: [], isRefreshing: false, error: "读不到项目"
        )
        #expect(state == .failed("读不到项目"))
    }

    @Test("空列表刷新成功且没有错误显示空态")
    func emptyWhenLoadedNothing() {
        let state = RemoteProjectPickerContent.state(
            projects: [], isRefreshing: false, error: nil
        )
        #expect(state == .empty)
    }
}
