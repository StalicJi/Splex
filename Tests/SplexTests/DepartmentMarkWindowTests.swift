import AppKit
import XCTest
@testable import Splex

@MainActor
final class DepartmentMarkWindowTests: XCTestCase {
    func testRemovedDepartmentMessageKeepsItsNameAndMarkAfterReuse() throws {
        let scene = try DepartmentWindowFixture(issues: makeIssueListDoubles())
        defer { scene.close() }
        let history = try scene.openHistory()
        let ems = scene.departments[0]
        let site = scene.departments[1]
        let old = try XCTUnwrap(scene.center.conversations.first)
        let other = try XCTUnwrap(scene.center.conversations.last)
        _ = try scene.center.relayMessage(in: old.id, from: site.id, to: .user, kind: .reply, body: "舊 SITE 的訊息")
        _ = try scene.center.relayMessage(in: other.id, from: scene.departments[2].id, to: .user,
                                          kind: .reply, body: "其他對話")
        try scene.center.removeDepartment(site.id)
        let replacement = try scene.center.createDepartment(.init(
            name: "新部門", duty: "測試", workspaceID: site.workspaceID, agentType: .codex))
        let new = try scene.center.openConversation(topic: "新對話", between: ems.id, and: replacement.id)
        _ = try scene.center.relayMessage(in: new, from: replacement.id, to: .user, kind: .reply, body: "新部門的訊息")

        for (id, name, number) in [(old.id, "SITE", 2), (other.id, "SPLEX", 3), (new, "新部門", 2)] {
            let thread = try XCTUnwrap(scene.center.conversations.first { $0.id == id })
            history.configure(thread, allPaused: false, count: 3, pending: 0,
                              blocked: [], visiblePanes: [], canAddDepartment: false)
            let row = try XCTUnwrap(history.history.arrangedSubviews.first)
            XCTAssertTrue(scene.labels(in: row).contains("\(name)  →  你"))
            XCTAssertEqual(marks(in: row, scene: scene).map { $0.identifier?.rawValue }, ["department-mark-\(number)"])
        }
    }

