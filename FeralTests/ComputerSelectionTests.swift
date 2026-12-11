import Foundation
import Testing

@testable import Feral

@Suite("当前电脑")
struct ComputerSelectionTests {
    private func server(_ id: String) -> RemoteServer {
        RemoteServer(id: id, name: id, url: "http://127.0.0.1:4096", token: "t")
    }

    @Test("记住的电脑还在就用它")
    func usesRemembered() {
        let a = server("a"), b = server("b")
        #expect(ComputerSelection.current(computers: [a, b], id: "b") == b)
    }

    @Test("记住的电脑没了退回第一台")
    func fallsBackToFirst() {
        let a = server("a"), b = server("b")
        #expect(ComputerSelection.current(computers: [a, b], id: "gone") == a)
    }

    @Test("一台都没有就是 nil")
    func emptyIsNil() {
        #expect(ComputerSelection.current(computers: [], id: "a") == nil)
    }
}
