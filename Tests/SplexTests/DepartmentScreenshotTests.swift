import AppKit
import XCTest
@testable import Splex

@MainActor
final class DepartmentScreenshotTests: XCTestCase {
    func testDepartmentScreensAtFixedTwoTimesScale() throws {
        let providersKey = "SplexUsageProviders"
        let previousProviders = UserDefaults.standard.object(forKey: providersKey)
        AgentUsagePreferences.enabledProviders = [.claude, .codex]
        defer { UserDefaults.standard.set(previousProviders, forKey: providersKey) }
        let claude = try ClaudeHomeFixture()
        let codex = try CodexHomeFixture()
        defer { claude.remove(); codex.remove() }
        let usage = AgentUsageHomeFixture(home: claude.home)
        try usage.writeTitlebarUsage()
        try usage.writeTitlebarCodexUsage(percent: 10)
        let start = Date(timeIntervalSince1970: 1_792_400_000)
        let scene = try DepartmentWindowFixture(
            issues: makeIssueListDoubles(),
            agentSources: AgentSources(usage: usage.source, activity: AgentActivitySource(
                claude: ClaudeActivityReader(home: claude.home), codex: CodexActivityReader(home: codex.home))),
            inspectProcess: { AgentProcess(pid: $0, startedAt: start, workingDirectory: "/work/site") })
        defer { scene.close() }
        try scene.runAgent(scene.departments[0], pid: 4101)
        try scene.runAgent(scene.departments[1], pid: 4102)
        try scene.runAgent(scene.departments[2], pid: 4103)
        try claude.register(pid: 4101, sessionId: "ems", status: "waiting", waitingFor: "permission prompt")
        try claude.register(pid: 4103, sessionId: "splex", status: "idle")
        let rollout = try codex.addThread(id: "site", cwd: "/work/site", createdAt: start + 1, updatedAt: start + 2)
        try codex.appendRollout(rollout, [CodexHomeFixture.taskStarted(at: "2026-10-20T10:00:00.000Z")])
        let refreshed = expectation(description: "讀到三個部門的狀態")
        scene.controller.refreshAgents { refreshed.fulfill() }
        wait(for: [refreshed], timeout: 5)
        XCTAssertEqual(scene.controller.departmentPaneStatus(of: scene.center.departments[1]), .busy)
        XCTAssertEqual(scene.controller.departmentPaneStatus(of: scene.center.departments[2]), .idle)
        scene.window.setContentSize(NSSize(width: 1360, height: 800))
        scene.window.alphaValue = 0
        scene.window.orderBack(nil)
        waitUntil("假用量已排版在標題列", timeout: 5) {
            scene.window.layoutIfNeeded()
            return scene.window.toolbar?.items.contains { $0.itemIdentifier == MainWindowController.usageToolbarItem } == true
        }

        let id = try XCTUnwrap(scene.center.conversations.first?.id)
        let ems = scene.departments[0].id
        let site = scene.departments[1].id
        try scene.renameDepartmentTab(scene.departments[0], title: "Supervisor")
        scene.clock.setTime(hour: 10, minute: 2)
        _ = try scene.center.send(in: id, from: .user, to: .department(ems), kind: .assignment,
                                  body: "電表匯入要多一個 site_code 欄位，SITE 的場站頁也要能顯示，你們自己對好。")
        try deliver(to: ems, in: scene)
        scene.clock.setTime(hour: 10, minute: 4)
        _ = try scene.center.relayMessage(in: id, from: ems, to: .department(site), kind: .question,
                                          body: "匯入 API 會多回傳 site_code，型別是字串，可能是空值。場站頁遇到空值要怎麼顯示？")
        try deliver(to: site, in: scene)
        scene.clock.setTime(hour: 10, minute: 7)
        _ = try scene.center.relayMessage(in: id, from: site, to: .department(ems), kind: .reply,
                                          body: "空值顯示「未指定場站」。另外清單頁需要篩選，可以支援 ?site_code= 查詢嗎？")
        try deliver(to: ems, in: scene)
        scene.clock.setTime(hour: 10, minute: 15)
        _ = try scene.center.relayMessage(in: id, from: ems, to: .department(site), kind: .reply,
                                          body: "可以，已經加在 task/site-code-filter，相關測試都通過，你可以先照這個接。")
        try deliver(to: site, in: scene)
        scene.clock.setTime(hour: 10, minute: 18)
        _ = try scene.center.relayMessage(in: id, from: ems, to: .user, kind: .question,
                                          body: "後端改好了，想合併到 main，SITE 才能接正式的 API。")

        let history = try scene.openHistory()
        let sidebar = scene.views(DepartmentSidebarRow.self)
        XCTAssertEqual(sidebar.map { $0.summary.stringValue }, ["1 件等你", "來回 4/10", "閒置"])
        XCTAssertEqual(sidebar.map { $0.badge.symbolName }, ["circle.fill", "circle.fill", "circle"])
        try capture(scene, "departments-running-dark", appearance: .darkAqua, width: 1360, height: 800, inspector: true)
        try capture(scene, "departments-running-light", appearance: .aqua, width: 1360, height: 800, inspector: true)
        try capture(scene, "departments-narrow-dark", appearance: .darkAqua, width: 900, height: 600, inspector: false)
        let minimumWidth = NSSize(width: scene.window.minSize.width, height: 600)
        try scene.withWidestSidebar(in: minimumWidth) { _, fittedWidth in
            try capture(scene, "departments-minimum-dark", appearance: .darkAqua,
                        width: Int(minimumWidth.width), height: Int(minimumWidth.height), inspector: false,
                        pinnedSidebarWidth: fittedWidth)
        }

        scene.clock.setTime(hour: 10, minute: 20)
        try scene.center.pauseConversation(id)
        scene.clock.setTime(hour: 10, minute: 21)
        _ = try scene.center.relayMessage(in: id, from: site, to: .department(ems), kind: .question,
                                          body: "篩選可以一次帶多個場站嗎？清單頁想做多選。")
        scene.clock.setTime(hour: 10, minute: 23)
        _ = try scene.center.send(in: id, from: .user, to: .department(ems), kind: .interjection,
                                  body: "先不要合併，篩選改成可以一次帶多個場站，做完再給我看。")
        history.composer.string = "多選最多 20 個場站"
        history.textDidChange(Notification(name: NSText.didChangeNotification, object: history.composer))
        history.focusComposer()
        try capture(scene, "departments-paused-dark", appearance: .darkAqua, width: 1360, height: 800, inspector: true)

        let empty = try DepartmentWindowFixture(issues: makeIssueListDoubles(), populated: false)
        defer { empty.close() }
        _ = try empty.openHistory()
        try capture(empty, "departments-empty-dark", appearance: .darkAqua, width: 1360, height: 800, inspector: true)
    }

