import AppKit
import XCTest
@testable import Splex

/// 主視窗用假終端機與隔離的 agent 資料離屏繪製，不需要啟動 Shell。
@MainActor
final class TechChromeScreenshotTests: XCTestCase {
    private static let workingDirectory = "/work/microgrid"
    private static let claudePID: Int32 = 4242
    private static let codexPID: Int32 = 4243

    private struct Scene {
        let controller: MainWindowController
        let window: NSWindow
        let selectedTab: TabID
        let background: NSColor
    }

    private struct SidebarPositions {
        let header: CGFloat
        let headerInk: CGFloat
        let selection: CGFloat
    }

    func testMainWindowChromeInDarkAndLight() throws {
        let fakeHome = try CodexHomeFixture()
        defer { fakeHome.remove() }
        let fakeProcessStart = try writeAgentActivity(in: fakeHome)
        let originalPalette = StatusBadge.palette
        defer { StatusBadge.palette = originalPalette }
        let palette = ANSIPalette(red: rgb(0xFF3B30), green: rgb(0x22C55E),
                                 yellow: rgb(0xFFCC00), brightBlack: rgb(0x8C929B))
        let scene = try makeScene(appearance: .darkAqua, fakeHome: fakeHome.home, fakeProcessStart: fakeProcessStart)
        defer { scene.window.orderOut(nil) }
        let done = expectation(description: "從暫存家目錄讀完假代理活動")
        scene.controller.refreshAgents { done.fulfill() }
        wait(for: [done], timeout: 5)

        // 重用同一個視窗與內容，兩張圖以同一套工具列、分割區和安全區幾何繪製。
        let root = try XCTUnwrap(scene.window.contentView?.superview)
        let split = try XCTUnwrap(scene.window.contentViewController as? NSSplitViewController)
        let panes = split.splitViewItems
        let sidebar = panes[0].viewController.view
        let inspector = panes[2].viewController.view
        var sidebarPositions: [SidebarPositions] = []
        for (filename, name) in [("main-dark", NSAppearance.Name.darkAqua), ("main-light", .aqua)] {
            let dark = name == .darkAqua
            scene.window.appearance = try XCTUnwrap(NSAppearance(named: name))
            scene.controller.applyTerminalTheme(TerminalTheme(
                background: rgb(dark ? 0x141414 : 0xFFFFFF), palette: palette))
            layout(scene.window)
            root.displayIfNeeded()
            root.layoutSubtreeIfNeeded()
            let statusBar = try XCTUnwrap(descendants(ChromeStatusBar.self, in: root).first)
            let row = try XCTUnwrap(descendants(WorkspaceTableRowView.self, in: sidebar).first(where: \.isShowingCard))
            let rowCard = try XCTUnwrap(row.visibleCardFrame)
            let heading = try XCTUnwrap(descendants(NSTextField.self, in: sidebar).first {
                $0.stringValue == "WORKSPACES"
            })
            let tab = try tabView(scene.selectedTab, in: root)
            let tabBadge = try XCTUnwrap(descendants(StatusBadge.self, in: tab).first)
            let claude = try XCTUnwrap(descendants(AgentPaneCardView.self, in: inspector).first {
                $0.summary?.isActive == true
            })
            let codex = try XCTUnwrap(descendants(AgentPaneCardView.self, in: inspector).first {
                $0.summary?.codingAgent == .codex
            })
            let claudeBadge = try XCTUnwrap(descendants(StatusBadge.self, in: claude).first)
            let codexBadge = try XCTUnwrap(descendants(StatusBadge.self, in: codex).first)

            let srgb = try capturePaletteScreenshot(of: root, named: filename, in: self)
            let headingFrame = heading.convert(heading.bounds, to: root)
            let panelColor = rgb(dark ? 0x141414 : 0xEEF1F5)
            sidebarPositions.append(SidebarPositions(
                header: root.bounds.maxY - headingFrame.maxY,
                headerInk: try headingInkPosition(in: srgb, root: root, frame: headingFrame, background: panelColor),
                selection: root.bounds.maxY - row.convert(rowCard, to: root).maxY))
            XCTAssertEqual(claude.summary?.activity?.status, .busy, "Inspector 讀到 Claude 執行中的活動")
            XCTAssertEqual(codex.summary?.activity?.lastAnswer, "測試已完成，請確認結果。")
            XCTAssertEqual(claude.summary?.status, .running)
            XCTAssertEqual(codex.summary?.status, .waiting)
            try assertBadge(tabBadge, paints: .waiting, in: srgb, root: root, label: "\(filename) Tab WAIT")
            try assertBadge(claudeBadge, paints: .running, in: srgb, root: root, label: "\(filename) Inspector RUN")
            try assertBadge(codexBadge, paints: .waiting, in: srgb, root: root, label: "\(filename) Inspector WAIT")

            func check(_ point: NSPoint, in view: NSView, _ expected: UInt32, _ label: String) {
                assertPixel(in: srgb, root: root, at: view.convert(point, to: root),
                                color: rgb(expected), label: "\(filename) \(label)")
            }
            check(NSPoint(x: 12, y: 18), in: sidebar, dark ? 0x141414 : 0xEEF1F5, "Sidebar")
            check(NSPoint(x: 12, y: 18), in: inspector, dark ? 0x141414 : 0xEEF1F5, "Inspector")
            check(NSPoint(x: statusBar.bounds.midX, y: 4), in: statusBar,
                      dark ? 0x0A0A0A : 0xF3F5F8, "狀態列")
            check(NSPoint(x: root.bounds.midX, y: root.bounds.maxY - 7), in: root,
                      dark ? 0x0A0A0A : 0xF3F5F8, "標題列")
            check(NSPoint(x: rowCard.minX + 8, y: rowCard.minY + 22), in: row,
                      dark ? 0x2B2B2B : 0xFFFFFF, "Sidebar 選取卡片")
            check(NSPoint(x: 10, y: tab.bounds.maxY - 3), in: tab,
                  dark ? 0x2B2B2B : 0xFFFFFF, "選取中的 Tab")
            let area = try XCTUnwrap(descendants(TerminalAreaView.self, in: root).first)
            let pane = try XCTUnwrap(descendants(PaneBorderView.self, in: area).min { $0.frame.minX < $1.frame.minX })
            let splitView = split.splitView
            let sampleY = floor(splitView.convert(scene.window.contentLayoutRect, from: nil).midY)
            let dividerSample = NSImage(size: NSSize(width: 4, height: 4), flipped: false) { bounds in
                guard let context = NSGraphicsContext.current?.cgContext else { return false }
                context.saveGState()
                defer { context.restoreGState() }
                // 分隔線只畫在內容區。把內容區內的取樣矩形平移到小圖的原點。
                context.translateBy(x: 0, y: -sampleY)
                scene.window.effectiveAppearance.performAsCurrentDrawingAppearance {
                    splitView.drawDivider(in: bounds.offsetBy(dx: 0, dy: sampleY))
                }
                return true
            }
            let dividerBitmap = try XCTUnwrap(NSBitmapImageRep(data: XCTUnwrap(dividerSample.tiffRepresentation)))
            let dividerSRGB = try XCTUnwrap(dividerBitmap.converting(to: .sRGB, renderingIntent: .relativeColorimetric))
            var dividerChannels = [UInt](repeating: 0, count: dividerSRGB.samplesPerPixel)
            dividerSRGB.getPixel(&dividerChannels, atX: 1, y: 1)
            XCTAssertEqual(Array(dividerChannels.prefix(3)), dark ? [43, 43, 43] : [218, 223, 230],
                           "\(filename) 細線")
            if !dark {
                // 3pt 外圈只占靠近作用中窗格的間隙，留出其餘間隙給相鄰窗格。
                check(NSPoint(x: pane.frame.maxX + 1.5, y: pane.frame.midY), in: area, 0xDBE6EC, "窗格外圈")
                check(NSPoint(x: pane.frame.maxX + 5.5, y: pane.frame.midY), in: area, 0xF3F3F3, "窗格間隙")
            }
        }
        let darkPositions = try XCTUnwrap(sidebarPositions.first)
        let lightPositions = try XCTUnwrap(sidebarPositions.last)
        XCTAssertEqual(darkPositions.header, lightPositions.header, accuracy: 0.5, "深淺色 WORKSPACES 距視窗頂端一致")
        XCTAssertEqual(darkPositions.headerInk, lightPositions.headerInk, accuracy: 1, "兩張 PNG 裡的標題也在同一個高度")
        XCTAssertEqual(darkPositions.selection, lightPositions.selection, accuracy: 0.5, "深淺色選取列距視窗頂端一致")
    }

