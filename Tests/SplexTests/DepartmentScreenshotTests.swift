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
