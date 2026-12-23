import Foundation
import Testing
import KimiKit

@Suite("K6 KimiSessionListReducer 会话列表状态机")
struct KimiSessionListReducerTests {
    @Test("applySessions 派生 active/background 集合并按 updatedAt 降序稳定排序")
    func applySessionsSortingAndSets() {
        var r = KimiSessionListReducer()
        r.selectedSessionID = "s2"
        let now = Date(timeIntervalSince1970: 1_000_000)
        let list = [
            KimiSession(id: "s1", title: "s1", updatedAt: now, activity: "turn"),
            KimiSession(id: "s2", title: "s2", updatedAt: now.addingTimeInterval(-10), activity: "background"),
            KimiSession(id: "s3", title: "s3", updatedAt: now.addingTimeInterval(50), activity: "idle"),
            KimiSession(id: "s4", title: "s4", updatedAt: nil, activity: nil),
        ]
        r.applySessions(list)
        #expect(r.sessions.map(\.id) == ["s3", "s1", "s2", "s4"])
        #expect(r.activeSessionIDs == Set(["s1"]))
        #expect(r.backgroundSessionIDs == Set(["s2"]))
        #expect(r.selectedSessionID == "s2")

        // init(sessions:) 也立即派生集合
        let initR = KimiSessionListReducer(sessions: list, selectedSessionID: "s1")
        #expect(initR.activeSessionIDs == Set(["s1"]))
        #expect(initR.backgroundSessionIDs == Set(["s2"]))
        #expect(initR.selectedSessionID == "s1")
    }

    @Test("session 全局事件行级 upsert/delete/archived/restored，不误清 activeSessionIDs")
    func sessionEventsRowLevel() {
        var r = KimiSessionListReducer()
        let now = Date(timeIntervalSince1970: 2_000_000)
        r.applySessions([
            KimiSession(id: "s1", title: "旧标题", updatedAt: now, activity: "turn"),
            KimiSession(id: "s2", title: "另一个运行中", updatedAt: now, activity: "turn"),
            KimiSession(id: "s3", title: "空闲", updatedAt: now, activity: "idle"),
        ])

        let updated = KimiSession(id: "s1", title: "新标题", updatedAt: now, activity: "turn")
        let e1 = r.applyGlobalFrame(.sessionEvent(change: "updated", session: updated))
        #expect(r.sessions.count == 3)
        #expect(r.sessions.first { $0.id == "s1" }?.title == "新标题")
        #expect(r.activeSessionIDs == Set(["s1", "s2"]), "单行更新绝不清空其它 activeSessionIDs")
        #expect(e1.contains(.upserted(updated)))
        // 确认不含任何要求全量 refresh 的 effect（类型本身只有行级/偏好效果）
        #expect(e1.count == 1)

        // activity 变 background：从 active 移到 background 集合
        let bg = KimiSession(id: "s1", title: "新标题", updatedAt: now, activity: "background")
        _ = r.applyGlobalFrame(.sessionEvent(change: "updated", session: bg))
        #expect(r.activeSessionIDs == Set(["s2"]))
        #expect(r.backgroundSessionIDs == Set(["s1"]))

        // created 新行
        let created = KimiSession(id: "s4", title: "新建", updatedAt: now.addingTimeInterval(10), activity: "idle")
        let ec = r.applyGlobalFrame(.sessionEvent(change: "created", session: created))
        #expect(r.sessions.count == 4)
        #expect(ec.contains(.upserted(created)))

        // archived / restored 尊重 archived 布尔并在 nil 时按 change 补齐
        let arch = KimiSession(id: "s4", title: "新建", updatedAt: now, activity: "idle", archived: nil)
        _ = r.applyGlobalFrame(.sessionEvent(change: "archived", session: arch))
        #expect(r.sessions.first { $0.id == "s4" }?.archived == true)

        let restoreExplicit = KimiSession(id: "s4", title: "新建", updatedAt: now, activity: "idle", archived: false)
        _ = r.applyGlobalFrame(.sessionEvent(change: "restored", session: restoreExplicit))
        #expect(r.sessions.first { $0.id == "s4" }?.archived == false)

        let restoreNil = KimiSession(id: "s4", title: "新建", updatedAt: now, activity: "idle", archived: nil)
        _ = r.applyGlobalFrame(.sessionEvent(change: "archived", session: KimiSession(id: "s4", title: "新建", activity: "idle", archived: true)))
        _ = r.applyGlobalFrame(.sessionEvent(change: "restored", session: restoreNil))
        #expect(r.sessions.first { $0.id == "s4" }?.archived == false)

        // deleted 移除并发出 .removed
        let ed = r.applyGlobalFrame(.sessionEvent(change: "deleted", session: KimiSession(id: "s2", title: "", activity: "turn")))
        #expect(!r.sessions.contains { $0.id == "s2" })
        #expect(!r.activeSessionIDs.contains("s2"))
        #expect(ed.contains(.removed("s2")))
    }

    @Test("invalidated(models) 与 ui_preferences 事件发出对应 effect；非全局帧返回空")
    func invalidatedAndUIPrefs() {
        var r = KimiSessionListReducer()
        #expect(r.applyGlobalFrame(.invalidated(kind: "models")) == [.modelsInvalidated])
        #expect(r.applyGlobalFrame(.invalidated(kind: "plugins")).isEmpty)

        let changed: [String: JSONValue] = ["sidebar.pinned_sessions": .array([.string("s1")])]
        let e = r.applyGlobalFrame(.uiPreferences(revision: 42, changed: changed, clientID: "client-x"))
        #expect(e.count == 1)
        #expect(e == [.uiPreferencesChanged(revision: 42, changed: changed, clientID: "client-x")])

        #expect(r.applyGlobalFrame(.ping).isEmpty)
        #expect(r.applyGlobalFrame(.todo(sessionID: "s1", agentID: "main", items: [])).isEmpty)
    }
}
