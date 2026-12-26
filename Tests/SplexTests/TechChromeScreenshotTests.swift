import AppKit
import XCTest
@testable import Splex

/// 主視窗用假終端機與隔離的 agent 資料離屏繪製，不需要啟動 Shell。
@MainActor
final class TechChromeScreenshotTests: XCTestCase {
    private struct Scene {
        let controller: MainWindowController
        let window: NSWindow
        let selectedTab: TabID
        let background: NSColor
    }

    func testMainWindowChromeInDarkAndLight() throws {
        let output = ProcessInfo.processInfo.environment["SPLEX_UI_SHOTS"]
            .map { URL(fileURLWithPath: $0, isDirectory: true) }
        if let output { try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true) }

        for (filename, name) in [("main-dark", NSAppearance.Name.darkAqua), ("main-light", .aqua)] {
            let scene = try makeScene(appearance: name)
            defer { scene.window.orderOut(nil) }
            let dark = name == .darkAqua
            let root = try XCTUnwrap(scene.window.contentView?.superview)
            let panes = try XCTUnwrap(scene.window.contentViewController as? NSSplitViewController).splitViewItems
            let sidebar = panes[0].viewController.view
            let inspector = panes[2].viewController.view
            let statusBar = try XCTUnwrap(descendants(ChromeStatusBar.self, in: root).first)
            let row = try XCTUnwrap(descendants(WorkspaceTableRowView.self, in: sidebar).first(where: \.isShowingCard))
            let rowCard = try XCTUnwrap(row.visibleCardFrame)
            let tab = try tabView(scene.selectedTab, in: root)

            let bitmap = try XCTUnwrap(root.bitmapImageRepForCachingDisplay(in: root.bounds))
            scene.window.effectiveAppearance.performAsCurrentDrawingAppearance {
                root.cacheDisplay(in: root.bounds, to: bitmap)
            }
            let srgb = try XCTUnwrap(bitmap.converting(to: .sRGB, renderingIntent: .relativeColorimetric))
            let data = try XCTUnwrap(srgb.representation(using: .png, properties: [:]))
            let attachment = XCTAttachment(data: data, uniformTypeIdentifier: "public.png")
            attachment.name = filename
            attachment.lifetime = .keepAlways
            add(attachment)
            if let output {
                try data.write(to: output.appendingPathComponent(filename).appendingPathExtension("png"), options: .atomic)
            }

            func check(_ point: NSPoint, in view: NSView, _ expected: UInt32, _ label: String) {
                assertPixel(in: srgb, root: root, at: view.convert(point, to: root),
                                color: rgb(expected), label: "\(filename) \(label)")
            }
            check(NSPoint(x: 12, y: 18), in: sidebar, dark ? 0x0E1218 : 0xEEF1F5, "Sidebar")
            check(NSPoint(x: 12, y: 18), in: inspector, dark ? 0x0E1218 : 0xEEF1F5, "Inspector")
            check(NSPoint(x: statusBar.bounds.midX, y: 4), in: statusBar,
                      dark ? 0x0D1016 : 0xF3F5F8, "狀態列")
            check(NSPoint(x: root.bounds.midX, y: root.bounds.maxY - 7), in: root,
                      dark ? 0x0F131A : 0xF3F5F8, "標題列")
            check(NSPoint(x: rowCard.minX + 8, y: rowCard.minY + 22), in: row,
                      dark ? 0x141A24 : 0xFFFFFF, "Sidebar 選取卡片")
            check(NSPoint(x: 10, y: tab.bounds.maxY - 3), in: tab,
                  dark ? 0x141A24 : 0xFFFFFF, "選取中的 Tab")
            if !dark {
                let area = try XCTUnwrap(descendants(TerminalAreaView.self, in: root).first)
                let pane = try XCTUnwrap(descendants(PaneBorderView.self, in: area).min { $0.frame.minX < $1.frame.minX })
                // 3pt 外圈只占靠近作用中窗格的間隙，留出其餘間隙給相鄰窗格。
                check(NSPoint(x: pane.frame.maxX + 1.5, y: pane.frame.midY), in: area, 0xDBE6EC, "窗格外圈")
                check(NSPoint(x: pane.frame.maxX + 5.5, y: pane.frame.midY), in: area, 0xF3F3F3, "窗格間隙")
            }
            withExtendedLifetime(scene.controller) {}
        }
    }

    func testCardsUseAppearanceAndContrastToDrawBordersAndHalos() throws {
        for name in [NSAppearance.Name.darkAqua, .aqua, .accessibilityHighContrastDarkAqua] {
            let scene = try makeScene(appearance: name)
            defer { scene.window.orderOut(nil) }
            let root = try XCTUnwrap(scene.window.contentView)
            let bars = descendants(PaneBorderView.self, in: root)
            XCTAssertEqual(bars.count, 2)
            let chosenPane = try XCTUnwrap(bars.min { $0.frame.minX < $1.frame.minX })
            let otherPane = try XCTUnwrap(bars.max { $0.frame.minX < $1.frame.minX })
            let workbench = try XCTUnwrap(descendants(AgentWorkbenchView.self, in: root).first)
            let activeAgent = try XCTUnwrap(workbench.cards.first { $0.summary?.isActive == true })
            let inactiveAgent = try XCTUnwrap(workbench.cards.first { $0.summary?.isActive == false })
            let agentGroup = try XCTUnwrap(descendants(InspectorGroupView.self, in: activeAgent).first)
            let inactiveGroup = try XCTUnwrap(descendants(InspectorGroupView.self, in: inactiveAgent).first)
            let agentCard = try XCTUnwrap(agentGroup.subviews.compactMap(\.layer).first { $0.backgroundColor != nil })
            let sidebarRow = try XCTUnwrap(descendants(WorkspaceTableRowView.self, in: root).first(where: \.isShowingCard))
            let paneLayer = try XCTUnwrap(chosenPane.layer)
            let rowHalo = try XCTUnwrap(descendants(AccentHaloView.self, in: sidebarRow.superview).first)
            let agentHalo = try XCTUnwrap(workbench.subviews.compactMap { $0 as? AccentHaloView }.first)
            let highContrast = name == .accessibilityHighContrastDarkAqua
            let light = name == .aqua
            let accent = light ? rgb(0x0E93B8) : rgb(0x46D2F0)
            let line = accent.withAlphaComponent(light ? 1 : 0.55)
            let agentLine = light ? rgb(0x0B6E8A) : line
            let area = try XCTUnwrap(descendants(TerminalAreaView.self, in: root).first)
            let table = try XCTUnwrap(descendants(SidebarTableView.self, in: root).first)
            area.increasesContrast = highContrast
            area.layoutSubtreeIfNeeded()
            agentGroup.increasesContrast = highContrast
            inactiveGroup.increasesContrast = highContrast
            workbench.increasesContrast = highContrast
            table.increasesContrast = highContrast

            XCTAssertEqual(agentGroup.contentBorderWidth, highContrast ? 2 : 1)
            XCTAssertEqual(inactiveGroup.contentBorderWidth, highContrast ? 1 : 0)
            XCTAssertEqual(sidebarRow.cardBorderWidth, 1)
            XCTAssertEqual(sidebarRow.cardBorderColor, line)
            XCTAssertEqual(agentCard.borderColor, agentLine.cgColor)
            XCTAssertEqual(agentCard.shadowOpacity, 0, "光暈在工作台的獨立圖層")
            XCTAssertEqual(otherPane.layer?.borderWidth, 1)
            XCTAssertNil(otherPane.layer?.sublayers?.first?.shadowPath)

            if highContrast {
                scene.window.effectiveAppearance.performAsCurrentDrawingAppearance {
                    XCTAssertEqual(Chrome.hairline(increasesContrast: highContrast), .separatorColor)
                    XCTAssertNotEqual(agentCard.borderColor, NSColor.separatorColor.cgColor)
                }
            }
            XCTAssertEqual(paneLayer.borderWidth, highContrast ? 2 : 1)
            XCTAssertEqual(paneLayer.borderColor, line.cgColor)

            let paneHalo = descendants(AccentHaloView.self, in: area).first
            XCTAssertEqual(paneHalo != nil, !highContrast)
            var halos = [(rowHalo.layer?.sublayers?.first, Spacing.tight),
                         (agentHalo.layer?.sublayers?.first, Spacing.tight)]
            if let paneHalo { halos.append((paneHalo.layer?.sublayers?.first, PaneCard.gap)) }
            for (layer, clearance) in halos {
                let halo = try XCTUnwrap(layer)
                let ring = try XCTUnwrap(halo.sublayers?.compactMap { $0 as? CAShapeLayer }.first)
                if light {
                    let path = try XCTUnwrap(ring.path)
                    XCTAssertEqual(path.boundingBox.minX, halo.bounds.minX + clearance - 3, accuracy: 0.01)
                    XCTAssertEqual(path.boundingBox.maxX, halo.bounds.maxX - clearance + 3, accuracy: 0.01)
                    XCTAssertEqual(ring.fillColor, accent.withAlphaComponent(0.12).cgColor)
                } else {
                    XCTAssertNil(ring.path)
                }
                if highContrast || light {
                    XCTAssertEqual(halo.shadowOpacity, 0)
                } else {
                    XCTAssertTrue((0.12...0.20).contains(halo.shadowOpacity))
                    XCTAssertEqual(halo.shadowColor, accent.cgColor)
                    XCTAssertEqual(halo.shadowOffset, .zero)
                    XCTAssertTrue((1...clearance/3).contains(halo.shadowRadius), "光暈限制在留白內")
                    XCTAssertNotNil(halo.shadowPath)
                }
            }
            XCTAssertGreaterThanOrEqual(line.composited(over: scene.background).contrastRatio(with: scene.background), 3)
            scene.window.effectiveAppearance.performAsCurrentDrawingAppearance {
                let agentBackground = InspectorGroup.fill.composited(over: Chrome.panel)
                XCTAssertGreaterThanOrEqual(agentLine.composited(over: agentBackground).contrastRatio(with: agentBackground), 3)
                XCTAssertGreaterThanOrEqual(line.composited(over: Chrome.selected).contrastRatio(with: Chrome.selected), 3)
            }
            withExtendedLifetime(scene.controller) {}
        }
    }

    func testPaneBorderUsesTerminalThemeForMidGrayAndFocusMode() throws {
        let scene = try makeScene(appearance: .aqua, terminalBackground: rgb(0x707070))
        defer { scene.window.orderOut(nil) }
        let root = try XCTUnwrap(scene.window.contentView)
        let area = try XCTUnwrap(descendants(TerminalAreaView.self, in: root).first)
        func activeBorder() throws -> CALayer {
            let active = try XCTUnwrap(descendants(PaneBorderView.self, in: area).min { $0.frame.minX < $1.frame.minX })
            return try XCTUnwrap(active.layer)
        }
        let neutral = try XCTUnwrap(try activeBorder().borderColor.flatMap(NSColor.init(cgColor:)))
        XCTAssertEqual(neutral.resolvedSRGB, NSColor.white.resolvedSRGB)
        XCTAssertGreaterThanOrEqual(neutral.contrastRatio(with: scene.background), 3)

        let dark = rgb(0x101216)
        scene.controller.applyTerminalTheme(TerminalTheme(background: dark))
        area.layoutSubtreeIfNeeded()
        let darkBorder = rgb(0x46D2F0).withAlphaComponent(0.55).cgColor
        XCTAssertEqual(try activeBorder().borderColor, darkBorder)
        scene.controller.toggleFocusMode(nil)
        layout(scene.window)
        XCTAssertEqual(descendants(PaneBorderView.self, in: area).count, 1)
        XCTAssertEqual(try activeBorder().borderColor, darkBorder)
        XCTAssertEqual(try activeBorder().borderWidth, 2)
        XCTAssertTrue(descendants(AccentHaloView.self, in: area).isEmpty)
    }

    func testSelectedAndHoveredTabsUseTheirOwnFillAndOnlySelectionGetsUnderline() throws {
        for name in [NSAppearance.Name.darkAqua, .aqua] {
            let scene = try makeScene(appearance: name)
            defer { scene.window.orderOut(nil) }
            let root = try XCTUnwrap(scene.window.contentView?.superview)
            let selected = try tabView(scene.selectedTab, in: root)
            let unselected = try XCTUnwrap(descendants(NSButton.self, in: root)
                .first { $0.accessibilityRole() == .radioButton && $0.state == .off }?.superview)
            let selectedFill = try tabBackground(selected)
            let hoveredFill = try tabBackground(unselected)
            let line = try XCTUnwrap(selectedFill.subviews.first)
            let unselectedLine = try XCTUnwrap(hoveredFill.subviews.first)
            let dark = name == .darkAqua

            XCTAssertEqual(selectedFill.layer?.backgroundColor, rgb(dark ? 0x141A24 : 0xFFFFFF).cgColor)
            XCTAssertNil(selectedFill.shadow)
            XCTAssertEqual(selectedFill.layer?.shadowOpacity, 0)
            XCTAssertEqual(line.layer?.backgroundColor, rgb(dark ? 0x46D2F0 : 0x0E93B8).cgColor)
            XCTAssertEqual(line.frame.height, 2)
            XCTAssertFalse(line.isHidden)
            XCTAssertTrue(unselectedLine.isHidden)
            XCTAssertNil(hoveredFill.layer?.backgroundColor)
            let hover = try XCTUnwrap(NSEvent.enterExitEvent(with: .mouseEntered, location: .zero, modifierFlags: [],
                                                             timestamp: 0, windowNumber: 0, context: nil,
                                                             eventNumber: 0, trackingNumber: 0, userData: nil))
            unselected.mouseEntered(with: hover)
            XCTAssertEqual(hoveredFill.layer?.backgroundColor, rgb(dark ? 0x11161F : 0xF9FAFC).cgColor)
            XCTAssertTrue(unselectedLine.isHidden)
            withExtendedLifetime(scene.controller) {}
        }
    }

    private func makeScene(appearance: NSAppearance.Name, terminalBackground: NSColor? = nil) throws -> Scene {
        let engine = FakeTerminalEngine()
        let dark = appearance == .darkAqua || appearance == .accessibilityHighContrastDarkAqua
        let background = terminalBackground ?? rgb(dark ? 0x101216 : 0xFFFFFF)
        engine.makeView = { ScreenshotTerminalView(background: background) }
        let manager = WorkspaceManager(document: WorkspaceDocument(), sessions: TerminalSessionManager(engine: engine),
                                       autosaver: nil, directoryExists: { _ in true }, locateConversation: { _ in nil })
        let workspace = try manager.createWorkspace(name: "Microgrid", workingDirectory: "/work/microgrid", linkToProject: false)
        let tab = try XCTUnwrap(manager.selectedWorkspace?.selectedTab)
        manager.renameTab(tab.id, in: workspace, to: "Agents")
        manager.split(tab.activePaneID, placement: .right, in: workspace)
        let claude = try XCTUnwrap(engine.createdSessions.first)
        let codex = try XCTUnwrap(engine.createdSessions.last)
        claude.codingAgent = .claude
        claude.title = "claude"
        claude.foregroundProcessID = 4242
        codex.codingAgent = .codex
        codex.title = "codex"
        codex.foregroundProcessID = 4243
        manager.newTab(in: workspace)
        manager.selectTab(tab.id, in: workspace)
        manager.setActivePane(tab.activePaneID, in: workspace)
        codex.simulateAttention(.bell)
        try manager.addSSHConnection(name: "Relay", command: SSHCommand(arguments: ["relay@example.invalid"]), to: workspace)
        let issueList = makeIssueListDoubles()
        let controller = MainWindowController(
            manager: manager, agentSources: AgentUsageHomeFixture.emptyAgentSources,
            terminalTheme: TerminalTheme(background: background), inspectProcess: { _ in nil },
            logRoot: TestCheckLogs.root, gitLab: issueList.gitLab, gitHub: issueList.gitHub, scopeResolver: issueList.scopeResolver)
        let window = try XCTUnwrap(controller.window)
        window.setFrameAutosaveName("")
        window.appearance = NSAppearance(named: appearance)
        window.setContentSize(NSSize(width: 1280, height: 640))
        controller.toggleInspectorPanel(nil)
        layout(window)

        let terminalArea = try XCTUnwrap(descendants(TerminalAreaView.self, in: window.contentView).first)
        XCTAssertFalse(terminalArea.isHiddenOrHasHiddenAncestor)
        XCTAssertGreaterThan(terminalArea.frame.height, 300)
        XCTAssertEqual(descendants(PaneHeaderView.self, in: terminalArea).filter { !$0.isHidden }.count, 2)
        let workbench = try XCTUnwrap(descendants(AgentWorkbenchView.self, in: window.contentView).first)
        XCTAssertEqual(workbench.cards.count, 2)
        let heading = try XCTUnwrap(descendants(NSTextField.self, in: workbench).first { $0.stringValue == "AI 窗格" })
        XCTAssertEqual(heading.attributedStringValue.attribute(.font, at: 0, effectiveRange: nil) as? NSFont,
                       NSFont.systemFont(ofSize: 12, weight: .semibold))
        XCTAssertEqual(workbench.cards.first { $0.summary?.isActive == true }?.summary?.status, .running)
        XCTAssertEqual(workbench.cards.first { $0.summary?.isActive == false }?.summary?.status, .waiting)
        return Scene(controller: controller, window: window, selectedTab: tab.id, background: background)
    }

    private func layout(_ window: NSWindow) {
        RunLoop.current.run(until: Date().addingTimeInterval(0.4))
        window.layoutIfNeeded()
        window.contentView?.superview?.layoutSubtreeIfNeeded()
    }

    private func tabView(_ id: TabID, in root: NSView) throws -> NSView {
        try XCTUnwrap(descendants(NSButton.self, in: root).first {
            $0.identifier?.rawValue == id.description && $0.state == .on
        }?.superview)
    }

    private func tabBackground(_ tab: NSView) throws -> NSView {
        try XCTUnwrap(tab.subviews.first { $0.layer?.cornerRadius == 6 })
    }

    private func descendants<View: NSView>(_ type: View.Type, in root: NSView?) -> [View] {
        root?.subviews.flatMap { [$0 as? View].compactMap { $0 } + descendants(type, in: $0) } ?? []
    }

    private func rgb(_ hex: UInt32) -> NSColor {
        NSColor(srgbRed: CGFloat((hex >> 16) & 255) / 255, green: CGFloat((hex >> 8) & 255) / 255,
                blue: CGFloat(hex & 255) / 255, alpha: 1)
    }

    private func assertPixel(in bitmap: NSBitmapImageRep, root: NSView, at point: NSPoint, color: NSColor, label: String,
                             file: StaticString = #filePath, line: UInt = #line) {
        let x = Int(point.x * CGFloat(bitmap.pixelsWide) / root.bounds.width)
        let y = Int((root.bounds.height - point.y) * CGFloat(bitmap.pixelsHigh) / root.bounds.height)
        guard (0..<bitmap.pixelsWide).contains(x), (0..<bitmap.pixelsHigh).contains(y) else {
            XCTFail("像素座標超出範圍：\(label)", file: file, line: line)
            return
        }
        // 色彩描述已轉成 sRGB，直接讀取通道以避開 colorAt 對 AppKit 通用 RGB 的轉換。
        var channels = [UInt](repeating: 0, count: bitmap.samplesPerPixel)
        bitmap.getPixel(&channels, atX: x, y: y)
        XCTAssertEqual(CGFloat(channels[0]) / 255, color.redComponent, accuracy: 2.0/255, label, file: file, line: line)
        XCTAssertEqual(CGFloat(channels[1]) / 255, color.greenComponent, accuracy: 2.0/255, label, file: file, line: line)
        XCTAssertEqual(CGFloat(channels[2]) / 255, color.blueComponent, accuracy: 2.0/255, label, file: file, line: line)
    }
}

@MainActor
private final class ScreenshotTerminalView: NSView {
    private let background: NSColor

    init(background: NSColor) {
        self.background = background
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("測試終端機只由程式建立")
    }

    override func draw(_ dirtyRect: NSRect) {
        background.setFill()
        bounds.intersection(dirtyRect).fill()
        ("~/work/microgrid  %" as NSString).draw(at: NSPoint(x: 16, y: bounds.maxY - 32), withAttributes: [
            .font: Typography.data,
            .foregroundColor: NSColor.secondaryLabelColor,
        ])
    }
}
