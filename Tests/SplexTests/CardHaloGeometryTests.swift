import AppKit
import XCTest
@testable import Splex

@MainActor
final class CardHaloGeometryTests: XCTestCase {
    func testPaneHaloExpandsAcrossGapAndStaysBelowNewPanes() throws {
        let area = TerminalAreaView(frame: NSRect(x: 0, y: 0, width: 540, height: 300))
        area.increasesContrast = false
        area.paneBackground = NSColor(srgbRed: 0.05, green: 0.05, blue: 0.05, alpha: 1)
        let active = PaneID()
        let second = PaneID()
        let third = PaneID()
        let two = SplitTree(pane: active).inserting(second, beside: active, at: .right)
        let three = two.inserting(third, beside: second, at: .down)
        for tree in [two, three] {
            let header = PaneHeader(title: "終端機", status: .running, codingAgent: nil,
                                    directory: "~", isZoomed: false, canZoom: true)
            let headers = Dictionary(uniqueKeysWithValues: tree.paneIDs.map { ($0, header) })
            area.display(layout: tree, panes: [:], headers: headers, activePane: active, isLive: { _ in false })

            let haloView = try XCTUnwrap(area.subviews.compactMap { $0 as? AccentHaloView }.first)
            let activeFrame = try XCTUnwrap(tree.layout(in: area.bounds.insetBy(dx: 8, dy: 8), dividerThickness: 8)
                .paneFrames[active])
            XCTAssertTrue(area.subviews.first === haloView)
            XCTAssertEqual(area.subviews.compactMap { $0 as? AccentHaloView }.count, 1)
            XCTAssertEqual(haloView.cardFrame, activeFrame)
            XCTAssertEqual(haloView.frame, activeFrame.insetBy(dx: -16, dy: -16).intersection(area.bounds))
            let haloLayer = try XCTUnwrap(haloView.layer?.sublayers?.first)
            XCTAssertEqual(haloLayer.shadowRadius, 8)
            XCTAssertEqual(haloLayer.shadowOpacity, 0.20)
            XCTAssertNotNil(haloLayer.shadowPath)
        }
    }

    func testPaneHaloMaskExcludesCardInteriorsAndKeepsTheGap() throws {
        let area = TerminalAreaView(frame: NSRect(x: 0, y: 0, width: 540, height: 300))
        area.increasesContrast = false
        area.paneBackground = NSColor(srgbRed: 0.05, green: 0.05, blue: 0.05, alpha: 0.5)
        let active = PaneID()
        let neighbor = PaneID()
        let tree = SplitTree(pane: active).inserting(neighbor, beside: active, at: .right)
        let header = PaneHeader(title: "終端機", status: .running, codingAgent: nil,
                                directory: "~", isZoomed: false, canZoom: true)
        let headers = [active: header, neighbor: header]
        area.display(layout: tree, panes: [:], headers: headers, activePane: active, isLive: { _ in false })

        let haloView = try XCTUnwrap(area.subviews.first as? AccentHaloView)
        let mask = try XCTUnwrap(haloView.layer?.mask as? CAShapeLayer)
        let path = try XCTUnwrap(mask.path)
        XCTAssertEqual(mask.fillRule, .evenOdd)
        let frames = tree.layout(in: area.bounds.insetBy(dx: PaneCard.gap, dy: PaneCard.gap),
                                 dividerThickness: PaneCard.gap).paneFrames
        let left = try XCTUnwrap(frames[active])
        let right = try XCTUnwrap(frames[neighbor])
        func showsHalo(at point: CGPoint) -> Bool {
            let inHalo = haloView.convert(point, from: area)
            let inMask = CGPoint(x: inHalo.x - mask.frame.minX + mask.bounds.minX,
                                 y: inHalo.y - mask.frame.minY + mask.bounds.minY)
            return path.contains(inMask, using: .evenOdd)
        }
        XCTAssertFalse(showsHalo(at: CGPoint(x: left.maxX - 2, y: left.midY)))
        XCTAssertFalse(showsHalo(at: CGPoint(x: right.minX + 2, y: right.midY)))
        XCTAssertTrue(showsHalo(at: CGPoint(x: (left.maxX + right.minX) / 2, y: left.midY)))
        XCTAssertTrue(showsHalo(at: CGPoint(x: left.maxX - 0.25, y: left.minY + 0.25)), "圓角外仍可繪製")

        area.paneBackground = NSColor(srgbRed: 0.95, green: 0.95, blue: 0.95, alpha: 0.5)
        area.display(layout: tree, panes: [:], headers: headers, activePane: active, isLive: { _ in false })
        XCTAssertNil(haloView.layer?.mask, "淺色外圈沿用原本的形狀")
    }

