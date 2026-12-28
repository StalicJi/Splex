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
                        let glyphParent = try XCTUnwrap(glyph.superview)
                        let glyphAlignment = glyphParent.convert(glyph.alignmentRect(forFrame: glyph.frame), to: sidebar)
                        XCTAssertTrue(frame(ring).contains(glyphAlignment))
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

    func testSidebarPaintedStatusesAreCenteredInFourteenPointDiscsAtBothScales() throws {
        let scene = try DepartmentWindowFixture(issues: makeIssueListDoubles())
        defer { scene.close() }
        let split = try XCTUnwrap(scene.window.contentViewController as? NSSplitViewController)
        let sidebar = try XCTUnwrap(scene.views(DepartmentSidebarView.self).first)
        let department = scene.departments[0]
        let unknown = StatusIndicator(token: "UNKNOWN", symbolName: "questionmark.circle", spokenName: "狀態未知", tone: .exited)
        let indicators = [SessionStatus.waiting.indicator, SessionStatus.running.indicator, SessionStatus.idle.indicator,
                          DepartmentViews.pause, SessionStatus.exited.indicator, unknown]
        scene.window.alphaValue = 0
        scene.window.orderBack(nil)
        split.splitView.setPosition(220, ofDividerAt: 0)
        for appearance: NSAppearance.Name in [.darkAqua, .aqua] {
            scene.window.appearance = NSAppearance(named: appearance)
            for selected in [nil, department.id] {
                for indicator in indicators {
                    let item = DepartmentSidebarItem(department: department, indicator: indicator, summary: "狀態", pending: false)
                    sidebar.configure([item], selected: selected, allPaused: false, canAdd: false)
                    scene.window.layoutIfNeeded()
                    let row = try XCTUnwrap(scene.views(DepartmentSidebarRow.self, in: sidebar).first)
                    row.badge.increasesContrast = false
                    row.layoutSubtreeIfNeeded()
                    let mark = try XCTUnwrap(marks(in: row, scene: scene).first)
                    let markFrame = mark.convert(mark.bounds, to: row)
                    let disc = try XCTUnwrap(row.badge.superview)
                    let discFrame = disc.convert(disc.bounds, to: row)
                    let dutyParent = try XCTUnwrap(row.duty.superview)
                    let duty = dutyParent.convert(row.duty.alignmentRect(forFrame: row.duty.frame), to: row)
                    let context = "\(appearance.rawValue) \(indicator.symbolName) 選取 \(selected != nil)"
                    XCTAssertEqual(discFrame.width, 14, accuracy: 0.01, context)
                    XCTAssertEqual(discFrame.height, 14, accuracy: 0.01, context)
                    XCTAssertEqual(discFrame.midX, markFrame.maxX - 5, accuracy: 0.01, context)
                    let lowerCornerY = row.isFlipped ? markFrame.maxY - 4 : markFrame.minY + 4
                    XCTAssertEqual(discFrame.midY, lowerCornerY, accuracy: 0.01, context)
                    let badge = row.badge
                    let glyph = try XCTUnwrap(scene.views(NSImageView.self, in: badge).first)
                    let cell = try XCTUnwrap(glyph.cell)
                    let layer = try XCTUnwrap(badge.layer)
                    scene.window.displayIfNeeded()
                    CATransaction.flush()
                    let glyphLayer = try XCTUnwrap(glyph.layer)
                    let glyphFrame = glyph.convert(glyph.bounds, to: badge)
                    for scale: CGFloat in [1, 2] {
                        let center = CGPoint(x: discFrame.midX, y: discFrame.midY)
                        let paintedDisc = try paintedBounds(of: disc, in: row, scale: scale, center: center, alpha: 0.025) {
                            NSGraphicsContext.saveGraphicsState()
                            defer { NSGraphicsContext.restoreGraphicsState() }
                            NSGraphicsContext.current = NSGraphicsContext(cgContext: $0, flipped: disc.isFlipped)
                            disc.effectiveAppearance.performAsCurrentDrawingAppearance { disc.draw(disc.bounds) }
                        }
                        // 深色柔光不是符號邊緣，淺色則計入實際畫出的外圈。
                        let alpha: CGFloat = appearance == .darkAqua ? 0.17 : 0.025
                        let painted = try paintedBounds(
                            of: badge, in: row, scale: scale, center: center, alpha: alpha
                        ) { graphics in
                            // 用點陣圖的倍率繪製原生圖示，避免把目前螢幕已取樣過的圖示再取樣。
                            for decoration in layer.sublayers ?? [] where decoration !== glyphLayer {
                                graphics.saveGState()
                                graphics.translateBy(x: decoration.frame.minX, y: decoration.frame.minY)
                                decoration.render(in: graphics)
                                graphics.restoreGState()
                            }
                            graphics.saveGState()
                            defer { graphics.restoreGState() }
                            graphics.translateBy(x: glyphFrame.minX, y: glyphFrame.minY)
                            NSGraphicsContext.saveGraphicsState()
                            defer { NSGraphicsContext.restoreGraphicsState() }
                            NSGraphicsContext.current = NSGraphicsContext(cgContext: graphics, flipped: glyph.isFlipped)
                            glyph.effectiveAppearance.performAsCurrentDrawingAppearance {
                                cell.draw(withFrame: glyph.bounds, in: glyph)
                            }
                        }
                        let label = "\(context) \(Int(scale))x"
                        XCTAssertEqual(paintedDisc.frame.width, 14, accuracy: 0.01, label)
                        XCTAssertEqual(paintedDisc.frame.height, 14, accuracy: 0.01, label)
                        XCTAssertEqual(paintedDisc.frame.midX, center.x, accuracy: 0.01, label)
                        XCTAssertEqual(paintedDisc.frame.midY, center.y, accuracy: 0.01, label)
                        func checkBadge(_ paint: (frame: CGRect, radius: CGFloat), label: String) {
                            // SF Symbol 點陣化的抗鋸齒可能讓可見邊緣偏半點。
                            XCTAssertEqual(paint.frame.midX, center.x, accuracy: 0.5, label)
                            XCTAssertEqual(paint.frame.midY, center.y, accuracy: 0.5, label)
                            XCTAssertLessThanOrEqual(paint.radius, 7 + 0.5 / scale, label)
                            XCTAssertGreaterThanOrEqual(duty.minX - paint.frame.maxX, 4, label)
                        }
                        checkBadge(painted, label: label)
                        if scale == scene.window.backingScaleFactor {
                            let native = try paintedBounds(
                                of: badge, in: row, scale: scale, center: center, alpha: alpha
                            ) { layer.render(in: $0) }
                            checkBadge(native, label: "\(label) 螢幕圖層")
                        }
                    }
                }
            }
        }
    }

    private func paintedBounds(
        of view: NSView, in row: DepartmentSidebarRow, scale: CGFloat, center: CGPoint, alpha: CGFloat,
        draw: (CGContext) -> Void
    ) throws -> (frame: CGRect, radius: CGFloat) {
        let sample = view.bounds.insetBy(dx: -8, dy: -8)
        let context = try XCTUnwrap(CGContext(
            data: nil, width: Int(sample.width * scale), height: Int(sample.height * scale),
            bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.scaleBy(x: scale, y: scale)
        context.translateBy(x: -sample.minX, y: -sample.minY)
        draw(context)
        let bitmap = NSBitmapImageRep(cgImage: try XCTUnwrap(context.makeImage()))
        var bounds = CGRect.null
        var radius: CGFloat = 0
        for y in 0..<bitmap.pixelsHigh {
            for x in 0..<bitmap.pixelsWide {
                if (bitmap.colorAt(x: x, y: y)?.alphaComponent ?? 0) > alpha {
                    let pixel = CGRect(x: sample.minX + CGFloat(x) / scale,
                                       y: sample.maxY - CGFloat(y + 1) / scale, width: 1 / scale, height: 1 / scale)
                    bounds = bounds.union(pixel)
                    let midpoint = view.convert(CGPoint(x: pixel.midX, y: pixel.midY), to: row)
                    radius = max(radius, hypot(midpoint.x - center.x, midpoint.y - center.y))
                }
            }
        }
        bounds = try XCTUnwrap(bounds.isNull ? nil : bounds, "應從點陣圖找到填色範圍")
        return (view.convert(bounds, to: row), radius)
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

    func testDecisionAndDeliveryButtonsFitMinimumWindowAndPreserveReadingPosition() throws {
        let scene = try DepartmentWindowFixture(issues: makeIssueListDoubles())
        defer { scene.close() }
        let window = scene.window
        window.alphaValue = 0
        window.orderBack(nil)
        let history = try scene.openHistory()
        let id = try XCTUnwrap(scene.center.conversations.first?.id)
        let ems = scene.departments[0].id
        let site = scene.departments[1].id
        _ = try scene.center.relayMessage(in: id, from: site, to: .user, kind: .question, body: "請核准合併")
        _ = try scene.center.send(in: id, from: .user, to: .department(ems), kind: .assignment, body: "確認送達")
        let attempt = try XCTUnwrap(try scene.center.nextDelivery(for: ems))
        try scene.center.reportDelivery(attempt.address, outcome: .unconfirmed)
        let draft = try scene.center.send(in: id, from: .user, to: .department(site), kind: .assignment, body: "遇到草稿")
        for index in 0..<15 {
            _ = try scene.center.send(in: id, from: .user, to: .department(site), kind: .assignment, body: "閱讀位置 \(index)")
        }
        var thread = try XCTUnwrap(scene.center.conversations.first { $0.id == id })
        try thread.changeMessage(draft.id) { $0.destination = .departments([site: .waiting]) }
        thread.state = .active
        history.configure(thread, allPaused: false, count: 3, pending: 1,
                          blocked: [.init(conversationID: id, messageID: draft.id, recipientID: site)],
                          visiblePanes: [site], canAddDepartment: false)

        func resize(_ size: NSSize) {
            window.setContentSize(size)
            window.layoutIfNeeded()
            history.layoutSubtreeIfNeeded()
        }
        let wide = NSSize(width: 1360, height: 600)
        resize(wide)
        let rows = history.history.arrangedSubviews
        func row(with body: String) throws -> NSView {
            try XCTUnwrap(rows.first { scene.labels(in: $0).contains(body) }, body)
        }
        let groups = [
            (row: try row(with: "請核准合併"), description: "合併和 push 只有你能核准", buttons: ["回覆", "前往終端機", "已處理"]),
            (row: try row(with: "確認送達"), description: "EMS · 沒有確認收到", buttons: ["再送一次", "當作已送達"]),
            (row: try row(with: "遇到草稿"), description: "SITE · 你在它的窗格打過字，立即送出會連那些字一起送", buttons: ["立即送出"]),
        ]
        let heights = groups.map { $0.row.bounds.height }
        func checkButtons(wrapped: Bool) throws {
            for group in groups {
                let label = try XCTUnwrap(scene.views(NSTextField.self, in: group.row).first {
                    $0.stringValue == group.description
                }, "\(group.description)；列內容 \(scene.labels(in: group.row))")
                let description = label.convert(label.bounds, to: group.row)
                var previous = CGRect.null
                for title in group.buttons {
                    let button = try scene.button(title, in: group.row)
                    let frame = button.convert(button.bounds, to: group.row)
                    XCTAssertGreaterThanOrEqual(button.bounds.width, button.intrinsicContentSize.width - 0.5, title)
                    XCTAssertTrue(group.row.bounds.contains(frame), title)
                    XCTAssertFalse(frame.intersects(previous), title)
                    if wrapped {
                        XCTAssertLessThanOrEqual(frame.maxY, description.minY, title)
                    } else {
                        XCTAssertEqual(frame.midY, description.midY, accuracy: 1, title)
                        XCTAssertGreaterThanOrEqual(frame.minX, description.maxX, title)
                    }
                    previous = frame
                }
            }
        }
        try checkButtons(wrapped: false)
        let clip = history.scroll.contentView
        let document = try XCTUnwrap(history.scroll.documentView)
        let readingRow = rows[7]
        let offset: CGFloat = 4
        func readingRowTop() -> CGFloat { readingRow.convert(readingRow.bounds, to: document).minY }
        clip.scroll(to: NSPoint(x: 0, y: readingRowTop() + offset))
        history.scroll.reflectScrolledClipView(clip)
        try scene.withWidestSidebar(in: window.minSize) { sidebar, fittedWidth in
            history.layoutSubtreeIfNeeded()
            XCTAssertEqual(window.frame.width, window.minSize.width, accuracy: 0.5)
            XCTAssertEqual(sidebar.viewController.view.bounds.width, fittedWidth, accuracy: 0.5)
            try checkButtons(wrapped: true)
            for (group, height) in zip(groups, heights) { XCTAssertGreaterThan(group.row.bounds.height, height) }
            XCTAssertEqual(clip.bounds.minY - readingRowTop(), offset, accuracy: 1)
            XCTAssertTrue(zip(rows, history.history.arrangedSubviews).allSatisfy { $0 === $1 })
            resize(wide)
            try checkButtons(wrapped: false)
            XCTAssertEqual(clip.bounds.minY - readingRowTop(), offset, accuracy: 1)
        }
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

extension DepartmentWindowFixture {
    func withWidestSidebar(in size: NSSize, _ check: (NSSplitViewItem, CGFloat) throws -> Void) throws {
        let split = try XCTUnwrap(window.contentViewController as? NSSplitViewController)
        let sidebar = try XCTUnwrap(split.splitViewItems.first)
        let width = sidebar.viewController.view.widthAnchor.constraint(equalToConstant: sidebar.maximumThickness)
        width.isActive = true
        defer { width.isActive = false }
        window.setContentSize(size)
        window.layoutIfNeeded()
        // AppKit 會放大視窗以容納主內容。等量縮回 Sidebar，取得指定寬度能容納的最寬 Sidebar。
        let excess = max(0, window.frame.width - size.width)
        width.constant = max(sidebar.minimumThickness, sidebar.maximumThickness - excess)
        window.setContentSize(size)
        window.layoutIfNeeded()
        try check(sidebar, width.constant)
    }
}