    func testConversationCardsFitAtBothSidebarWidthsAndAppearances() async throws {
        let cards = try DepartmentCardFixture(issues: makeIssueListDoubles(), departmentCount: 8)
        let scene = cards.scene
        defer { cards.close() }
        let departments = scene.departments
        let siteName = String(repeating: "場站管理", count: 5)
        try cards.center.updateDepartment(cards.site.id, name: siteName, duty: cards.site.duty)
        let app = departments[2]
        let docs = departments[3]
        try cards.center.updateDepartment(app.id, name: "APP", duty: app.duty)
        try cards.center.updateDepartment(docs.id, name: "DOCS", duty: docs.duty)
        let appThread = try cards.center.openConversation(topic: "APP", between: cards.ems.id, and: app.id)
        let outbound = try cards.send(from: cards.ems, to: app, in: appThread)
        try cards.deliverWithoutTurn(to: app.id, message: outbound)
        let documentThread = try cards.center.openConversation(topic: "文件", between: app.id, and: docs.id)
        _ = try cards.send(from: app, to: docs, in: documentThread)
        let attempt = try XCTUnwrap(cards.center.nextDelivery(for: docs.id))
        try cards.center.reportDelivery(attempt.address, outcome: .unconfirmed)
        try cards.center.resumeConversation(documentThread)

        let quietPeer = departments[5]
        let quietThread = try cards.center.openConversation(topic: "場站覆核", between: cards.site.id, and: quietPeer.id)
        let request = try cards.send(from: cards.site, to: quietPeer, in: quietThread)
        try cards.deliverWithoutTurn(to: quietPeer.id, message: request)
        try cards.center.recordStoppedWithoutMessage(quietPeer.id, in: quietThread)

        let longPeer = departments[4]
        let dataName = String(repeating: "資料交換", count: 5)
        try cards.center.updateDepartment(longPeer.id, name: dataName, duty: longPeer.duty)
        let incoming = try cards.center.openConversation(topic: "接手文件", between: longPeer.id, and: docs.id)
        _ = try cards.send(from: longPeer, to: docs, in: incoming)
        let docsPID: Int32 = 4184
        try scene.runAgent(docs, pid: docsPID)
        try cards.home.register(pid: docsPID, sessionId: "docs", status: "idle")
        let sentToDocs = await cards.channel.deliverNext(to: docs.id)
        XCTAssertTrue(sentToDocs)
        try cards.home.register(pid: docsPID, sessionId: "docs", status: "waiting", waitingFor: "input needed",
                                statusUpdatedAt: Date().timeIntervalSince1970 * 1_000)

        try cards.registerEMS("idle")
        _ = try cards.send(from: cards.site, to: cards.ems)
        try await cards.startTurn()
        try await cards.refreshEMS("busy")
        try cards.check(cards.site, "\(quietPeer.name) 停下了，沒有回覆", summary: "沒有執行", topic: "場站覆核")
        try cards.check(app, "DOCS 沒有確認收到", summary: "沒有執行", topic: "文件")
        try cards.check(docs, "和 \(dataName) · 等你回答", summary: "來回 1/10", topic: "接手文件")
        try cards.row(cards.ems).performClick(nil)

        scene.window.setContentSize(NSSize(width: 1360, height: 800))
        scene.window.alphaValue = 0
        scene.window.orderBack(nil)
        let split = try XCTUnwrap(scene.window.contentViewController as? NSSplitViewController)
        let sidebar = try XCTUnwrap(split.splitViewItems.first?.viewController.view)
        let pinnedWidth = sidebar.widthAnchor.constraint(equalToConstant: 220)
        pinnedWidth.isActive = true
        defer { pinnedWidth.isActive = false }
        for width: CGFloat in [220, 240] {
            pinnedWidth.constant = width
            for (appearance, name) in [(NSAppearance.Name.darkAqua, "dark"), (.aqua, "light")] {
                try capture(scene, "department-cards-\(Int(width))-\(name)", appearance: appearance,
                            width: 1360, height: 800, inspector: false, pinnedSidebarWidth: width)
                XCTAssertEqual(scene.views(DepartmentSidebarRow.self).count, 8)
                XCTAssertEqual(try cards.row(app).activityView?.suffix?.stringValue, "沒有確認收到")
                XCTAssertEqual(try cards.row(docs).activityView?.suffix?.stringValue, "· 等你回答")
                if width == 240 {
                    XCTAssertEqual(try cards.row(cards.site).activityView?.suffix?.stringValue, "停下了，沒有回覆")
                }
                for row in scene.views(DepartmentSidebarRow.self) {
                    XCTAssertEqual(row.bounds.height, 52, accuracy: 0.5)
                    guard let activity = row.activityView else { continue }
                    XCTAssertEqual(activity.mark.bounds.size, NSSize(width: 16, height: 16))
                    let primary = try XCTUnwrap(scene.views(NSStackView.self, in: row).first {
                        $0.arrangedSubviews.contains { $0 === row.summary }
                    })
                    let firstLine = primary.convert(primary.bounds, to: row)
                    let secondLine = activity.convert(activity.bounds, to: row)
                    XCTAssertEqual(secondLine.minX, firstLine.minX, accuracy: 0.1, activity.statusText)
                    XCTAssertEqual(secondLine.maxX, firstLine.maxX, accuracy: 0.1, activity.statusText)
                    if let dots = activity.dots, let other = activity.other {
                        let count = activity.convert(other.alignmentRect(forFrame: other.frame), to: row)
                        XCTAssertEqual(dots.bounds.size, NSSize(width: 16, height: 4), activity.statusText)
                        XCTAssertEqual(count.maxX, firstLine.maxX, accuracy: 0.1, activity.statusText)
                        XCTAssertGreaterThanOrEqual(count.minX - dots.convert(dots.bounds, to: row).maxX, 6, activity.statusText)
                    }
                    for field in [activity.suffix, activity.other].compactMap({ $0 }) {
                        XCTAssertGreaterThanOrEqual(field.bounds.width + 0.5, field.intrinsicContentSize.width)
                    }
                    let views: [NSView?] = [activity.mark, activity.peerName, activity.suffix, activity.dots, activity.other]
                    for view in views.compactMap({ $0 }) {
                        let frameInCard: NSRect
                        if let field = view as? NSTextField, let parent = field.superview {
                            frameInCard = parent.convert(field.alignmentRect(forFrame: field.frame), to: row)
                        } else {
                            frameInCard = view.convert(view.bounds, to: row)
                        }
                        XCTAssertTrue(row.bounds.insetBy(dx: -0.5, dy: -0.5).contains(frameInCard),
                                      "\(Int(width))pt \(name) \(activity.statusText)：\(frameInCard)")
                    }
                    if [siteName, dataName].contains(activity.peerName.stringValue) {
                        XCTAssertFalse(activity.peerName.isHidden)
                        XCTAssertGreaterThan(activity.peerName.bounds.width, 0)
                        XCTAssertLessThan(activity.peerName.bounds.width, activity.peerName.intrinsicContentSize.width)
                        XCTAssertEqual(activity.peerName.lineBreakMode, .byTruncatingTail)
                    }
                }
            }
        }
    }

