import AppKit
import XCTest
@testable import Splex

@MainActor
final class StatusLegendTests: XCTestCase {
    private func allSubviews(of view: NSView) -> [NSView] {
        view.subviews + view.subviews.flatMap { allSubviews(of: $0) }
    }

    func testLegendDrawsEveryIndicator() throws {
        let controller = StatusLegendWindowController()
        let contentView = try XCTUnwrap(controller.window?.contentView)
        let drawn = controller.badges.compactMap(\.indicator)

        for status in SessionStatus.allCases {
            XCTAssertTrue(drawn.contains(status.indicator), "缺少 \\(status.token)")
        }
        XCTAssertTrue(drawn.contains(StatusIndicator.idle))
        XCTAssertFalse(drawn.contains(Subagent.State.completed.indicator))
        XCTAssertFalse(drawn.contains(Subagent.State.stopped.indicator))

        let visibleText = allSubviews(of: contentView).compactMap { ($0 as? NSTextField)?.stringValue }.joined(separator: "\\n")
        XCTAssertTrue(visibleText.contains("Shell 停在提示字元，或 claude 閒置"), "IDLE 說明兩種閒置")
        XCTAssertFalse(visibleText.contains("主對話與子代理"))
        XCTAssertTrue(visibleText.contains("Dock 只算"))
        XCTAssertTrue(visibleText.contains("設定裡接上 Claude Code"))
    }

    func testLegendListsCheckSymbols() throws {
        let controller = StatusLegendWindowController()
        XCTAssertEqual(
            controller.checkSymbolNames, ["hourglass", "checkmark.circle", "xmark.circle.fill", "minus.circle"])
        XCTAssertTrue(controller.sectionTitles.contains("檢查"))
    }

    /// 過期是通過與失敗的修飾，不是第五類：獨立一行說明，不混在「未完成」那一列。
    func testStaleNoteHasItsOwnRow() throws {
        let controller = StatusLegendWindowController()
        let contentView = try XCTUnwrap(controller.window?.contentView)
        let texts = allSubviews(of: contentView).compactMap { ($0 as? NSTextField)?.stringValue }

        XCTAssertTrue(texts.contains("檢查被停止或 App 結束時中斷"), "\(texts)")
        XCTAssertTrue(texts.contains("（過期）"), "\(texts)")
        XCTAssertTrue(texts.contains("通過或失敗之後內容又變了，符號改灰"), "\(texts)")
        XCTAssertEqual(texts.filter { $0.contains("過期") }.count, 1, "只有獨立那一行提到過期：\(texts)")
        let staleLabel = try XCTUnwrap(allSubviews(of: contentView).compactMap { $0 as? NSTextField }
            .first { $0.stringValue == "（過期）" })
        XCTAssertLessThanOrEqual(staleLabel.intrinsicContentSize.width, StatusLegendWindowController.sampleWidth, "和符號同一欄，不被截掉")
    }

    func testLegendExplainsGroupRowAndSSHRow() throws {
        let controller = StatusLegendWindowController()
        let contentView = try XCTUnwrap(controller.window?.contentView)
        let texts = allSubviews(of: contentView).compactMap { ($0 as? NSTextField)?.stringValue }

        XCTAssertTrue(controller.sectionTitles.contains("群組與 SSH"))
        XCTAssertTrue(texts.contains("5 個"), "範例和 Sidebar 群組列的寫法一樣：\(texts)")
        let groupMeaning = try XCTUnwrap(texts.first { $0.hasPrefix("群組列") }, "\(texts)")
        XCTAssertTrue(groupMeaning.contains("右側是成員數"), groupMeaning)
        XCTAssertTrue(groupMeaning.contains("收合時整組收起"), groupMeaning)
        XCTAssertTrue(groupMeaning.contains("整組的狀態"), groupMeaning)
        XCTAssertFalse(groupMeaning.contains("編號範圍"), "群組列不再寫編號範圍：\(groupMeaning)")
        XCTAssertFalse(texts.contains { $0.contains("⌘3–7") }, "\(texts)")
        XCTAssertEqual(texts.filter { $0 == "SSH" }.count, 2, "連線中、未連線各一行：\(texts)")
        XCTAssertEqual(controller.sshSymbolNames, ["network", "network.slash"], "畫出 SSH 列的兩個連線圖示")
        XCTAssertTrue(texts.contains { $0.contains("連線中") && $0.contains("WAIT") }, "\(texts)")
        XCTAssertTrue(texts.contains { $0.contains("灰字") && $0.contains("未連線") }, "\(texts)")
    }

    func testCheckSymbolTintFollowsAppearance() throws {
        let previous = StatusBadge.palette
        defer { StatusBadge.palette = previous }
        StatusBadge.palette = ANSIPalette(
            red: NSColor(srgbRed: 1, green: 0, blue: 0, alpha: 1), green: NSColor(srgbRed: 0, green: 1, blue: 0, alpha: 1),
            yellow: .yellow, brightBlack: NSColor(srgbRed: 0.5, green: 0.5, blue: 0.5, alpha: 1))
        let controller = StatusLegendWindowController()
        let passedSymbol = try XCTUnwrap(controller.checkSymbolViews.dropFirst().first)
        passedSymbol.appearance = NSAppearance(named: .aqua)
        let light = try XCTUnwrap(passedSymbol.contentTintColor).resolvedSRGB
        passedSymbol.appearance = NSAppearance(named: .darkAqua)
        let dark = try XCTUnwrap(passedSymbol.contentTintColor).resolvedSRGB
        XCTAssertNotEqual(light, dark)
    }

    func testLegendMentionsLongCommands() throws {
        let controller = StatusLegendWindowController()
        let contentView = try XCTUnwrap(controller.window?.contentView)
        let texts = allSubviews(of: contentView).compactMap { ($0 as? NSTextField)?.stringValue }

        XCTAssertTrue(texts.contains { $0.hasPrefix("輪到你") && $0.contains("長指令結束") }, "\(texts)")
        XCTAssertTrue(texts.contains { $0.hasPrefix("失敗：啟動失敗") && $0.contains("長指令失敗") }, "\(texts)")
    }
}
