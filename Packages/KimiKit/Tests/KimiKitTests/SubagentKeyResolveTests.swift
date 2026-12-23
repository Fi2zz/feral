import Testing
@testable import KimiKit

@Test func resolveScopeNeverLeavesSeparatorInSessionID() {
    #expect(KimiSubagentKey.resolveScope("s") .sessionID == "s")
    let plain = KimiSubagentKey.resolveScope("s")
    #expect(plain.agentID == "main")
    let mainScoped = KimiSubagentKey.resolveScope("s::main")
    #expect(mainScoped.sessionID == "s")
    #expect(mainScoped.agentID == "main")
    let sub = KimiSubagentKey.resolveScope("s::agent-1")
    #expect(sub.sessionID == "s")
    #expect(sub.agentID == "agent-1")
    for input in ["s", "s::main", "s::agent-1"] {
        #expect(!KimiSubagentKey.resolveScope(input).sessionID.contains("::"))
    }
}