    func testLongestCardStatusHidesNameBeforePrefixAndKeepsFullAccessibleName() throws {
        let scene = try DepartmentWindowFixture(issues: makeIssueListDoubles())
        defer { scene.close() }
        let split = try XCTUnwrap(scene.window.contentViewController as? NSSplitViewController)
        let sidebar = try XCTUnwrap(scene.views(DepartmentSidebarView.self).first)
        let department = scene.departments[0]
        var peer = scene.departments[1]
        peer.name = String(repeating: "場站管理", count: 5)
        let activity = DepartmentActivity(
            conversationID: DepartmentConversationID(), topic: "測試窄版", partner: DepartmentParticipant(peer),
            status: .incoming, otherCount: 7, isPaused: false, messageCount: 1, messageLimit: 10, hasMessages: true)
        let item = DepartmentSidebarItem(department: department, indicator: SessionStatus.idle.indicator,
                                         summary: "來回 1/10", pending: false, activity: activity)
        let sidebarRoot = try XCTUnwrap(split.splitViewItems.first?.viewController.view)
        let width = sidebarRoot.widthAnchor.constraint(equalToConstant: 220)
        scene.window.setContentSize(NSSize(width: 1360, height: 800))
        scene.window.alphaValue = 0
        scene.window.orderBack(nil)
        width.isActive = true
        defer { width.isActive = false }
        sidebar.configure([item], selected: department.id, allPaused: false, canAdd: false)
        let row = try XCTUnwrap(scene.views(DepartmentSidebarRow.self, in: sidebar).first)
        let status = try XCTUnwrap(row.activityView)
        let count = try XCTUnwrap(status.other)
        let suffix = try XCTUnwrap(status.suffix)
        let prefix = try XCTUnwrap(scene.views(NSTextField.self, in: status).first { $0.stringValue == "和" })
        let primary = try XCTUnwrap(scene.views(NSStackView.self, in: row).first {
            $0.arrangedSubviews.contains { $0 === row.summary }
        })

        for (sidebarWidth, showsName, showsPrefix) in [(220.0, false, false), (224.0, false, true), (240.0, true, true)] {
            width.constant = sidebarWidth
            scene.window.layoutIfNeeded()
            sidebar.layoutSubtreeIfNeeded()
            XCTAssertEqual(sidebar.bounds.width, sidebarWidth, accuracy: 0.1)
            let firstLine = primary.convert(primary.bounds, to: row)
            let secondLine = status.convert(status.bounds, to: row)
            XCTAssertEqual(secondLine.minX, firstLine.minX, accuracy: 0.1)
            XCTAssertEqual(secondLine.maxX, firstLine.maxX, accuracy: 0.1)
            XCTAssertEqual(!status.peerName.isHidden, showsName, "\(sidebarWidth)pt")
            XCTAssertEqual(!prefix.isHidden, showsPrefix, "\(sidebarWidth)pt")
            let mark = status.mark.convert(status.mark.bounds, to: row)
            XCTAssertEqual(mark.size, NSSize(width: 16, height: 16))
            XCTAssertGreaterThanOrEqual(mark.minX, firstLine.minX - 0.1)
            if !showsPrefix {
                XCTAssertEqual(mark.minX, firstLine.minX, accuracy: 0.1)
            }
            for field in [suffix, count] {
                let frame = status.convert(field.alignmentRect(forFrame: field.frame), to: row)
                XCTAssertGreaterThanOrEqual(frame.width + 0.1, field.intrinsicContentSize.width)
                XCTAssertLessThanOrEqual(frame.maxX, firstLine.maxX + 0.1)
            }
            XCTAssertEqual(suffix.stringValue, "· 有訊息待處理")
            XCTAssertEqual(count.stringValue, "另 7 段")
            XCTAssertTrue(row.toolTip?.contains(peer.name) == true)
            XCTAssertTrue(row.accessibilityLabel()?.contains(peer.name) == true)
        }
    }