    func testCardsUseAppearanceAndContrastToDrawBordersAndHalos() throws {
        for (name, highContrast) in [(NSAppearance.Name.darkAqua, false), (.aqua, false), (.darkAqua, true)] {
            let scene = try makeScene(appearance: name, increasesContrast: highContrast)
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
            let light = name == .aqua
            let accent = light ? rgb(0x0E93B8) : rgb(0x46D2F0)
            let line = accent.withAlphaComponent(light ? 1 : 0.55)
            let agentLine = light ? rgb(0x0B6E8A) : line
            let area = try XCTUnwrap(descendants(TerminalAreaView.self, in: root).first)
            let table = try XCTUnwrap(descendants(SidebarTableView.self, in: root).first)
            XCTAssertEqual(area.increasesContrast, highContrast)
            XCTAssertEqual(table.increasesContrast, highContrast)
            XCTAssertEqual(workbench.increasesContrast, highContrast)
            XCTAssertEqual(agentGroup.contentBorderWidth, highContrast ? 2 : 1)
            XCTAssertEqual(inactiveGroup.contentBorderWidth, highContrast ? 1 : 0)
            XCTAssertEqual(sidebarRow.cardBorderWidth, 1)
            XCTAssertEqual(sidebarRow.cardBorderColor, line)
            XCTAssertEqual(agentCard.borderColor, agentLine.cgColor)
            XCTAssertEqual(agentCard.shadowOpacity, 0, "光暈在工作台的獨立圖層")
            XCTAssertEqual(otherPane.layer?.borderWidth, 1)

            if highContrast {
                scene.window.effectiveAppearance.performAsCurrentDrawingAppearance {
                    XCTAssertEqual(Chrome.hairline(increasesContrast: highContrast), .separatorColor)
                    XCTAssertNotEqual(agentCard.borderColor, NSColor.separatorColor.cgColor)
                }
            }
            XCTAssertEqual(paneLayer.borderWidth, highContrast ? 2 : 1)
            XCTAssertEqual(paneLayer.borderColor, line.cgColor)

            let paneHalos = area.subviews.compactMap { $0 as? AccentHaloView }
            XCTAssertEqual(paneHalos.count, highContrast ? 0 : 1)
            XCTAssertTrue(table.subviews.first === rowHalo)
            XCTAssertTrue(workbench.subviews.first === agentHalo)
            let clip = try XCTUnwrap(table.enclosingScrollView?.contentView)
            let tableBounds = table.convert(clip.bounds, from: clip)
            let inspector = try XCTUnwrap((scene.window.contentViewController as? NSSplitViewController)?
                .splitViewItems.last?.viewController.view)
            let inspectorBounds = workbench.convert(inspector.bounds, from: inspector)
            let rowClearance = min(rowHalo.cardFrame.minY - tableBounds.minY, tableBounds.maxY - rowHalo.cardFrame.maxY)
            var halos: [(view: AccentHaloView, drawable: CGRect, radius: CGFloat, opacity: Float, outline: CGFloat)] = [
                (rowHalo, tableBounds, min(8, rowClearance / 2), 0.12, min(3, rowClearance)),
                (agentHalo, inspectorBounds, 6, 0.14, 3),
            ]
            if let paneHalo = paneHalos.first {
                XCTAssertEqual(paneHalo.cardFrame, chosenPane.frame, "只有作用中窗格擁有光暈")
                XCTAssertNotEqual(paneHalo.cardFrame, otherPane.frame)
                XCTAssertTrue(area.subviews.first === paneHalo)
                halos.append((paneHalo, area.bounds, 8, 0.20, 3))
            }
            for (view, drawable, radius, opacity, outline) in halos {
                let halo = try XCTUnwrap(view.layer?.sublayers?.first)
                let ring = try XCTUnwrap(halo.sublayers?.compactMap { $0 as? CAShapeLayer }.first)
                XCTAssertEqual(view.isHidden, highContrast)
                if !highContrast {
                    assertRect(view.frame, equals: view.cardFrame.insetBy(dx: -2 * radius, dy: -2 * radius).intersection(drawable))
                }
                if light {
                    let path = try XCTUnwrap(ring.path)
                    let card = view.convert(view.cardFrame, from: view.superview)
                    assertRect(path.boundingBox, equals: card.insetBy(dx: -outline, dy: -outline))
                    XCTAssertEqual(ring.fillColor, accent.withAlphaComponent(0.12).cgColor)
                } else {
                    XCTAssertNil(ring.path)
                }
                if highContrast || light {
                    XCTAssertEqual(halo.shadowOpacity, 0)
                } else {
                    XCTAssertEqual(halo.shadowOpacity, opacity)
                    XCTAssertEqual(halo.shadowColor, accent.cgColor)
                    XCTAssertEqual(halo.shadowOffset, .zero)
                    XCTAssertEqual(halo.shadowRadius, radius, accuracy: 0.01)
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

        let dark = rgb(0x141414)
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

            XCTAssertEqual(selectedFill.layer?.backgroundColor, rgb(dark ? 0x2B2B2B : 0xFFFFFF).cgColor)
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
            XCTAssertEqual(hoveredFill.layer?.backgroundColor, rgb(dark ? 0x1F1F1F : 0xF9FAFC).cgColor)
            XCTAssertTrue(unselectedLine.isHidden)
            withExtendedLifetime(scene.controller) {}
        }
    }

    private func writeAgentActivity(in fakeHome: CodexHomeFixture) throws -> Date {
        let now = Date()
        let claude = try ClaudeHomeFixture(home: fakeHome.home)
        try claude.register(pid: Self.claudePID, sessionId: "fixture-claude", status: "busy",
                            statusUpdatedAt: now.timeIntervalSince1970 * 1000)
        let startedAt = now.addingTimeInterval(-5)
        let rollout = try fakeHome.addThread(id: "fixture-codex", cwd: Self.workingDirectory,
                                             createdAt: startedAt.addingTimeInterval(1), updatedAt: now)
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        try fakeHome.appendRollout(rollout, [
            CodexHomeFixture.taskStarted(at: iso.string(from: startedAt.addingTimeInterval(1))),
            CodexHomeFixture.taskComplete(at: iso.string(from: now), lastMessage: "測試已完成，請確認結果。"),
        ])
        return startedAt
    }

    private func makeScene(appearance: NSAppearance.Name, terminalBackground: NSColor? = nil,
                           increasesContrast: Bool = false, fakeHome: URL? = nil,
                           fakeProcessStart: Date? = nil) throws -> Scene {
        let engine = FakeTerminalEngine()
        let background = terminalBackground ?? rgb(appearance == .darkAqua ? 0x141414 : 0xFFFFFF)
        engine.makeView = { ScreenshotTerminalView(background: terminalBackground) }
        let manager = WorkspaceManager(document: WorkspaceDocument(), sessions: TerminalSessionManager(engine: engine),
                                       autosaver: nil, directoryExists: { _ in true }, locateConversation: { _ in nil })
        let workspace = try manager.createWorkspace(name: "Microgrid", workingDirectory: Self.workingDirectory, linkToProject: false)
        let tab = try XCTUnwrap(manager.selectedWorkspace?.selectedTab)
        manager.renameTab(tab.id, in: workspace, to: "Agents")
        manager.split(tab.activePaneID, placement: .right, in: workspace)
        let claude = try XCTUnwrap(engine.createdSessions.first)
        let codex = try XCTUnwrap(engine.createdSessions.last)
        claude.codingAgent = .claude
        claude.title = "claude"
        claude.foregroundProcessID = Self.claudePID
        codex.codingAgent = .codex
        codex.title = "codex"
        codex.foregroundProcessID = Self.codexPID
        manager.newTab(in: workspace)
        manager.selectTab(tab.id, in: workspace)
        manager.setActivePane(tab.activePaneID, in: workspace)
        codex.simulateAttention(.notification(title: "Codex", body: "等待確認測試結果"))
        try manager.addSSHConnection(name: "Relay", command: SSHCommand(arguments: ["relay@example.invalid"]), to: workspace)
        let issueList = makeIssueListDoubles()
        let sources = fakeHome.map { AgentSources(usage: AgentUsageHomeFixture.empty, activity: AgentActivitySource(home: $0)) }
            ?? AgentUsageHomeFixture.emptyAgentSources
        let controller = MainWindowController(
            manager: manager, agentSources: sources, terminalTheme: TerminalTheme(background: background),
            inspectProcess: { pid in
                guard pid == Self.codexPID, let fakeProcessStart else { return nil }
                return AgentProcess(pid: pid, startedAt: fakeProcessStart, workingDirectory: Self.workingDirectory)
            },
            logRoot: TestCheckLogs.root, gitLab: issueList.gitLab, gitHub: issueList.gitHub,
            scopeResolver: issueList.scopeResolver, issueListDefaults: issueList.defaults, increasesContrast: increasesContrast)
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

    private func assertRect(_ actual: CGRect, equals expected: CGRect,
                            file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(actual.minX, expected.minX, accuracy: 0.001, file: file, line: line)
        XCTAssertEqual(actual.minY, expected.minY, accuracy: 0.001, file: file, line: line)
        XCTAssertEqual(actual.maxX, expected.maxX, accuracy: 0.001, file: file, line: line)
        XCTAssertEqual(actual.maxY, expected.maxY, accuracy: 0.001, file: file, line: line)
    }

    private func assertBadge(_ badge: StatusBadge, paints status: SessionStatus, in bitmap: NSBitmapImageRep,
                             root: NSView, label: String, file: StaticString = #filePath, line: UInt = #line) throws {
        XCTAssertEqual(badge.status, status, label, file: file, line: line)
        XCTAssertFalse(badge.isHiddenOrHasHiddenAncestor, label, file: file, line: line)
        let glyph = try XCTUnwrap(descendants(NSImageView.self, in: badge).first, label, file: file, line: line)
        let dot = glyph.convert(NSPoint(x: glyph.bounds.midX, y: glyph.bounds.midY), to: root)
        let color = StatusColors.symbolColor(for: status, palette: StatusBadge.palette, appearance: badge.effectiveAppearance)
        assertPixel(in: bitmap, root: root, at: dot, color: color, label: label, file: file, line: line)
    }

    private func headingInkPosition(in bitmap: NSBitmapImageRep, root: NSView, frame: NSRect,
                                    background: NSColor) throws -> CGFloat {
        let scaleX = CGFloat(bitmap.pixelsWide) / root.bounds.width
        let scaleY = CGFloat(bitmap.pixelsHigh) / root.bounds.height
        let columns = max(0, Int(frame.minX * scaleX))..<min(bitmap.pixelsWide, Int(ceil(frame.maxX * scaleX)))
        let topRow = max(0, Int((root.bounds.maxY - frame.maxY) * scaleY))
        let bottomRow = min(bitmap.pixelsHigh, Int(ceil((root.bounds.maxY - frame.minY) * scaleY)))
        let rows = topRow..<bottomRow
        var channels = [UInt](repeating: 0, count: bitmap.samplesPerPixel)
        // 用與面板底色有明顯差異的像素定位字形，避免反鋸齒邊緣左右比對結果。
        let inkRows = rows.filter { y in
            columns.contains { x in
                bitmap.getPixel(&channels, atX: x, y: y)
                return abs(CGFloat(channels[0]) / 255 - background.redComponent) >= 0.2
            }
        }
        let top = try XCTUnwrap(inkRows.first, "截圖要看得到 WORKSPACES 字形")
        let bottom = try XCTUnwrap(inkRows.last)
        return CGFloat(top + bottom) / (2 * scaleY)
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
    private let background: NSColor?

    init(background: NSColor?) {
        self.background = background
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("測試終端機只由程式建立")
    }

    override func draw(_ dirtyRect: NSRect) {
        let standardBackground = Chrome.isDark(effectiveAppearance)
            ? NSColor(srgbRed: 20/255, green: 20/255, blue: 20/255, alpha: 1)
            : NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)
        (background ?? standardBackground).setFill()
        bounds.intersection(dirtyRect).fill()
        ("~/work/microgrid  %" as NSString).draw(at: NSPoint(x: 16, y: bounds.maxY - 32), withAttributes: [
            .font: Typography.data,
            .foregroundColor: NSColor.secondaryLabelColor,
        ])
    }
}
