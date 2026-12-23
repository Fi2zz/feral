import Testing
@testable import KimiKit

@Suite("KimiSwarmCommand 本地斜杠命令解析")
struct KimiSwarmCommandLogicTests {
    @Test("解析 /swarm、on/off、/swarm 任务与非法前缀（迁移 Feral 用例）")
    func parsesCommands() {
        #expect(KimiSwarmCommand.parse("/swarm") == .toggle)
        #expect(KimiSwarmCommand.parse("  /swarm  ") == .toggle)
        #expect(KimiSwarmCommand.parse("/swarm ON") == .enable)
        #expect(KimiSwarmCommand.parse("/swarm on") == .enable)
        #expect(KimiSwarmCommand.parse("/swarm off") == .disable)
        #expect(KimiSwarmCommand.parse("/swarm OFF") == .disable)
        #expect(KimiSwarmCommand.parse("/swarm 派发两个 agent") == .run("派发两个 agent"))
        #expect(KimiSwarmCommand.parse("/swarmx") == nil)
        #expect(KimiSwarmCommand.parse("/swarmfoo on") == nil)
        #expect(KimiSwarmCommand.parse("普通文本 /swarm") == nil)
        #expect(KimiSwarmCommand.parse("") == nil)
        #expect(KimiSwarmCommand.parse("/swarm mode") == .run("mode"))
    }

    @Test("开关布尔便利映射")
    func enabledValue() {
        #expect(KimiSwarmCommand.enable.enabledValue == true)
        #expect(KimiSwarmCommand.disable.enabledValue == false)
        #expect(KimiSwarmCommand.toggle.enabledValue == nil)
        #expect(KimiSwarmCommand.run("x").enabledValue == nil)
    }
}
