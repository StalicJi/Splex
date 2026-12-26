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
        window.setFrameAutosaveName("")
        window.setContentSize(NSSize(width: 1180, height: 640))
        let root = try XCTUnwrap(window.contentView?.superview)
        waitUntil("讀取假資料後將用量插入工具列") {
            window.toolbar?.items.contains { $0.itemIdentifier == MainWindowController.usageToolbarItem } == true
        }
        let usageItem = try XCTUnwrap(window.toolbar?.items.first { $0.itemIdentifier == MainWindowController.usageToolbarItem })
        let usage = try XCTUnwrap(usageItem.view as? AgentUsageStatusView)
        let ready = expectation(description: "讀到兩家的測試用量")
        usage.refresh { ready.fulfill() }
        wait(for: [ready], timeout: 5)

        for (filename, name) in [("titlebar-dark", NSAppearance.Name.darkAqua), ("titlebar-light", .aqua)] {
            window.appearance = try XCTUnwrap(NSAppearance(named: name))
            window.layoutIfNeeded()
            root.layoutSubtreeIfNeeded()
            root.displayIfNeeded()

            let rings = descendants(of: AgentUsageRingView.self, in: usage)
            let labels = descendants(of: NSTextField.self, in: usage)
            XCTAssertFalse(usage.isHiddenOrHasHiddenAncestor)
            XCTAssertEqual(rings.map(\.percent), [42, 60])
            XCTAssertEqual(labels.map(\.stringValue), ["Claude 42% 5h", "Codex 60% 7d"])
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

            let bitmap = try XCTUnwrap(root.bitmapImageRepForCachingDisplay(in: titlebar))
            window.effectiveAppearance.performAsCurrentDrawingAppearance {
                root.cacheDisplay(in: titlebar, to: bitmap)
            }
            let srgb = try XCTUnwrap(bitmap.converting(to: .sRGB, renderingIntent: .relativeColorimetric))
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