    func testInspectorHaloFollowsActiveCardAfterCardHeightAndPositionChange() throws {
        let workbench = AgentWorkbenchView(frame: NSRect(x: 0, y: 0, width: 290, height: 800))
        workbench.increasesContrast = false
        workbench.appearance = NSAppearance(named: .darkAqua)
        let now = Date(timeIntervalSince1970: 1_792_000_100)
        let upper = SessionID()
        let active = SessionID()
        let lower = SessionID()
        let shortAnswer = "短答案"
        let longAnswer = String(repeating: "這是讓卡片增加高度的測試句子。", count: 8)
        func summary(_ id: SessionID, answer: String) -> AgentPaneSummary {
            let activity = AgentActivity(sessionId: "fixture", status: .busy, statusChangedAt: now,
                                         lastAnswer: answer, subagents: [])
            return AgentPaneSummary(sessionID: id, tabNumber: 1, title: "Claude", codingAgent: .claude,
                                    status: .running, notice: nil, activity: activity, isActive: id == active)
        }
        workbench.show([summary(upper, answer: shortAnswer), summary(active, answer: shortAnswer),
                        summary(lower, answer: longAnswer)], now: now)
        workbench.layoutSubtreeIfNeeded()
        let haloView = try XCTUnwrap(workbench.subviews.first as? AccentHaloView)
        let card = try XCTUnwrap(workbench.cards.first { $0.summary?.isActive == true })
        let original = card.convert(card.bounds, to: workbench)
        XCTAssertEqual(haloView.cardFrame, original)

        workbench.show([summary(upper, answer: longAnswer), summary(active, answer: shortAnswer),
                        summary(lower, answer: shortAnswer)], now: now)
        workbench.layoutSubtreeIfNeeded()
        let moved = card.convert(card.bounds, to: workbench)
        XCTAssertEqual(moved.height, original.height)
        XCTAssertNotEqual(moved.minY, original.minY)
        XCTAssertEqual(haloView.cardFrame, moved)

        workbench.show([summary(upper, answer: shortAnswer), summary(active, answer: longAnswer),
                        summary(lower, answer: shortAnswer)], now: now)
        workbench.layoutSubtreeIfNeeded()

        let resized = card.convert(card.bounds, to: workbench)
        XCTAssertTrue(workbench.cards[1] === card)
        XCTAssertGreaterThan(resized.height, original.height)
        XCTAssertEqual(haloView.cardFrame, resized)
        XCTAssertEqual(haloView.frame, resized.insetBy(dx: -12, dy: -12).intersection(workbench.bounds))
        XCTAssertFalse(haloView.isHidden)
        let haloLayer = try XCTUnwrap(haloView.layer?.sublayers?.first)
        XCTAssertEqual(haloLayer.shadowRadius, 6)
        XCTAssertEqual(haloLayer.shadowOpacity, 0.14)
        XCTAssertNotNil(haloLayer.shadowPath)

        let scroll = try XCTUnwrap(descendant(NSScrollView.self, in: workbench))
        let document = try XCTUnwrap(scroll.documentView)
        workbench.frame.size.height = 110
        workbench.layoutSubtreeIfNeeded()
        let cardInDocument = card.convert(card.bounds, to: document)
        XCTAssertTrue(scroll.documentVisibleRect.intersects(cardInDocument))
        XCTAssertFalse(scroll.documentVisibleRect.contains(cardInDocument))
        XCTAssertTrue(haloView.isHidden, "卡片部分滑出捲動區時只留下外框")

        workbench.frame.size.height = 800
        workbench.layoutSubtreeIfNeeded()
        XCTAssertFalse(haloView.isHidden, "卡片重新完整可見時恢復光暈")
        XCTAssertEqual(haloView.cardFrame, card.convert(card.bounds, to: workbench))
    }