    func testSidebarMarksAlignWithHeadingAndLeaveRoomForLabelsAtBothWidths() throws {
        let scene = try DepartmentWindowFixture(issues: makeIssueListDoubles(), departmentCount: 6)
        defer { scene.close() }
        let split = try XCTUnwrap(scene.window.contentViewController as? NSSplitViewController)
        let sidebar = try XCTUnwrap(scene.views(DepartmentSidebarView.self).first)
        let heading = try XCTUnwrap(scene.views(NSTextField.self, in: sidebar).first { $0.stringValue == "DEPARTMENTS" })
        let unknown = StatusIndicator(token: "UNKNOWN", symbolName: "questionmark.circle", spokenName: "狀態未知", tone: .exited)
        let statuses = [SessionStatus.waiting.indicator, SessionStatus.running.indicator, SessionStatus.idle.indicator,
                        DepartmentViews.pause, SessionStatus.exited.indicator, unknown]
        let summaries = ["1 件等你", "來回 4/10", "閒置", "來回 10/10", "沒有執行", "狀態未知"]
        let items = zip(scene.departments, zip(statuses, summaries)).map { department, state in
            DepartmentSidebarItem(department: department, indicator: state.0, summary: state.1, pending: state.0 == statuses[0])
        }
        scene.window.setContentSize(NSSize(width: 1360, height: 800))
        scene.window.alphaValue = 0
        scene.window.orderBack(nil)
        for appearance: NSAppearance.Name in [.darkAqua, .aqua] {
            scene.window.appearance = NSAppearance(named: appearance)
            for width: CGFloat in [240, 220] {
                for selected in [nil, scene.departments[0].id] {
                    sidebar.configure(items, selected: selected, allPaused: false, canAdd: false)
                    split.splitView.setPosition(width, ofDividerAt: 0)
                    scene.window.layoutIfNeeded()
                    sidebar.layoutSubtreeIfNeeded()
                    XCTAssertEqual(sidebar.bounds.width, width, accuracy: 0.5)
                    let rows = scene.views(DepartmentSidebarRow.self, in: sidebar)
                    XCTAssertEqual(rows.count, items.count)
                    for (row, item) in zip(rows, items) {
                        let mark = try XCTUnwrap(marks(in: row, scene: scene).first)
                        let glyph = try XCTUnwrap(scene.views(NSImageView.self, in: row.badge).first)
                        let labels = scene.views(NSTextField.self, in: row)
                        let name = try XCTUnwrap(labels.first { $0.stringValue == item.department.name })
                        let agent = try XCTUnwrap(labels.first { $0.stringValue == item.department.agentType.rawValue })
                        func frame(_ view: NSView) -> NSRect { view.convert(view.bounds, to: sidebar) }
                        func textLeading(_ label: NSTextField) -> CGFloat {
                            label.superview?.convert(label.alignmentRect(forFrame: label.frame), to: sidebar).minX
                                ?? frame(label).minX
                        }
                        XCTAssertEqual(row.bounds.height, 52, accuracy: 0.5)
                        XCTAssertEqual(mark.bounds.size, NSSize(width: 28, height: 28))
                        XCTAssertEqual(frame(mark).minX, textLeading(heading), accuracy: 0.5)
                        XCTAssertGreaterThan(frame(glyph).midX, frame(mark).midX)
                        XCTAssertGreaterThan(frame(glyph).midY, frame(mark).minY)
                        XCTAssertLessThan(frame(glyph).midY, frame(mark).midY)
                        let ring = try XCTUnwrap(row.badge.superview)
                        XCTAssertTrue(frame(ring).contains(frame(glyph)))
                        XCTAssertLessThan(frame(ring).minY, frame(mark).minY)
                        XCTAssertGreaterThan(frame(ring).maxX, frame(mark).maxX)
                        XCTAssertEqual(row.badge.symbolName, item.indicator.symbolName)
                        XCTAssertEqual(textLeading(name), frame(mark).maxX + 8, accuracy: 0.5)
                        XCTAssertEqual(textLeading(row.duty), textLeading(name), accuracy: 0.5)
                        XCTAssertLessThanOrEqual(frame(name).maxX, frame(agent).minX)
                        XCTAssertLessThanOrEqual(frame(agent).maxX, frame(row.summary).minX)
                        for label in [name, agent, row.summary] {
                            XCTAssertGreaterThanOrEqual(label.bounds.width + 0.5, label.intrinsicContentSize.width)
                        }
                        XCTAssertEqual(row.accessibilityLabel(),
                                       "\(item.department.name)，\(item.indicator.spokenName)，\(item.summary)，\(item.department.duty)")
                        XCTAssertFalse(mark.isAccessibilityElement())
                    }
                }
            }
        }
    }

