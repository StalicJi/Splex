import AppKit
import XCTest

@MainActor
final class QuietTestHostTests: XCTestCase {
    func testTestHostKeepsPresentedWindowsTransparentAndIgnoresMouse() throws {
        XCTAssertNotEqual(NSApplication.shared.activationPolicy(), .regular)

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1, height: 1),
            styleMask: .borderless, backing: .buffered, defer: true)
        window.hasShadow = false
        defer { window.orderOut(nil) }
        window.orderFront(nil)
        XCTAssertTrue(window.isVisible)
        assertQuiet(window)

        // 主視窗的斷言失敗時先收起小視窗，避免接著顯示更大的 popover 和 sheet。
        guard window.alphaValue == 0, window.ignoresMouseEvents else { return }
        window.alphaValue = 1
        window.ignoresMouseEvents = false
        assertQuiet(window)

        window.setContentSize(NSSize(width: 160, height: 100))
        let anchor = try XCTUnwrap(window.contentView)

        do {
            let popover = NSPopover()
            let controller = NSViewController()
            controller.view = NSView(frame: NSRect(x: 0, y: 0, width: 80, height: 60))
            popover.contentViewController = controller
            popover.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .maxY)
            defer { popover.close() }
            XCTAssertTrue(popover.isShown)
            assertQuiet(try XCTUnwrap(controller.view.window))
        }

        let sheet = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 80, height: 60),
            styleMask: .titled, backing: .buffered, defer: true)
        window.beginSheet(sheet)
        defer { window.endSheet(sheet) }
        XCTAssertTrue(sheet.isSheet)
        assertQuiet(sheet)
    }

    private func assertQuiet(_ window: NSWindow, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(window.alphaValue, 0, file: file, line: line)
        XCTAssertTrue(window.ignoresMouseEvents, file: file, line: line)
    }
}
