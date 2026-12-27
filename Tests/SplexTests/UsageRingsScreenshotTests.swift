import AppKit
import XCTest
@testable import Splex

/// 從主視窗的工具列離屏擷取標題列，終端機和用量都使用測試資料。
@MainActor
final class UsageRingsScreenshotTests: XCTestCase {
    func testTitlebarInDarkAndLight() throws {
        try withUsageWindow(width: 1180) { _, window, usage, fixture in
            try checkTitlebar(usage, in: window, output: screenshotOutput(), filePrefix: "titlebar", ringPercents: [42, 60],
                              texts: ["5h 42%  7d 18%", "7d 60%"])

            try fixture.writeTitlebarUsage(fullPlusUsage: true)
            refresh(usage)
            try checkTitlebar(usage, in: window, output: screenshotOutput(), filePrefix: "titlebar-plus", ringPercents: [100, 100],
                              texts: ["5h 100%  7d 100%", "5h 100%  7d 100%"])
        }
    }

    func testTitlebarLogosWithHighUsageAndConnectionOffer() throws {
        let dismissedKey = "SplexClaudeUsagePromptDismissed"
        let previousDismissed = UserDefaults.standard.object(forKey: dismissedKey)
        AgentUsagePreferences.isClaudePromptDismissed = false
        defer { UserDefaults.standard.set(previousDismissed, forKey: dismissedKey) }

        try withUsageWindow(width: 1180) { _, window, usage, fixture in
            let snapshot = fixture.source.reader.claudeSnapshot
            try """
            {"updated_at":\(Int(Date().timeIntervalSince1970)),"rate_limits":{"five_hour":{"used_percentage":82},"seven_day":{"used_percentage":56}}}
            """.write(to: snapshot, atomically: true, encoding: .utf8)
            try fixture.writeTitlebarCodexUsage(percent: 64)
            refresh(usage)
            let output = try screenshotOutput()
            try checkTitlebar(usage, in: window, output: output, filePrefix: "titlebar-logo-high", ringPercents: [82, 64],
                              texts: ["5h 82%  7d 56%", "7d 64%"])

            try FileManager.default.removeItem(at: snapshot)
            refresh(usage)
            XCTAssertEqual(usage.claudeState, .notConnected)
            try checkTitlebar(usage, in: window, output: output, filePrefix: "titlebar-logo-connect", ringPercents: [nil, 64],
                              texts: ["啟用用量", "7d 64%"])
        }
    }

    func testCrowdedTitlebarInAllThreeForms() throws {
        try withUsageWindow(width: 1500, tabTitles: TitlebarCrowdingTests.crowdedTabTitles) { _, window, usage, _ in
            let output = try screenshotOutput()
            let split = try XCTUnwrap(window.contentViewController as? NSSplitViewController)
            let content = try XCTUnwrap(split.splitViewItems[1].viewController as? WorkspaceContentViewController)
            split.splitViewItems[0].isCollapsed = false
            split.splitView.setPosition(240, ofDividerAt: 0)
            @MainActor func waitForUsageLayout(width: CGFloat, texts: [String]) {
                waitUntil("寬 \(width)pt 的用量模式已排版") {
                    window.layoutIfNeeded()
                    return usage.window === window && self.visibleLabels(in: usage).map(\.stringValue) == texts
                }
            }

            let fullTexts = ["5h 42%  7d 18%", "7d 60%"]
            waitForUsageLayout(width: 1500, texts: fullTexts)
            try checkTitlebar(usage, in: window, output: output, filePrefix: "titlebar-crowded", ringPercents: [42, 60], texts: fullTexts)

            content.searchBar.showSearch(TerminalSearchState(needle: "abc"))
            let compactForms: [(CGFloat, String, [String])] = [
                (850, "short", ["42%", "60%"]), (700, "rings", []),
            ]
            for (width, suffix, texts) in compactForms {
                window.setContentSize(NSSize(width: width, height: 640))
                waitForUsageLayout(width: width, texts: texts)
                try checkTitlebar(usage, in: window, output: output, filePrefix: "titlebar-\(suffix)", ringPercents: [42, 60],
                                  texts: texts, appearances: [("dark", .darkAqua)])
            }
        }
    }

