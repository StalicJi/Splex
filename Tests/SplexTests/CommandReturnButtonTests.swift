import AppKit
import XCTest
@testable import Splex

/// `CommandReturnButton` 的 ⌘↩ 要交給鍵盤焦點所在的那個視窗的按鈕。
///
/// 實機上 NSPopover 不會成為 key window：⌘↩ 事件標記的是主視窗，主視窗的 first responder 卻是 popover 裡的文字框
/// （2026-10-22 在 Debug 版用按鍵紀錄確認）。測試的 App 在背景、視窗不會成為 key，所以用 `PopoverFocusWindow`
/// 模擬這個狀態，直接把同一個事件交給兩個按鈕，就像 AppKit 走訪各視窗的 View 一樣。
@MainActor
final class CommandReturnButtonTests: XCTestCase {
    private var windows: [NSWindow] = []

    override func tearDown() async throws {
        windows.forEach { $0.orderOut(nil) }
        windows = []
        try await super.tearDown()
    }

    func testCommandReturnInPopoverTextViewSavesWithoutPasting() throws {
        let paste = Recorder()
        let save = Recorder()
        let main = PopoverFocusWindow()
        let pasteButton = CommandReturnButton(title: "貼到 claude", target: paste, action: #selector(Recorder.fire(_:)))
        main.contentView?.addSubview(pasteButton)
        let popover = makeWindow()
        let saveButton = CommandReturnButton(title: "儲存", target: save, action: #selector(Recorder.fire(_:)))
        let textView = NSTextView()
        popover.contentView?.addSubview(saveButton)
        popover.contentView?.addSubview(textView)
        show(main)
        main.focusedView = textView

        let event = try commandReturn(in: main)

        XCTAssertFalse(pasteButton.performKeyEquivalent(with: event), "焦點在 popover 時主視窗的按鈕不接 ⌘↩")
        XCTAssertTrue(saveButton.performKeyEquivalent(with: event), "焦點所在的 popover 的按鈕接 ⌘↩")
        XCTAssertEqual(paste.count, 0)
        XCTAssertEqual(save.count, 1)
    }

    func testCommandReturnWithFocusInMainWindowPastes() throws {
        let paste = Recorder()
        let main = makeWindow()
        let pasteButton = CommandReturnButton(title: "貼到 claude", target: paste, action: #selector(Recorder.fire(_:)))
        let focus = FocusableView()
        main.contentView?.addSubview(pasteButton)
        main.contentView?.addSubview(focus)
        show(main)
        main.makeFirstResponder(focus)

        XCTAssertTrue(pasteButton.performKeyEquivalent(with: try commandReturn(in: main)))
        XCTAssertEqual(paste.count, 1)
    }

    // MARK: - 輔助

    private func makeWindow() -> NSWindow {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 200), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        windows.append(window)
        return window
    }

    /// 事件要有 windowNumber，視窗得先放到螢幕上。
    private func show(_ window: NSWindow) {
        window.orderFront(nil)
        if !windows.contains(window) { windows.append(window) }
    }

    private func commandReturn(in window: NSWindow) throws -> NSEvent {
        try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0, windowNumber: window.windowNumber,
            context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36))
    }
}

/// 模擬 NSPopover 的按鍵派送：主視窗的 first responder 是別的視窗（popover）裡的 View。
private final class PopoverFocusWindow: NSWindow {
    weak var focusedView: NSView?

    init() {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 300, height: 200), styleMask: [.titled], backing: .buffered, defer: false)
        isReleasedWhenClosed = false
    }

    override var firstResponder: NSResponder? { focusedView ?? super.firstResponder }
}

private final class FocusableView: NSView {
    override var acceptsFirstResponder: Bool { true }
}

private final class Recorder: NSObject {
    private(set) var count = 0
    @objc func fire(_ sender: Any?) { count += 1 }
}
