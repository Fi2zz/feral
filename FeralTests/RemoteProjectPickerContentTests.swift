import CoreGraphics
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

@Suite("项目选择弹窗刷新")
@MainActor
struct RemoteProjectPickerRefreshTests {
    @Test("刷新开始时进入刷新态，加载结束后退出")
    func refreshSetsRefreshingAroundLoad() async {
        var isRefreshing = false
        var refreshingWhileLoading = false

        await RemoteProjectPickerRefresh.run(
            connected: true,
            load: { refreshingWhileLoading = isRefreshing },
            setRefreshing: { isRefreshing = $0 }
        )

        #expect(refreshingWhileLoading)
        #expect(!isRefreshing)
    }

    @Test("未连接时不加载并结束刷新态")
    func disconnectedRefreshClearsRefreshing() async {
        var isRefreshing = true
        var didLoad = false

        await RemoteProjectPickerRefresh.run(
            connected: false,
            load: { didLoad = true },
            setRefreshing: { isRefreshing = $0 }
        )

        #expect(!didLoad)
        #expect(!isRefreshing)
    }
}

@Suite("项目菜单浮层落点")
struct RemoteProjectMenuLayoutTests {
    @Test("从右上角按钮下方弹出：右缘对齐按钮且不超出屏幕左右边距")
    func belowTopRightAnchorClampsInsideScreen() {
        let origin = RemoteProjectMenuLayout.belowAnchorOrigin(
            containerWidth: 393, anchorMaxX: 370, anchorMaxY: 120
        )
        #expect(origin.x == 90)
        #expect(origin.y == 128)

        let narrow = RemoteProjectMenuLayout.belowAnchorOrigin(
            containerWidth: 300, anchorMaxX: 295, anchorMaxY: 100
        )
        #expect(narrow.x == 20)
        #expect(narrow.x + RemoteProjectMenuLayout.cardWidth(in: 300) <= 288)

        let clampedLeft = RemoteProjectMenuLayout.belowAnchorOrigin(
            containerWidth: 393, anchorMaxX: 20, anchorMaxY: 100
        )
        #expect(clampedLeft.x == 12)
    }
}