    private func withUsageWindow(
        width: CGFloat, tabTitles: [String] = [], increasesContrast: Bool? = nil,
        check: (MainWindowController, ChromeWindow, AgentUsageStatusView, AgentUsageHomeFixture) throws -> Void
    ) throws {
        let providersKey = "SplexUsageProviders"
        let previousProviders = UserDefaults.standard.object(forKey: providersKey)
        AgentUsagePreferences.enabledProviders = [.claude, .codex]
        defer { UserDefaults.standard.set(previousProviders, forKey: providersKey) }
        let home = try CodexHomeFixture()
        defer { home.remove() }
        let fixture = AgentUsageHomeFixture(home: home.home)
        try fixture.writeTitlebarUsage()

        let manager = WorkspaceManager(
            document: WorkspaceDocument(), sessions: TerminalSessionManager(engine: FakeTerminalEngine()), autosaver: nil,
            locateConversation: { _ in nil })
        let workspace = try manager.createWorkspace(name: "Usage", workingDirectory: home.home.path, linkToProject: false)
        for (index, title) in tabTitles.enumerated() {
            if index > 0 { manager.newTab(in: workspace) }
            let tab = try XCTUnwrap(manager.selectedWorkspace?.selectedTab)
            manager.renameTab(tab.id, in: workspace, to: title)
        }
        let issues = makeIssueListDoubles()
        let controller = MainWindowController(
            manager: manager, agentSources: fixture.agentSources, logRoot: TestCheckLogs.root,
            gitLab: issues.gitLab, gitHub: issues.gitHub, scopeResolver: issues.scopeResolver,
            issueListDefaults: issues.defaults, increasesContrast: increasesContrast)
        let window = try XCTUnwrap(controller.window as? ChromeWindow)
        defer { window.orderOut(nil) }
        window.setFrameAutosaveName("")
        window.setContentSize(NSSize(width: width, height: 640))
        window.alphaValue = 0
        window.orderBack(nil)
        let toolbar = try XCTUnwrap(window.toolbar)
        waitUntil("讀取假資料後將用量插入工具列") {
            toolbar.items.contains { $0.itemIdentifier == MainWindowController.usageToolbarItem }
        }
        let usage = try XCTUnwrap(toolbar.items.first { $0.itemIdentifier == MainWindowController.usageToolbarItem }?.view
                                  as? AgentUsageStatusView)
        defer { usage.stopPolling() }
        refresh(usage)
        try check(controller, window, usage, fixture)
    }

