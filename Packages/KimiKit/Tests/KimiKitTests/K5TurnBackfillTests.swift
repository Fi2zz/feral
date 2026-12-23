import Foundation
import Testing
@testable import KimiKit

@Suite("K5 KimiTurn item.turnId 回填")
struct K5TurnBackfillTests {
    @Test("KimiTurn 解码时 item 缺失 turn_id 自动回填外层 turn_id，已有 turn_id 不覆盖")
    func backfillsMissingItemTurnID() throws {
        let json = """
        {
          "turn_id": "turn-outer-1",
          "ordinal": 3,
          "status": "running",
          "items": [
            {"type": "assistant_message", "item_id": "i1", "text": "缺 turn_id"},
            {"type": "assistant_message", "item_id": "i2", "turn_id": "explicit-turn", "text": "自带"},
            {"type": "tool_call", "item_id": "i3", "turn_id": null, "name": "Bash"}
          ]
        }
        """
        let turn = try JSONDecoder().decode(KimiTurn.self, from: Data(json.utf8))
        #expect(turn.turnId == "turn-outer-1")
        #expect(turn.items.count == 3)
        #expect(turn.items[0].turnId == "turn-outer-1")
        #expect(turn.items[1].turnId == "explicit-turn")
        #expect(turn.items[2].turnId == "turn-outer-1")
    }
}
