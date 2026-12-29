import AppKit
import XCTest
@testable import Splex

@MainActor
final class BotScreenshotTests: XCTestCase {
    func testSimulatedBotWindowsAndCreationSheetAt2x() async throws {
        let fixture = try BotCenterFixture()
        let projects = [ProjectModel(id: fixture.projectID, name: "模擬專案", rootDirectory: fixture.directory.url.path)]
        let host = try botTestWindow(center: fixture.center, projects: projects, workspaceCount: 4)
        let root = try XCTUnwrap(host.window.contentView)
        try captureWindows(host.window, root: root, count: 0)

        let lead = try fixture.createBot("專案助理")
        try fixture.createBot("文件助理")
        try fixture.center.send("請記住，核對匯入與手動輸入。", to: lead.id)
        try await fixture.runner(0).reply("好，之後兩個入口都會核對。", remember: "核對匯入與手動輸入。")
        let remembered = await botEventually { fixture.center.bots.first?.memory.isEmpty == false }
        XCTAssertTrue(remembered)
        try fixture.center.send("核對測試資料", to: lead.id)
        try await fixture.runner(1).finish(.failed("模擬回覆失敗"))
        let failed = await botEventually { fixture.center.messages(in: lead.directConversationID).last?.state == .failed }
        XCTAssertTrue(failed)
        try fixture.center.send("再看一次範例", to: lead.id)
        let runner = try await fixture.runner(2)
        defer { runner.finish(.stopped) }
        host.controller.showBot(lead.id)
        try captureWindows(host.window, root: root, count: 2)

        for index in 3...8 { try fixture.createBot("模擬助理 \(index)") }
        try captureWindows(host.window, root: root, count: 8)
        let sidebar = try XCTUnwrap(botViews(BotSidebarView.self, in: root).first)
        let scroll = try XCTUnwrap(botViews(NSScrollView.self, in: sidebar).first)
        let workspaceTable = try XCTUnwrap(botViews(SidebarTableView.self, in: root).first)
        workspaceTable.enclosingScrollView?.scrollerStyle = .overlay
        scroll.autohidesScrollers = false
        host.window.setContentSize(NSSize(width: 760, height: 720))
        for (style, suffix) in [(NSScroller.Style.legacy, "legacy"), (.overlay, "overlay")] {
            scroll.scrollerStyle = style
            scroll.tile()
            root.layoutSubtreeIfNeeded()
            try capture(root, name: "simulated-bots-8-760-\(suffix)")
        }
        for (mode, name) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            let form = BotConfigurationSheet(bot: nil, projects: projects, save: fixture.center.create)
            form.name.stringValue = "模擬助理"
            form.responsibility.string = "檢查模擬輸入\n核對匯入資料\n列出差異\n記錄待確認事項"
            let sheet = try XCTUnwrap(form.window)
            sheet.appearance = try XCTUnwrap(NSAppearance(named: name))
            let content = try XCTUnwrap(sheet.contentView)
            try capture(content, name: "simulated-bot-sheet-\(mode)")
        }
    }

    func testAvatarWindowsAndPickerAt2x() async throws {
        let f = try BotCenterFixture()
        let projects = [ProjectModel(id: f.projectID, name: "模擬專案", rootDirectory: f.directory.url.path)]
        for index in 1...8 { _ = try f.createBot("模擬助理 \(index)") }
        let lead = f.center.bots[0]
        let group = BotGroup(id: BotGroupID(), name: "模擬小組", leadID: lead.id, developerID: f.center.bots[1].id,
                             projectID: f.projectID)
        try f.center.insertGroup(group)
        let host = try botTestWindow(center: f.center, projects: projects, workspaceCount: 4)
        let root = try XCTUnwrap(host.window.contentView)
        let sidebar = try XCTUnwrap(botViews(BotSidebarView.self, in: root).first)
        try XCTUnwrap(botViews(NSButton.self, in: sidebar).first {
            $0.accessibilityLabel()?.hasPrefix("模擬小組，") == true
        }).performClick(nil)
        XCTAssertEqual(host.controller.botChat?.groupID, group.id)
        try f.center.send("請核對專案資料。", to: lead.id, in: group.conversationID)
        try await f.runner(0).reply("已核對模擬資料，接下來整理檢查項目。")
        let replied = await botEventually { f.center.messages(in: group.conversationID).last?.state == .completed }
        XCTAssertTrue(replied)

        let split = try XCTUnwrap(host.window.contentViewController as? NSSplitViewController)
        for (mode, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            host.window.appearance = NSAppearance(named: appearance)
            let windowShot = try botBitmap(root, scale: 2)
            XCTAssertEqual(windowShot.pixelsWide, 2360)
            XCTAssertEqual(windowShot.pixelsHigh, 1440)
            try writeAvatarShot(windowShot, name: "avatars-window-\(mode)")

            let form = BotConfigurationSheet(bot: nil, projects: projects, suggestedAvatar: f.center.suggestedAvatar,
                                             save: f.center.create)
            form.name.stringValue = "模擬助理"
            form.responsibility.string = "檢查模擬輸入\n核對匯入資料\n列出差異\n記錄待確認事項"
            form.window?.appearance = NSAppearance(named: appearance)
            let content = try XCTUnwrap(form.window?.contentView)
            try writeAvatarShot(botBitmap(content, scale: 2), name: "avatars-sheet-\(mode)")
            let frames = botViews(BotAvatar.self, in: content).map { $0.convert($0.bounds, to: content) }
            XCTAssertEqual(frames.count, 12)
            for (index, frame) in frames.enumerated() {
                XCTAssertEqual(frame.size, NSSize(width: 40, height: 40))
                XCTAssertTrue(content.bounds.contains(frame))
                XCTAssertFalse(frames.dropFirst(index + 1).contains { $0.intersects(frame) })
            }
        }
        split.splitView.setPosition(220, ofDividerAt: 0)
        root.layoutSubtreeIfNeeded()
        XCTAssertEqual(split.splitViewItems[0].viewController.view.bounds.width, 220, accuracy: 0.5)
        let table = try XCTUnwrap(botViews(SidebarTableView.self, in: root).first)
        XCTAssertGreaterThanOrEqual(table.visibleRect.height, table.rect(ofRow: 2).maxY)
        try writeAvatarShot(botBitmap(root, scale: 2), name: "avatars-sidebar-220-dark")
    }

    private func captureWindows(_ window: NSWindow, root: NSView, count: Int) throws {
        let split = try XCTUnwrap(window.contentViewController as? NSSplitViewController)
        for (mode, name) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            for width in [1180, 760] {
                window.appearance = try XCTUnwrap(NSAppearance(named: name))
                window.setContentSize(NSSize(width: CGFloat(width), height: 720))
                window.contentView?.layoutSubtreeIfNeeded()
                let controller = try XCTUnwrap(window.windowController as? MainWindowController)
                controller.updateInspectorForWindowWidth()
                if count > 0 {
                    let panel = try XCTUnwrap(botViews(BotInspectorView.self, in: root).first)
                    if width == 1180 {
                        waitUntil("Bot Inspector 展開", timeout: 1) {
                            root.layoutSubtreeIfNeeded()
                            return panel.bounds.width >= 175 && !panel.isHiddenOrHasHiddenAncestor
                        } onTimeout: {
                            "視窗 \(window.contentLayoutRect)，分割欄寬 \(split.splitViewItems.map { $0.viewController.view.bounds.width })，"
                                + "收合 \(split.splitViewItems.map(\.isCollapsed))，Bot Inspector \(panel.frame)"
                        }
                    } else {
                        XCTAssertFalse(controller.isInspectorVisible, "視窗 \(window.contentLayoutRect)，側欄 \(split.splitViewItems[0].viewController.view.frame)")
                    }
                }
                root.layoutSubtreeIfNeeded()
                let table = try XCTUnwrap(botViews(NSTableView.self, in: root).first {
                    $0.accessibilityLabel() == "Workspace 清單"
                })
                XCTAssertGreaterThanOrEqual(table.visibleRect.height, table.rect(ofRow: 2).maxY)
                try capture(root, name: "simulated-bots-\(count)-\(width)-\(mode)")
            }
        }
    }

    private func capture(_ view: NSView, name: String) throws {
        view.layoutSubtreeIfNeeded()
        view.displayIfNeeded()
        let rect = view.bounds
        let image = try XCTUnwrap(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: Int(ceil(rect.width * 2)), pixelsHigh: Int(ceil(rect.height * 2)),
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        image.size = rect.size
        view.effectiveAppearance.performAsCurrentDrawingAppearance { view.cacheDisplay(in: rect, to: image) }
        XCTAssertEqual(image.pixelsWide, Int(ceil(rect.width * 2)))
        XCTAssertEqual(image.pixelsHigh, Int(ceil(rect.height * 2)))
        let data = try XCTUnwrap(image.representation(using: .png, properties: [:]))
        let shot = XCTAttachment(data: data, uniformTypeIdentifier: "public.png")
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }
}