    private func deliver(to recipient: DepartmentID, in scene: DepartmentWindowFixture) throws {
        let delivery = try XCTUnwrap(try scene.center.nextDelivery(for: recipient))
        try scene.center.reportDelivery(delivery.address, outcome: .delivered)
    }

    private func capture(
        _ scene: DepartmentWindowFixture, _ filename: String, appearance: NSAppearance.Name,
        width: Int, height: Int, inspector: Bool, pinnedSidebarWidth: CGFloat? = nil
    ) throws {
        let window = scene.window
        window.appearance = try XCTUnwrap(NSAppearance(named: appearance))
        window.setContentSize(NSSize(width: width, height: height))
        let split = try XCTUnwrap(window.contentViewController as? NSSplitViewController)
        if inspector, let item = split.splitViewItems.last, item.isCollapsed {
            item.viewController.view.setFrameSize(NSSize(width: 280, height: height))
        }
        split.splitViewItems.last?.isCollapsed = !inspector
        window.layoutIfNeeded()
        if pinnedSidebarWidth == nil { split.splitView.setPosition(width == 900 ? 220 : 240, ofDividerAt: 0) }
        let root = try XCTUnwrap(window.contentView?.superview)
        root.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        let rect = root.bounds
        XCTAssertEqual(Int(rect.width), width)
        XCTAssertEqual(Int(rect.height), height)
        if let pinnedSidebarWidth {
            XCTAssertEqual(try XCTUnwrap(split.splitViewItems.first).viewController.view.bounds.width,
                           pinnedSidebarWidth, accuracy: 0.5)
        }
        let bitmap = try XCTUnwrap(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: width * 2, pixelsHigh: height * 2, bitsPerSample: 8,
            samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        bitmap.size = rect.size
        window.effectiveAppearance.performAsCurrentDrawingAppearance { root.cacheDisplay(in: rect, to: bitmap) }
        let image = try XCTUnwrap(bitmap.converting(to: .sRGB, renderingIntent: .relativeColorimetric))
        let png = try XCTUnwrap(image.representation(using: .png, properties: [:]))
        let attachment = XCTAttachment(data: png, uniformTypeIdentifier: "public.png")
        attachment.name = filename
        attachment.lifetime = .keepAlways
        add(attachment)
        if let destination = ProcessInfo.processInfo.environment["SPLEX_UI_SHOTS"] {
            let output = URL(fileURLWithPath: destination, isDirectory: true)
            try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
            try png.write(to: output.appendingPathComponent(filename).appendingPathExtension("png"), options: .atomic)
        }
    }
}