    private func screenshotOutput() throws -> URL? {
        let output = ProcessInfo.processInfo.environment["SPLEX_UI_SHOTS"]
            .map { URL(fileURLWithPath: $0, isDirectory: true) }
        if let output { try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true) }
        return output
    }

    private func visibleLabels(in view: NSView) -> [NSTextField] {
        descendants(of: NSTextField.self, in: view).filter { !$0.isHiddenOrHasHiddenAncestor }
    }

    func testInspectorDividerStartsBelowTitlebarInDarkAndLight() throws {
        try withUsageWindow(width: 1500, increasesContrast: false) { controller, window, usage, _ in
            try checkInspectorDivider(controller, window: window, usage: usage, output: screenshotOutput())
        }
    }

    private func checkInspectorDivider(
        _ controller: MainWindowController, window: ChromeWindow, usage: AgentUsageStatusView, output: URL?
    ) throws {
        controller.toggleInspectorPanel(nil)
        let splitController = try XCTUnwrap(window.contentViewController as? NSSplitViewController)
        let split = splitController.splitView
        let root = try XCTUnwrap(window.contentView?.superview)

        func layout() {
            window.layoutIfNeeded()
            root.layoutSubtreeIfNeeded()
            root.displayIfNeeded()
        }
        RunLoop.current.run(until: Date().addingTimeInterval(0.35))
        layout()
        let inspector = splitController.splitViewItems[2].viewController.view
        let capsule = try XCTUnwrap(usage.arrangedSubviews.first)
        let capsuleFrame = capsule.convert(capsule.bounds, to: split)
        let initialWidth = inspector.bounds.width
        let dividerPosition = min(max(capsuleFrame.midX, split.bounds.maxX - 315), split.bounds.maxX - 205)
        split.setPosition(dividerPosition, ofDividerAt: 1)
        RunLoop.current.run(until: Date().addingTimeInterval(0.15))
        layout()
        XCTAssertNotEqual(inspector.bounds.width, initialWidth, "分隔線仍可調整 Inspector 寬度")

        let inspectorFrame = inspector.convert(inspector.bounds, to: root)
        let content = splitController.splitViewItems[1].viewController.view
        let dividerWidth = inspectorFrame.minX - content.convert(content.bounds, to: root).maxX
        XCTAssertEqual(dividerWidth, split.dividerThickness, accuracy: 0.25)
        let x = inspectorFrame.minX - split.dividerThickness / 2
        let titlebarBottom = root.convert(window.contentLayoutRect, from: nil).maxY
        let fillY = capsule.convert(capsule.bounds, to: root).maxY - 4
        let capsuleInRoot = capsule.convert(capsule.bounds, to: root)
        XCTAssertTrue(capsuleInRoot.insetBy(dx: 6, dy: 0).contains(NSPoint(x: x, y: fillY)),
                      "測到穿過膠囊的位置，分隔線 x 為 \(x)，膠囊位置為 \(capsuleInRoot)")

        for (suffix, name) in [("dark", NSAppearance.Name.darkAqua), ("light", .aqua)] {
            window.appearance = try XCTUnwrap(NSAppearance(named: name))
            for highContrast in [false, true] {
                window.contrastOverride = highContrast
                split.needsDisplay = true
                layout()
                let image = try capture(root, in: root.bounds, appearance: window.effectiveAppearance)
                let blank = try pixel(in: image, rect: root.bounds, x: x, y: root.bounds.maxY - 7)
                let line = try pixel(in: image, rect: root.bounds, x: x, y: titlebarBottom - 24)
                window.effectiveAppearance.performAsCurrentDrawingAppearance {
                    assertColor(blank, equals: Chrome.titlebar, "標題列是底色")
                    assertColor(line, equals: Chrome.hairline(increasesContrast: highContrast).composited(over: Chrome.titlebar),
                                "內容區是分隔線")
                }
                let center = try pixel(in: image, rect: root.bounds, x: x, y: fillY)
                for dx in [-2.0, 2.0] {
                    let neighbor = try pixel(in: image, rect: root.bounds, x: x + dx, y: fillY)
                    assertColor(center, equals: neighbor, "膠囊的底色不受分隔線影響")
                }
                if !highContrast { try save(image, as: "titlebar-inspector-\(suffix)", output: output) }
            }
        }
    }

    private func capture(_ root: NSView, in rect: NSRect, appearance: NSAppearance) throws -> NSBitmapImageRep {
        let width = Int(ceil(rect.width * 2))
        let height = Int(ceil(rect.height * 2))
        // 保留視圖的點尺寸，固定以雙倍像素繪製，避免標誌的細線受螢幕倍率影響。
        let bitmap = try XCTUnwrap(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8,
            samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        bitmap.size = rect.size
        appearance.performAsCurrentDrawingAppearance { root.cacheDisplay(in: rect, to: bitmap) }
        let image = try XCTUnwrap(bitmap.converting(to: .sRGB, renderingIntent: .relativeColorimetric))
        XCTAssertEqual(image.pixelsWide, Int(ceil(rect.width * 2)), "截圖寬度固定用 2x 繪製")
        XCTAssertEqual(image.pixelsHigh, Int(ceil(rect.height * 2)), "截圖高度固定用 2x 繪製")
        return image
    }

    private func pixel(in image: NSBitmapImageRep, rect: NSRect, x: CGFloat, y: CGFloat) throws -> NSColor {
        let column = Int((x - rect.minX) * CGFloat(image.pixelsWide) / rect.width)
        let row = Int((rect.maxY - y) * CGFloat(image.pixelsHigh) / rect.height)
        _ = try XCTUnwrap((0..<image.pixelsWide).contains(column) && (0..<image.pixelsHigh).contains(row) ? true : nil,
                          "取樣點 (\(x), \(y)) 超出截圖範圍")
        // 已轉成 sRGB，直接讀通道可避免 colorAt 再經過 AppKit 的通用 RGB 空間。
        var channels = [UInt](repeating: 0, count: image.samplesPerPixel)
        image.getPixel(&channels, atX: column, y: row)
        let scale = CGFloat((1 << image.bitsPerSample) - 1)
        return NSColor(srgbRed: CGFloat(channels[0]) / scale, green: CGFloat(channels[1]) / scale,
                       blue: CGFloat(channels[2]) / scale, alpha: 1)
    }

    private func assertColor(_ pixel: NSColor, equals color: NSColor, _ label: String) {
        let expected = color.resolvedSRGB
        XCTAssertEqual(pixel.redComponent, expected.redComponent, accuracy: 0.015, label)
        XCTAssertEqual(pixel.greenComponent, expected.greenComponent, accuracy: 0.015, label)
        XCTAssertEqual(pixel.blueComponent, expected.blueComponent, accuracy: 0.015, label)
    }

    private func save(_ image: NSBitmapImageRep, as filename: String, output: URL?) throws {
        let png = try XCTUnwrap(image.representation(using: .png, properties: [:]))
        let attachment = XCTAttachment(data: png, uniformTypeIdentifier: "public.png")
        attachment.name = filename
        attachment.lifetime = .keepAlways
        add(attachment)
        if let output {
            try png.write(to: output.appendingPathComponent(filename).appendingPathExtension("png"), options: .atomic)
        }
    }

    private func refresh(_ usage: AgentUsageStatusView) {
        let ready = expectation(description: "讀到兩家的測試用量")
        usage.refresh { ready.fulfill() }
        wait(for: [ready], timeout: 5)
    }

    private func checkTitlebar(
        _ usage: AgentUsageStatusView, in window: NSWindow, output: URL?, filePrefix: String, ringPercents: [Int?], texts: [String],
        appearances: [(String, NSAppearance.Name)] = [("dark", .darkAqua), ("light", .aqua)]
    ) throws {
        let root = try XCTUnwrap(window.contentView?.superview)
        let toolbar = try XCTUnwrap(window.toolbar)
        for (suffix, name) in appearances {
            let filename = "\(filePrefix)-\(suffix)"
            window.appearance = try XCTUnwrap(NSAppearance(named: name))
            waitUntil("\(filename) 的膠囊已排版") {
                window.layoutIfNeeded()
                root.layoutSubtreeIfNeeded()
                return usage.window === window && self.visibleLabels(in: usage).map(\.stringValue) == texts
            }
            root.displayIfNeeded()

            let rings = descendants(of: AgentUsageRingView.self, in: usage)
            let labels = visibleLabels(in: usage)
            XCTAssertFalse(usage.isHiddenOrHasHiddenAncestor)
            XCTAssertEqual(rings.map(\.percent), ringPercents)
            XCTAssertEqual(labels.map(\.stringValue), texts)
            var logos: [AgentUsageLogoView] = []
            for (ring, agent) in zip(rings, [CodingAgent.claude, .codex]) {
                let logo = try XCTUnwrap(descendants(of: AgentUsageLogoView.self, in: ring).first)
                XCTAssertEqual(try XCTUnwrap(logo.image), try XCTUnwrap(agent.icon), filename)
                XCTAssertFalse(logo.isHiddenOrHasHiddenAncestor, filename)
                let logoFrame = logo.convert(logo.bounds, to: ring)
                XCTAssertEqual(logoFrame.midX, ring.bounds.midX, accuracy: 0.5, filename)
                XCTAssertEqual(logoFrame.midY, ring.bounds.midY, accuracy: 0.5, filename)
                XCTAssertTrue(ring.bounds.insetBy(dx: 2, dy: 2).contains(logoFrame), filename)
                logos.append(logo)
            }
            for label in labels {
                let width = label.attributedStringValue.size().width
                XCTAssertGreaterThanOrEqual(label.bounds.width, width - 0.5, label.stringValue)
            }
            assertPrimaryTextContrast(labels, in: window.effectiveAppearance, name: filename)
            var titlebar = root.bounds
            let contentFrame = root.convert(window.contentLayoutRect, from: nil)
            titlebar.origin.y = contentFrame.maxY
            titlebar.size.height = root.bounds.maxY - titlebar.minY
            XCTAssertGreaterThanOrEqual(titlebar.height, usage.bounds.height)
            for view in [usage] + rings + logos + labels {
                let frame = view.convert(view.bounds, to: root)
                XCTAssertFalse(frame.isEmpty)
                XCTAssertTrue(titlebar.contains(frame), "\(view) 位於標題列截圖範圍")
            }

            let usageFrame = usage.convert(usage.bounds, to: root)
            let tabs = try XCTUnwrap(toolbar.items.first { $0.itemIdentifier == MainWindowController.tabsToolbarItem }?.view)
            let right = try XCTUnwrap(toolbar.flattenedItems.first {
                $0.itemIdentifier == MainWindowController.gitHistoryToolbarItem
            }?.view)
            XCTAssertTrue(tabs.window === window && right.window === window)
            XCTAssertLessThanOrEqual(tabs.convert(tabs.bounds, to: root).maxX, usageFrame.minX + 0.5)
            XCTAssertLessThanOrEqual(usageFrame.maxX, right.convert(right.bounds, to: root).minX + 0.5)

            let image = try capture(root, in: titlebar, appearance: window.effectiveAppearance)
            try assertCapsulePixels(in: image, titlebar: titlebar, root: root, usage: usage)
            try assertLogoColors(in: image, titlebar: titlebar, root: root, logos: logos, codexLabel: labels.last, name: filename)
            try save(image, as: filename, output: output)
        }
    }

    private func assertLogoColors(
        in image: NSBitmapImageRep, titlebar: NSRect, root: NSView, logos: [NSView], codexLabel: NSTextField?, name: String
    ) throws {
        var codexColor = NSColor.labelColor
        root.effectiveAppearance.performAsCurrentDrawingAppearance {
            let background = AgentUsageStatusView.capsuleFillColor.composited(over: Chrome.titlebar)
            codexColor = NSColor.labelColor.composited(over: background)
        }
        let colors = [NSColor(srgbRed: 217 / 255, green: 119 / 255, blue: 87 / 255, alpha: 1), codexColor]
        let names = ["Claude 標誌", "OpenAI 標誌"]
        let scale = CGFloat(image.pixelsWide) / titlebar.width

        // 搜尋每個字形覆蓋最完整的像素，避開抗鋸齒邊緣與圓環的進度色。
        func closestColor(in frame: NSRect, to color: NSColor, label: String) throws {
            var best = CGFloat.infinity
            var sample: NSColor?
            for y in stride(from: frame.minY + 0.5 / scale, to: frame.maxY, by: 1 / scale) {
                for x in stride(from: frame.minX + 0.5 / scale, to: frame.maxX, by: 1 / scale) {
                    let candidate = try pixel(in: image, rect: titlebar, x: x, y: y)
                    let error = max(abs(candidate.redComponent - color.redComponent),
                                    abs(candidate.greenComponent - color.greenComponent),
                                    abs(candidate.blueComponent - color.blueComponent))
                    if error < best {
                        best = error
                        sample = candidate
                    }
                }
            }
            XCTAssertLessThanOrEqual(best, 0.08, "\(name) \(label)，預期 \(color)，最接近的像素 \(String(describing: sample))")
        }

        for (index, logo) in logos.enumerated() {
            let frame = logo.convert(logo.bounds, to: root)
            try closestColor(in: frame, to: colors[index], label: names[index])
        }
        if let codexLabel {
            try closestColor(in: codexLabel.convert(codexLabel.bounds, to: root), to: codexColor, label: "Codex 百分比")
        }
    }

    private func assertCapsulePixels(
        in image: NSBitmapImageRep, titlebar: NSRect, root: NSView, usage: AgentUsageStatusView
    ) throws {
        let frames = usage.arrangedSubviews.map { $0.convert($0.bounds, to: root) }
        XCTAssertEqual(frames.count, 2)
        let claude = try XCTUnwrap(frames.first)
        let codex = try XCTUnwrap(frames.last)
        XCTAssertEqual(codex.minX - claude.maxX, 8, accuracy: 0.5)

        let gapX = (claude.maxX + codex.minX) / 2
        for frame in [claude, codex] {
            XCTAssertEqual(frame.height, 24, accuracy: 0.5)
            // 只剩圓環時，膠囊的水平中線與圓環重合。往上取樣避開圓環的外緣。
            let fillY = frame.maxY - 2
            let chrome = try pixel(in: image, rect: titlebar, x: gapX, y: fillY)
            root.effectiveAppearance.performAsCurrentDrawingAppearance {
                assertColor(chrome, equals: Chrome.titlebar, "間隔顯示標題列底色")
            }
            XCTAssertEqual(try pixel(in: image, rect: titlebar, x: frame.minX + 1, y: fillY), chrome, "圓角外側顯示標題列底色")
            let fill = try pixel(in: image, rect: titlebar, x: frame.midX, y: fillY)
            XCTAssertNotEqual(fill, chrome, "各自有底色")
            let stroke = try pixel(in: image, rect: titlebar, x: frame.midX, y: frame.maxY - 0.75)
            XCTAssertGreaterThan(stroke.contrastRatio(with: chrome), fill.contrastRatio(with: chrome) + 0.05,
                                 "同一顆膠囊的外框比底色更明顯")
        }
    }

    private func assertPrimaryTextContrast(_ labels: [NSTextField], in appearance: NSAppearance, name: String) {
        appearance.performAsCurrentDrawingAppearance {
            let background = AgentUsageStatusView.capsuleFillColor.composited(over: Chrome.titlebar)
            for label in labels {
                let text = label.attributedStringValue
                let string = text.string as NSString
                let range = NSRange(location: 0, length: string.length)
                text.enumerateAttribute(.foregroundColor, in: range) { value, run, _ in
                    let characters = string.substring(with: run).trimmingCharacters(in: .whitespaces)
                    guard !characters.isEmpty else { return }
                    let isPeriod = characters.hasSuffix("h") || characters.hasSuffix("d")
                    let expected = isPeriod ? NSColor.secondaryLabelColor : .labelColor
                    guard let foreground = value as? NSColor else {
                        XCTFail("\(name) \(characters) 缺少文字顏色")
                        return
                    }
                    XCTAssertEqual(foreground, expected.usingColorSpace(.sRGB), name)
                    if !isPeriod {
                        let ratio = foreground.composited(over: background).contrastRatio(with: background)
                        XCTAssertGreaterThanOrEqual(ratio, 4.5, "\(name) \(characters)")
                    }
                }
            }
        }
    }

    private func descendants<View: NSView>(of type: View.Type, in view: NSView) -> [View] {
        view.subviews.flatMap { [$0 as? View].compactMap { $0 } + descendants(of: type, in: $0) }
    }
}
