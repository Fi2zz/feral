import Foundation
import Testing

@testable import Feral

@Suite("首页模式")
struct HomeModeTests {
    @Test("默认 Chat，存了能读回来")
    func roundTrip() throws {
        let defaults = try #require(UserDefaults(suiteName: "home-mode-\(UUID().uuidString)"))
        #expect(HomeMode.load(from: defaults) == .chat)
        HomeMode.computer.save(to: defaults)
        #expect(HomeMode.load(from: defaults) == .computer)
    }

    @Test("坏值退回 Chat")
    func corruptFallsBack() throws {
        let defaults = try #require(UserDefaults(suiteName: "home-mode-\(UUID().uuidString)"))
        defaults.set("nope", forKey: HomeMode.defaultsKey)
        #expect(HomeMode.load(from: defaults) == .chat)
    }
}
