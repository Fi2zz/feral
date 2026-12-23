import Foundation
import Testing
@testable import KimiKit

@Suite("KimiKit Core 基础：JSONValue / Date / SubagentKey / Version")
struct CoreBasicsTests {
    @Test("JSONValue 解码基本类型并区分 Bool 与 Number")
    func jsonValueDecoding() throws {
        let data = Data(#"""
        {"s":"hi","i":42,"d":1.5,"t":true,"f":false,"n":null,"a":[1,"x",false],"o":{"k":"v"}}
        """#.utf8)
        let value = try JSONDecoder().decode(JSONValue.self, from: data)
        #expect(value["s"]?.stringValue == "hi")
        #expect(value["i"]?.intValue == 42)
        #expect(value["i"]?.doubleValue == 42.0)
        #expect(value["d"]?.doubleValue == 1.5)
        #expect(value["t"]?.boolValue == true)
        #expect(value["f"]?.boolValue == false)
        #expect(value["t"]?.intValue == nil)
        #expect(value["i"]?.boolValue == nil)
        #expect(value["n"] == .null)
        #expect(value["n"]?.stringValue == nil)
        #expect(value["a"] == .array([.number(1), .string("x"), .bool(false)]))
        #expect(value["o"]?["k"]?.stringValue == "v")
        #expect(value["missing"] == nil)
        #expect(value.stringValue == nil)
    }

    @Test("JSONValue toAny 生成 Foundation 容器且布尔保持 NSNumber bool")
    func jsonValueToAny() throws {
        let value: JSONValue = .object([
            "flag": .bool(true),
            "num": .number(3),
            "items": .array([.string("a"), .null]),
            "nested": .object(["x": .number(2.5)]),
        ])
        let any = value.toAny()
        #expect(JSONSerialization.isValidJSONObject(any))
        let dict = try #require(any as? [String: Any])
        let flag = try #require(dict["flag"] as? NSNumber)
        #expect(CFGetTypeID(flag) == CFBooleanGetTypeID())
        let num = try #require(dict["num"] as? NSNumber)
        #expect(CFGetTypeID(num) != CFBooleanGetTypeID())
        let array = try #require(dict["items"] as? [Any])
        #expect(array.count == 2)
        #expect(array[1] is NSNull)

        let roundTrip = try JSONSerialization.data(withJSONObject: any)
        let decoded = try JSONDecoder().decode(JSONValue.self, from: roundTrip)
        #expect(decoded == value)
    }

    @Test("JSONValue Codable 往返保持相等")
    func jsonValueRoundTrip() throws {
        let original: JSONValue = .array([.string("s"), .number(-0.25), .bool(false), .null, .object(["a": .array([])])])
        let data = try JSONEncoder().encode(original)
        let decoded = try JSONDecoder().decode(JSONValue.self, from: data)
        #expect(decoded == original)
    }

    @Test("KimiDate 兼容毫秒、无毫秒、多时区偏移与长小数秒")
    func dateParsing() {
        let plain = KimiDate.parse("2026-12-23T08:00:00Z")
        let millis = KimiDate.parse("2026-12-23T08:00:00.000Z")
        #expect(plain != nil)
        #expect(plain == millis)

        let exact = KimiDate.parse("2026-12-23T08:00:00.250Z")
        let expected = plain?.addingTimeInterval(0.25)
        #expect(exact != nil)
        if let exact, let expected {
            #expect(abs(exact.timeIntervalSince1970 - expected.timeIntervalSince1970) < 0.0001)
        }

        let offset = KimiDate.parse("2026-12-23T16:00:00+08:00")
        #expect(offset == plain)
        let compactOffset = KimiDate.parse("2026-12-23T16:00:00+0800")
        #expect(compactOffset == plain)
        let micros = KimiDate.parse("2026-12-23T08:00:00.123456Z")
        #expect(micros != nil)
        if let micros, let plain {
            #expect(abs(micros.timeIntervalSince1970 - (plain.timeIntervalSince1970 + 0.123456)) < 0.001)
        }

        #expect(KimiDate.parse(nil) == nil)
        #expect(KimiDate.parse("") == nil)
        #expect(KimiDate.parse("   ") == nil)
        #expect(KimiDate.parse("not-a-date") == nil)
        #expect(KimiDate.optional("2026-12-23T08:00:00Z") == plain)
    }

    @Test("KimiDate format 输出 UTC 毫秒 ISO8601 并可往返解析")
    func dateFormatting() throws {
        let base = try #require(KimiDate.parse("2026-12-23T08:00:00.123Z"))
        #expect(KimiDate.format(base) == "2026-12-23T08:00:00.123Z")
        #expect(KimiDate.string(base) == "2026-12-23T08:00:00.123Z")
        #expect(KimiDate.parse(KimiDate.format(base)) == base)
    }

    @Test("KimiSubagentKey scopeKey、parse 与 main 兼容行为")
    func subagentKeys() {
        #expect(KimiSubagentKey.make(sessionID: "s1", agentID: "agent-9") == "s1::agent-9")
        let parsed = KimiSubagentKey.parse("s1::agent-9")
        #expect(parsed?.sessionID == "s1")
        #expect(parsed?.agentID == "agent-9")
        #expect(KimiSubagentKey.parse("plain") == nil)
        #expect(KimiSubagentKey.parse("") == nil)
        #expect(KimiSubagentKey.parse("::agent") == nil)
        #expect(KimiSubagentKey.parse("s1::") == nil)

        #expect(KimiSubagentKey.scopeKey(sessionID: "s1", agentID: "main") == "s1")
        #expect(KimiSubagentKey.scopeKey(sessionID: "s1", agentID: nil) == "s1")
        #expect(KimiSubagentKey.scopeKey(sessionID: "s1", agentID: "") == "s1")
        #expect(KimiSubagentKey.scopeKey(sessionID: "s1", agentID: "a2") == "s1::a2")

        #expect(KimiSubagentKey.mainAgentID(nil))
        #expect(KimiSubagentKey.mainAgentID("main"))
        #expect(!KimiSubagentKey.mainAgentID("child"))

        // Plan K1 明确 parse 只返回非 main 子代理作用域
        #expect(KimiSubagentKey.parse("s1::main") == nil)
        // 与 Feral 一致按最后一个 "::" 拆分，sessionID 本身可含 "::"
        let nested = KimiSubagentKey.parse("root::ns::child")
        #expect(nested?.sessionID == "root::ns")
        #expect(nested?.agentID == "child")
    }

    @Test("KimiVersion 解析前缀、两段/三段、后缀与拒绝非法串")
    func versionParsing() {
        #expect(KimiVersion("2.10.2") == KimiVersion(major: 2, minor: 10, patch: 2))
        #expect(KimiVersion("v2.11.0") == KimiVersion(major: 2, minor: 11, patch: 0))
        #expect(KimiVersion("  2.8  ") == KimiVersion(major: 2, minor: 8, patch: 0))
        #expect(KimiVersion("2.10.2-canary.4") == KimiVersion(major: 2, minor: 10, patch: 2))
        #expect(KimiVersion("2.9.1-rc.1+build5") == KimiVersion(major: 2, minor: 9, patch: 1))

        #expect(KimiVersion("") == nil)
        #expect(KimiVersion("v") == nil)
        #expect(KimiVersion("2") == nil)
        #expect(KimiVersion("2.x") == nil)
        #expect(KimiVersion("2.10.") == nil)
        #expect(KimiVersion("abc") == nil)
        #expect(KimiVersion("-2.10") == nil)
    }

    @Test("KimiVersion 数值比较与 atLeast 边界")
    func versionComparison() {
        #expect(KimiVersion("2.10.2")! > KimiVersion("2.7")!)
        #expect(KimiVersion("2.10.2")! > KimiVersion("2.10.1")!)
        #expect(KimiVersion("2.10.0")! < KimiVersion("2.10.1")!)
        #expect(KimiVersion("2.11.0")! > KimiVersion("2.10.9")!)

        let v = KimiVersion("2.10.2")!
        #expect(v.atLeast(2, 10))
        #expect(v.atLeast(2, 10, 2))
        #expect(!v.atLeast(2, 10, 3))
        #expect(!v.atLeast(2, 11))
        #expect(v.atLeast(2, 9, 99))
        #expect(!KimiVersion("2.10.1")!.atLeast(2, 10, 2))
    }
}
