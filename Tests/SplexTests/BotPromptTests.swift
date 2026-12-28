import XCTest
@testable import Splex

@MainActor
final class BotPromptTests: XCTestCase {
    func testDirectConversationExplainsWhereToDelegate() async throws {
        let fixture = try BotCenterFixture()
        let bot = try fixture.createBot()
        let prompt = BotPrompt.build(bot: bot, history: [], message: fixture.message(bot))
        XCTAssertTrue(prompt.contains("單獨對話不能派工"))
        XCTAssertTrue(prompt.contains("請使用者到小組"))
    }

    func testHistoryKeepsNewestWithinBudgetAndLabelsExternalData() async throws {
        let fixture = try BotCenterFixture()
        var bot = try fixture.createBot()
        bot.memory = "改寫過的記憶"
        let history = [
            fixture.message(bot, content: "過舊" + String(repeating: "舊", count: 19_000)),
            fixture.message(bot, state: .failed, content: "失敗內容"),
            fixture.message(bot, state: .interrupted, content: "中斷內容"),
            fixture.message(bot, content: "最近" + String(repeating: "新", count: 19_000),
                            sender: .init(id: "fixture-bot", name: "其他 Bot", kind: .bot)),
        ]
        let current = fixture.message(bot, content: "這次的訊息")
        let prompt = BotPrompt.build(bot: bot, history: history, message: current)
        let expected = ["核對專案資料", "CLAUDE.md", "AGENTS.md", "只能讀檔", "remember", "改寫過的記憶",
                        "已省略", "其他 Bot", "最近", "這次的訊息"]
        var remainder = prompt[...]
        for item in expected {
            let range = try XCTUnwrap(remainder.range(of: item), item)
            remainder = remainder[range.upperBound...]
        }
        XCTAssertTrue(prompt.contains("資料區塊"))
        XCTAssertFalse(prompt.contains("過舊"))
        XCTAssertFalse(prompt.contains("失敗內容"))
        XCTAssertFalse(prompt.contains("中斷內容"))
        XCTAssertLessThan(prompt.count, BotPrompt.historyLimit + 1_000)
    }
}