    func testCollapsedGroupRingStopsBeforeNeighboringRows() throws {
        let group = ProjectModel(id: ProjectID(), name: "群組", rootDirectory: "/work/group")
        var document = WorkspaceDocument()
        document.projects = [group]
        let manager = WorkspaceManager(document: document,
                                       sessions: TerminalSessionManager(engine: FakeTerminalEngine()),
                                       autosaver: nil, directoryExists: { _ in true }, locateConversation: { _ in nil })
        _ = try manager.createWorkspace(name: "前一列", workingDirectory: "/work/before", linkToProject: false)
        let selected = try manager.createWorkspace(name: "成員一", workingDirectory: group.rootDirectory,
                                                   linkToProject: false, projectID: group.id)
        _ = try manager.createWorkspace(name: "成員二", workingDirectory: group.rootDirectory,
                                        linkToProject: false, projectID: group.id)
        _ = try manager.createWorkspace(name: "後一列", workingDirectory: "/work/after", linkToProject: false)
        manager.selectWorkspace(selected)
        manager.setGroupCollapsed(group.id, true)

        let sidebar = WorkspaceSidebarViewController(manager: manager)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 260, height: 440), styleMask: [.borderless],
                              backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        defer { window.orderOut(nil) }
        window.contentViewController = sidebar
        window.setContentSize(NSSize(width: 260, height: 440))
        sidebar.view.appearance = NSAppearance(named: .aqua)
        let table = try XCTUnwrap(descendant(SidebarTableView.self, in: sidebar.view))
        table.increasesContrast = false
        sidebar.reload()
        sidebar.view.layoutSubtreeIfNeeded()

        let row = try XCTUnwrap(table.rowView(atRow: 1, makeIfNecessary: true) as? SidebarTableRowView)
        XCTAssertTrue(row.view(atColumn: 0) is SidebarGroupRowView)
        let halo = try XCTUnwrap(table.subviews.first as? AccentHaloView)
        let haloLayer = try XCTUnwrap(halo.layer?.sublayers?.first)
        let ring = try XCTUnwrap(haloLayer.sublayers?.first as? CAShapeLayer)
        let path = try XCTUnwrap(ring.path).boundingBox
        let cardBounds = halo.convert(halo.cardFrame, from: table)
        // 收合群組只有 2pt 列內留白。群組上下的分隔留白不算在卡片可用範圍裡。
        XCTAssertEqual(cardBounds.minY - path.minY, 2, accuracy: 0.01)
        XCTAssertEqual(path.maxY - cardBounds.maxY, 2, accuracy: 0.01)

        table.appearance = NSAppearance(named: .darkAqua)
        XCTAssertNil(ring.path)
        XCTAssertEqual(haloLayer.shadowRadius, 8, "側欄左右留白與群組內縮都不縮小深色光暈")
        XCTAssertEqual(haloLayer.shadowOpacity, 0.12)
        XCTAssertNotNil(haloLayer.shadowPath)
    }

    private func descendant<View: NSView>(_ type: View.Type, in parent: NSView) -> View? {
        for child in parent.subviews {
            if let match = child as? View ?? descendant(type, in: child) { return match }
        }
        return nil
    }
}