    func testHistoryAndInspectorShowMatchingMarksAndReuseExistingRows() throws {
        let scene = try DepartmentWindowFixture(issues: makeIssueListDoubles())
        defer { scene.close() }
        scene.window.setContentSize(NSSize(width: 900, height: 600))
        let history = try scene.openHistory()
        let thread = try XCTUnwrap(scene.center.conversations.first)
        let ems = scene.departments[0].id
        let site = scene.departments[1].id
        _ = try scene.center.send(in: thread.id, from: .user, to: .department(ems), kind: .assignment, body: "使用者訊息")
        _ = try scene.center.relayMessage(in: thread.id, from: ems, to: .department(site), kind: .reply, body: "EMS 訊息")
        let previousRows = history.history.arrangedSubviews
        _ = try scene.center.relayMessage(in: thread.id, from: site, to: .user, kind: .question, body: "SITE 等你決定")
        XCTAssertEqual(previousRows.count, 2)
        XCTAssertTrue(zip(previousRows, history.history.arrangedSubviews).allSatisfy { $0 === $1 })
        try scene.center.pauseConversation(thread.id)
        scene.window.layoutIfNeeded()
        let rows = history.history.arrangedSubviews
        XCTAssertEqual(rows.count, 4)
        XCTAssertTrue(scene.labels(in: rows[2]).contains("等你決定"))
        XCTAssertTrue(scene.labels(in: rows[3]).contains { $0.contains("你暫停了這段對話") })
        let bodies = try rows.prefix(3).map { row in
            try XCTUnwrap(scene.views(NSTextField.self, in: row).first { $0.identifier?.rawValue == "department-message-body" })
        }
        let leading = bodies.map { $0.convert($0.bounds, to: history).minX }
        XCTAssertEqual(leading, Array(repeating: leading[0], count: 3))
        XCTAssertTrue(marks(in: rows[0], scene: scene).isEmpty)
        for index in 1...2 {
            let mark = try XCTUnwrap(marks(in: rows[index], scene: scene).first)
            let sidebarRow = try XCTUnwrap(scene.views(DepartmentSidebarRow.self).first {
                $0.identifier?.rawValue == scene.departments[index - 1].id.description
            })
            XCTAssertEqual(mark.identifier, marks(in: sidebarRow, scene: scene).first?.identifier)
            XCTAssertEqual(mark.bounds.size, NSSize(width: 24, height: 24))
            XCTAssertFalse(mark.isAccessibilityElement())
        }

        var withoutMark = try XCTUnwrap(scene.center.conversations.first { $0.id == thread.id })
        let senderIndex = try XCTUnwrap(withoutMark.participants.firstIndex { $0.id == site })
        withoutMark.participants[senderIndex].markNumber = nil
        history.configure(withoutMark, allPaused: false, count: 3, pending: 1,
                          blocked: [], visiblePanes: [], canAddDepartment: false)
        scene.window.layoutIfNeeded()
        let updated = history.history.arrangedSubviews
        XCTAssertTrue(updated[0] === rows[0])
        XCTAssertTrue(updated[1] === rows[1])
        XCTAssertFalse(updated[2] === rows[2])
        XCTAssertTrue(updated[3] === rows[3])
        XCTAssertTrue(marks(in: updated[2], scene: scene).isEmpty)
        let unmarkedBody = try XCTUnwrap(scene.views(NSTextField.self, in: updated[2]).first {
            $0.identifier?.rawValue == "department-message-body"
        })
        XCTAssertEqual(unmarkedBody.convert(unmarkedBody.bounds, to: history).minX,
                       bodies[0].convert(bodies[0].bounds, to: history).minX, accuracy: 0.5)

        let split = try XCTUnwrap(scene.window.contentViewController as? NSSplitViewController)
        scene.window.setContentSize(NSSize(width: 1360, height: 800))
        split.splitViewItems.last?.isCollapsed = false
        try checkInspector(1, scene: scene)
        let siteRow = try XCTUnwrap(scene.views(DepartmentSidebarRow.self).first { $0.identifier?.rawValue == site.description })
        siteRow.performClick(nil)
        try checkInspector(2, scene: scene)
    }

    private func checkInspector(_ number: Int, scene: DepartmentWindowFixture) throws {
        scene.window.layoutIfNeeded()
        let inspector = try XCTUnwrap(scene.views(DepartmentInspectorView.self).first)
        let mark = try XCTUnwrap(marks(in: inspector, scene: scene).first)
        let title = try XCTUnwrap(scene.views(NSTextField.self, in: inspector).first {
            $0.stringValue == "\(scene.departments[number - 1].name) 部門"
        })
        XCTAssertEqual(mark.identifier?.rawValue, "department-mark-\(number)")
        XCTAssertEqual(mark.bounds.size, NSSize(width: 16, height: 16))
        XCTAssertLessThan(mark.convert(mark.bounds, to: inspector).maxX, title.convert(title.bounds, to: inspector).minX)
        XCTAssertFalse(mark.isAccessibilityElement())
    }

    private func marks(in root: NSView, scene: DepartmentWindowFixture) -> [NSView] {
        scene.views(NSView.self, in: root).filter { $0.identifier?.rawValue.hasPrefix("department-mark-") == true }
    }

}
