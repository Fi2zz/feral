import Foundation
import Testing

@testable import Feral

@Suite("远程事件流看门狗")
struct RemoteStreamWatchdogTests {
    @Test("没有活动超过超时才算 stale")
    func staleAfterTimeout() {
        var activity = RemoteStreamActivity(
            lastActivity: Date(timeIntervalSince1970: 0),
            timeout: 45
        )
        #expect(!activity.isStale(now: Date(timeIntervalSince1970: 44)))
        #expect(activity.isStale(now: Date(timeIntervalSince1970: 46)))

        activity.note(Date(timeIntervalSince1970: 100))
        #expect(!activity.isStale(now: Date(timeIntervalSince1970: 140)))
        #expect(activity.isStale(now: Date(timeIntervalSince1970: 150)))
    }
}
