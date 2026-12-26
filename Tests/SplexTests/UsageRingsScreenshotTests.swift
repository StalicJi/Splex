import AppKit
import XCTest
@testable import Splex

/// 從主視窗的工具列離屏擷取標題列，終端機和用量都使用測試資料。
@MainActor
final class UsageRingsScreenshotTests: XCTestCase {
    func testTitlebarInDarkAndLight() throws {
        let output = ProcessInfo.processInfo.environment["SPLEX_UI_SHOTS"]
            .map { URL(fileURLWithPath: $0, isDirectory: true) }
        if let output { try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true) }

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
        _ = try manager.createWorkspace(name: "Usage", workingDirectory: home.home.path, linkToProject: false)
        let issues = makeIssueListDoubles()
        let controller = MainWindowController(
            manager: manager, agentSources: fixture.agentSources, logRoot: TestCheckLogs.root,
            gitLab: issues.gitLab, gitHub: issues.gitHub, scopeResolver: issues.scopeResolver,
            issueListDefaults: issues.defaults)
        let window = try XCTUnwrap(controller.window)
        defer {
            // 同識別碼的工具列會同步項目變動，先解除測試工具列再隱藏視窗。
            window.toolbar = nil
            window.orderOut(nil)
        }
        window.setFrameAutosaveName("")
        window.setContentSize(NSSize(width: 1180, height: 640))
        waitUntil("讀取假資料後將用量插入工具列") {
            window.toolbar?.items.contains { $0.itemIdentifier == MainWindowController.usageToolbarItem } == true
        }
        let usageItem = try XCTUnwrap(window.toolbar?.items.first { $0.itemIdentifier == MainWindowController.usageToolbarItem })
        let usage = try XCTUnwrap(usageItem.view as? AgentUsageStatusView)
        defer { usage.stopPolling() }

        refresh(usage)
        try checkTitlebar(usage, output: output, filePrefix: "titlebar", ringPercents: [42, 60],
                          texts: ["Claude 42% 5h · 18% 7d", "Codex 60% 7d"])

        try fixture.writeTitlebarUsage(fullPlusUsage: true)
        refresh(usage)
        try checkTitlebar(usage, output: output, filePrefix: "titlebar-plus", ringPercents: [100, 100],
                          texts: ["Claude 100% 5h · 100% 7d", "Codex 100% 5h · 100% 7d"])
    }

    private func refresh(_ usage: AgentUsageStatusView) {
        let ready = expectation(description: "讀到兩家的測試用量")
        usage.refresh { ready.fulfill() }
        wait(for: [ready], timeout: 5)
    }

    private func checkTitlebar(
        _ usage: AgentUsageStatusView, output: URL?, filePrefix: String, ringPercents: [Int], texts: [String]
    ) throws {
        let window = try XCTUnwrap(usage.window)
        let root = try XCTUnwrap(window.contentView?.superview)
        let toolbar = try XCTUnwrap(window.toolbar)
        for (suffix, name) in [("dark", NSAppearance.Name.darkAqua), ("light", .aqua)] {
            let filename = "\(filePrefix)-\(suffix)"
            window.appearance = try XCTUnwrap(NSAppearance(named: name))
            window.layoutIfNeeded()
            root.layoutSubtreeIfNeeded()
            root.displayIfNeeded()

            let rings = descendants(of: AgentUsageRingView.self, in: usage)
            let labels = descendants(of: NSTextField.self, in: usage)
            XCTAssertFalse(usage.isHiddenOrHasHiddenAncestor)
            XCTAssertEqual(rings.map(\.percent), ringPercents.map(Optional.some))
            XCTAssertEqual(labels.map(\.stringValue), texts)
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
            for view in [usage] + rings + labels {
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

            let bitmap = try XCTUnwrap(root.bitmapImageRepForCachingDisplay(in: titlebar))
            window.effectiveAppearance.performAsCurrentDrawingAppearance {
                root.cacheDisplay(in: titlebar, to: bitmap)
            }
            let srgb = try XCTUnwrap(bitmap.converting(to: .sRGB, renderingIntent: .relativeColorimetric))
            try assertCapsulePixels(in: srgb, titlebar: titlebar, root: root, usage: usage)
            let png = try XCTUnwrap(srgb.representation(using: .png, properties: [:]))
            let attachment = XCTAttachment(data: png, uniformTypeIdentifier: "public.png")
            attachment.name = filename
            attachment.lifetime = .keepAlways
            add(attachment)
            if let output {
                try png.write(to: output.appendingPathComponent(filename).appendingPathExtension("png"), options: .atomic)
            }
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

        func pixel(x: CGFloat, y: CGFloat) throws -> NSColor {
            let row = Int((titlebar.maxY - y) * CGFloat(image.pixelsHigh) / titlebar.height)
            let column = Int((x - titlebar.minX) * CGFloat(image.pixelsWide) / titlebar.width)
            return try XCTUnwrap(image.colorAt(x: column, y: row)?.usingColorSpace(.sRGB))
        }

        let gapX = (claude.maxX + codex.minX) / 2
        for frame in [claude, codex] {
            XCTAssertEqual(frame.height, 24, accuracy: 0.5)
            let fillY = frame.maxY - 4
            let chrome = try pixel(x: claude.minX - 2, y: fillY)
            XCTAssertEqual(try pixel(x: gapX, y: fillY), chrome, "間隔顯示標題列底色")
            XCTAssertEqual(try pixel(x: frame.minX + 1, y: fillY), chrome, "圓角外側顯示標題列底色")
            let fill = try pixel(x: frame.midX, y: fillY)
            XCTAssertNotEqual(fill, chrome, "各自有底色")
            let stroke = try pixel(x: frame.midX, y: frame.maxY - 0.75)
            XCTAssertGreaterThan(stroke.contrastRatio(with: chrome), fill.contrastRatio(with: chrome) + 0.05,
                                 "同一顆膠囊的外框比底色更明顯")
        }
    }

    private func assertPrimaryTextContrast(_ labels: [NSTextField], in appearance: NSAppearance, name: String) {
        appearance.performAsCurrentDrawingAppearance {
            let background = AgentUsageStatusView.capsuleFillColor.composited(over: Chrome.titlebar)
            for label in labels {
                let text = label.attributedStringValue
                let percent = (text.string as NSString).range(of: "%").location
                XCTAssertNotEqual(percent, NSNotFound)
                guard percent != NSNotFound else { continue }
                let periodColor = text.attribute(.foregroundColor, at: text.length - 1, effectiveRange: nil) as? NSColor
                XCTAssertEqual(periodColor, NSColor.secondaryLabelColor.usingColorSpace(.sRGB), name)
                for index in [0, percent] {
                    guard let foreground = text.attribute(.foregroundColor, at: index, effectiveRange: nil) as? NSColor else {
                        XCTFail("\(name) \(label.stringValue) 缺少主文字顏色")
                        continue
                    }
                    let ratio = foreground.composited(over: background).contrastRatio(with: background)
                    XCTAssertGreaterThanOrEqual(ratio, 4.5, "\(name) \(label.stringValue)")
                    XCTAssertEqual(foreground, NSColor.labelColor.usingColorSpace(.sRGB), name)
                }
            }
        }
    }

    private func descendants<View: NSView>(of type: View.Type, in view: NSView) -> [View] {
        view.subviews.flatMap { [$0 as? View].compactMap { $0 } + descendants(of: type, in: $0) }
    }
}
