import AppKit
import XCTest
@testable import Splex

@MainActor
final class BotTaskStatusTests: XCTestCase {
    func testBotStatusReplacesAgentHintAndTaskIsFilteredFromAttention() async throws {
        let f = try await BotWorkFixture()
        let ordinary = try await f.tasks.createBotTask(repository: f.repository.path, name: "一般任務",
                                                       prompt: "模擬", botName: "暫時")
        f.tasks.clearOrphanedBotNames(keeping: [])
        let taskID = try await f.tasks.createBotTask(repository: f.repository.path, name: "小組任務",
                                                     prompt: "模擬", botName: "主程")
        let work = BotWorkTestSupport.work(.developing, in: f.group.id, taskID: taskID)
        f.center.updateWorks { $0.append(work) }
        let controller = try groupWindow(f)
        let window = try XCTUnwrap(controller.window)
        f.workspaces.selectWorkspace(try XCTUnwrap(f.tasks.task(taskID)?.workspaceID))
        let menu = controller.attentionMenu
        menu.menuNeedsUpdate(menu.menu)
        XCTAssertEqual(menu.menu.items.compactMap { ($0.representedObject as? AttentionInbox.TaskItem)?.taskID }, [ordinary])

        let bar = try XCTUnwrap(botViews(TaskBarView.self, in: window.contentView).first)
        for (state, text) in [(BotWork.State.developing, "開發中"), (.reviewing, "審查中"),
                              (.needsAttention, "需要你"), (.awaitingDecision, "等你決定")] {
            f.center.updateWorks { $0[0].state = state }
            let labels = botViews(NSTextField.self, in: bar)
            XCTAssertTrue(labels.contains { !$0.isHidden && $0.stringValue == "主程 \(text)" })
            XCTAssertTrue(labels.contains { $0.toolTip?.contains("由 主程 執行") == true })
            XCTAssertFalse(labels.contains { !$0.isHidden && $0.stringValue.contains("可以審閱") })
        }
        XCTAssertTrue(botViews(NSButton.self, in: window.contentView).contains {
            $0.accessibilityLabel()?.contains("測試小組") == true && $0.accessibilityLabel()?.contains("需要你 1") == true
        })
    }
}
