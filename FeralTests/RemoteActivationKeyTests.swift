import Testing

@testable import Feral

@Suite("远程激活键")
struct RemoteActivationKeyTests {
    @Test("store 从 nil 变出来时激活键变化，任务会重新连接")
    func storeArrivalChangesKey() {
        let before = RemoteComputerRootView.ActivationKey(active: true, serverID: nil)
        let after = RemoteComputerRootView.ActivationKey(active: true, serverID: "a")
        #expect(before != after)
    }

    @Test("切换电脑时激活键变化")
    func serverChangeChangesKey() {
        #expect(
            RemoteComputerRootView.ActivationKey(active: true, serverID: "a")
                != RemoteComputerRootView.ActivationKey(active: true, serverID: "b")
        )
    }

    @Test("切到 Chat 时激活键变化，连接会挂起")
    func deactivationChangesKey() {
        #expect(
            RemoteComputerRootView.ActivationKey(active: true, serverID: "a")
                != RemoteComputerRootView.ActivationKey(active: false, serverID: "a")
        )
    }
}
