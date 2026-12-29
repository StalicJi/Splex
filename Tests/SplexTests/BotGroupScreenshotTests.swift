import AppKit
import XCTest
@testable import Splex

@MainActor
final class BotGroupScreenshotTests: XCTestCase {
    func testSimulatedGroupAtBothInspectorWidthsAndAppearances() async throws {
        let f = try await BotWorkFixture()
        try f.coordinator.send("請新增延遲欄位，單位毫秒。", in: f.group.id)
        try await f.runner(0).finish(reply: BotLeadReply(reply: "我會請主程開發，並核對測試。",
                                                        remember: "", work: nil, plans: []))
        try await f.wait { f.center.messages(in: f.group.conversationID).last?.state == .completed }
        let work = addSimulatedHistory(to: f)
        f.center.updateWorks({ $0[0].rounds = Array($0[0].rounds.prefix(2)) },
                             notice: (f.group, work.id, .init(kind: .dispatch, text: "模擬派工至 main")))
        f.center.updateWorks({ _ in },
                             notice: (f.group, work.id, .init(kind: .returned, text: "模擬退回：補上零值測試")))
        f.center.updateWorks({ _ in },
                             notice: (f.group, work.id, .init(kind: .approved, text: "模擬審查已通過")))
        let controller = try groupWindow(f)
        let window = try XCTUnwrap(controller.window)
        controller.showBotGroup(f.group.id)
        let chat = try XCTUnwrap(controller.botChat)
        for (appearance, style) in [(NSAppearance.Name.aqua, "light"), (.darkAqua, "dark")] {
            window.appearance = NSAppearance(named: appearance)
            try captureGroupUI(try XCTUnwrap(window.contentView), as: "simulated-group-chat-\(style)")
            for width: CGFloat in [320, 200] {
                let frame = NSRect(x: 0, y: 0, width: width, height: 680)
                let offscreen = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: true)
                offscreen.appearance = NSAppearance(named: appearance)
                let inspector = InspectorViewController(manager: f.workspaces)
                offscreen.contentViewController = inspector
                offscreen.setContentSize(frame.size)
                inspector.view.layoutSubtreeIfNeeded()
                XCTAssertEqual(inspector.view.bounds.width, width, accuracy: 0.5)
                let panel = BotWorkPanel(coordinator: try XCTUnwrap(controller.botWork))
                inspector.showBotWork(panel)
                panel.show(f.group, canEditChecks: true)
                try captureGroupUI(inspector.view, as: "simulated-group-list-\(Int(width))-\(style)")
                panel.show(f.group, workID: work.id, canEditChecks: true)
                try captureGroupUI(inspector.view, as: "simulated-group-detail-\(Int(width))-\(style)")
                let document = try XCTUnwrap(panel.scroll.documentView)
                let clip = panel.scroll.contentView
                let reason = try XCTUnwrap(botViews(NSTextField.self, in: document).first {
                    $0.stringValue.hasPrefix("第 1 次 ·")
                })
                XCTAssertGreaterThan(reason.bounds.height, 40)
                clip.scroll(to: NSPoint(x: 0, y: reason.convert(reason.bounds, to: document).minY - 30))
                panel.scroll.reflectScrolledClipView(clip)
                try captureGroupUI(inspector.view, as: "simulated-group-detail-return-\(Int(width))-\(style)")
                clip.scroll(to: NSPoint(x: 0, y: document.bounds.height - clip.bounds.height))
                panel.scroll.reflectScrolledClipView(clip)
                try captureGroupUI(inspector.view, as: "simulated-group-detail-end-\(Int(width))-\(style)")

                for label in botViews(NSTextField.self, in: document) where !label.isHidden {
                    let parent = try XCTUnwrap(label.superview)
                    let bounds = parent.convert(label.alignmentRect(forFrame: label.frame), to: document)
                    XCTAssertGreaterThan(label.bounds.height, 0, label.stringValue)
                    XCTAssertGreaterThanOrEqual(bounds.minX, -0.5, label.stringValue)
                    XCTAssertLessThanOrEqual(bounds.maxX, document.bounds.width + 0.5, label.stringValue)
                }
                XCTAssertTrue(botViews(NSButton.self, in: chat.history.documentView).contains { $0.title == "看工作" })
            }
        }
    }

    func testSimulatedAwaitingDecisionActionsAreVisibleAtBothWidths() async throws {
        let f = try await BotWorkFixture()
        let task = try await f.tasks.createBotTask(repository: f.repository.path, name: "模擬工作",
                                                     prompt: "模擬派工", botName: "主程")
        let work = BotWorkTestSupport.work(.awaitingDecision, in: f.group.id, taskID: task,
                                           rounds: [BotWorkTestSupport.round()])
        f.center.updateWorks { $0.append(work) }
        let controller = try groupWindow(f)
        for (appearance, style) in [(NSAppearance.Name.aqua, "light"), (.darkAqua, "dark")] {
            for width: CGFloat in [320, 200] {
                let frame = NSRect(x: 0, y: 0, width: width, height: 680)
                let offscreen = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: true)
                offscreen.appearance = NSAppearance(named: appearance)
                let inspector = InspectorViewController(manager: f.workspaces)
                offscreen.contentViewController = inspector
                offscreen.setContentSize(frame.size)
                let panel = BotWorkPanel(coordinator: try XCTUnwrap(controller.botWork))
                inspector.showBotWork(panel)
                panel.show(f.group, workID: work.id, canEditChecks: true)
                inspector.view.layoutSubtreeIfNeeded()
                let document = try XCTUnwrap(panel.scroll.documentView)
                let clip = panel.scroll.contentView
                clip.scroll(to: NSPoint(x: 0, y: max(0, document.bounds.height - clip.bounds.height)))
                panel.scroll.reflectScrolledClipView(clip)
                for title in ["開啟審閱", "前往終端機", "繼續…"] {
                    let button = try botButton(title, in: panel)
                    let rect = button.convert(button.bounds, to: clip)
                    XCTAssertTrue(clip.bounds.insetBy(dx: -1, dy: -1).contains(rect), title)
                    XCTAssertTrue(button.isEnabled, title)
                }
                try captureGroupUI(inspector.view, as: "simulated-group-actions-\(Int(width))-\(style)")
            }
        }
    }
}

@MainActor
extension XCTestCase {
    func captureGroupUI(_ view: NSView, as name: String) throws {
        view.layoutSubtreeIfNeeded()
        let rect = view.bounds
        let bitmap = try XCTUnwrap(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: Int(ceil(rect.width * 2)), pixelsHigh: Int(ceil(rect.height * 2)),
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        bitmap.size = rect.size
        view.effectiveAppearance.performAsCurrentDrawingAppearance { view.cacheDisplay(in: rect, to: bitmap) }
        let data = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
        if name.hasPrefix("chat-"), let directory = ProcessInfo.processInfo.environment["SPLEX_UI_SHOTS"] {
            try data.write(to: URL(fileURLWithPath: directory, isDirectory: true).appendingPathComponent(name + ".png"))
        }
        let picture = XCTAttachment(data: data, uniformTypeIdentifier: "public.png")
        picture.name = name
        picture.lifetime = .keepAlways
        add(picture)
    }
}
