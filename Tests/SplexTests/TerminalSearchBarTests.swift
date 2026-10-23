import XCTest
@testable import Splex

@MainActor
private final class NoopScheduler: TerminalSearchScheduling {
    func schedule(after delay: TimeInterval, _ work: @escaping @MainActor () -> Void) -> () -> Void { {} }
}

@MainActor
final class TerminalSearchBarTests: XCTestCase {
    private var actions: [String] = []
    private var pasteboard: NSPasteboard!
    private var controller: TerminalSearchController!
    private var bar: TerminalSearchBar!

    override func setUp() async throws {
        try await super.setUp()
        actions = []
        pasteboard = NSPasteboard(name: .init("SplexTests.find.\(UUID().uuidString)"))
        controller = TerminalSearchController(
            perform: { [unowned self] in actions.append($0) },
            findPasteboard: TerminalFindPasteboard(pasteboard: pasteboard),
            scheduler: NoopScheduler()
        )
        controller.begin(needle: "abc")
        bar = TerminalSearchBar(controller: controller)
    }

    override func tearDown() {
        pasteboard.releaseGlobally()
        super.tearDown()
    }

    private func command(_ selector: Selector) -> Bool {
        bar.control(bar.searchField, textView: NSTextView(), doCommandBy: selector)
    }

    private func button(labeled label: String) -> NSButton? {
        func search(in view: NSView) -> NSButton? {
            if let found = view as? NSButton, found.accessibilityLabel() == label { return found }
            for subview in view.subviews { if let found = search(in: subview) { return found } }
            return nil
        }
        return search(in: bar)
    }

    func testReturnFindsOlderAndShiftReturnFindsNewer() {
        XCTAssertTrue(command(#selector(NSResponder.insertNewline(_:))))
        XCTAssertEqual(actions.last, "navigate_search:next")
        bar.modifierFlags = { .shift }
        XCTAssertTrue(command(#selector(NSResponder.insertNewline(_:))))
        XCTAssertEqual(actions.last, "navigate_search:previous")
    }

    func testEscapeWithTextReturnsFocusAndWithoutTextEnds() {
        var focusRequests = 0
        bar.onRequestTerminalFocus = { focusRequests += 1 }
        bar.searchField.stringValue = "abc"
        XCTAssertTrue(command(#selector(NSResponder.cancelOperation(_:))))
        XCTAssertEqual(focusRequests, 1)
        XCTAssertFalse(actions.contains("end_search"))

        bar.searchField.stringValue = ""
        XCTAssertTrue(command(#selector(NSResponder.cancelOperation(_:))))
        XCTAssertEqual(actions.last, "end_search")
        XCTAssertEqual(focusRequests, 1)
    }

    func testOtherCommandsAreNotHandled() {
        XCTAssertFalse(command(#selector(NSResponder.moveUp(_:))))
    }

    func testButtonTooltipsNameDirectionAndShortcut() throws {
        XCTAssertEqual(try XCTUnwrap(button(labeled: "往上找")).toolTip, "尋找下一個：往上（⌘G）")
        XCTAssertEqual(try XCTUnwrap(button(labeled: "往下找")).toolTip, "尋找上一個：往下（⇧⌘G）")
    }

    func testButtonsDriveController() throws {
        try XCTUnwrap(button(labeled: "往上找")).performClick(nil)
        XCTAssertEqual(actions.last, "navigate_search:next")
        try XCTUnwrap(button(labeled: "往下找")).performClick(nil)
        XCTAssertEqual(actions.last, "navigate_search:previous")
        try XCTUnwrap(button(labeled: "結束搜尋")).performClick(nil)
        XCTAssertEqual(actions.last, "end_search")
    }

    func testCounterAndButtonsFollowState() {
        bar.update(with: .init(needle: "abc", total: 12, selected: 11))
        XCTAssertEqual(bar.counterText, "12/12")
        XCTAssertTrue(bar.isOlderEnabled, "導覽會循環，盡頭也可用")
        XCTAssertTrue(bar.isNewerEnabled)

        bar.update(with: .init(needle: "abc", total: 0))
        XCTAssertEqual(bar.counterText, "無結果")
        XCTAssertFalse(bar.isOlderEnabled)
        XCTAssertFalse(bar.isNewerEnabled)
    }

    func testTypingForwardsNeedle() {
        bar.searchField.stringValue = "error"
        bar.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: bar.searchField))
        XCTAssertEqual(actions.last, "search:error")
    }

    func testUpdateDoesNotRewriteFieldWithSameNeedle() {
        bar.searchField.stringValue = "a\nb"
        bar.update(with: .init(needle: "a b"))
        XCTAssertEqual(bar.searchField.stringValue, "a\nb")
        bar.update(with: .init(needle: "zzz"))
        XCTAssertEqual(bar.searchField.stringValue, "zzz")
    }

    /// 注音等輸入法組字中，stringValue 已含組字文字但 controlTextDidChange 還沒觸發；
    /// 這時 libghostty 回報結果造成的 update(with:) 不能改寫輸入框，否則組字被提前確認並送出搜尋。
    func testUpdateKeepsMarkedTextWhileComposing() throws {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 100),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        addTeardownBlock { window.close() }
        window.contentView?.addSubview(bar)
        bar.frame = NSRect(x: 0, y: 0, width: TerminalSearchBar.preferredWidth, height: 30)
        bar.focusField()
        let editor = try XCTUnwrap(bar.searchField.currentEditor() as? NSTextView)
        editor.insertText("ab", replacementRange: NSRange(location: NSNotFound, length: 0))
        XCTAssertEqual(controller.state?.needle, "ab")
        editor.setMarkedText("ㄘㄨㄛ", selectedRange: NSRange(location: 3, length: 0),
                             replacementRange: NSRange(location: NSNotFound, length: 0))
        XCTAssertTrue(editor.hasMarkedText())
        let searchCount = actions.filter { $0.hasPrefix("search:") }.count

        bar.update(with: .init(needle: "ab", total: 5, selected: 0))

        XCTAssertTrue(editor.hasMarkedText(), "組字不能被結果更新打斷")
        XCTAssertEqual(actions.filter { $0.hasPrefix("search:") }.count, searchCount, "組字中不能送出搜尋")
        XCTAssertEqual(bar.counterText, "1/5")
        XCTAssertTrue(bar.isOlderEnabled)
        XCTAssertTrue(bar.isNewerEnabled)
    }

    func testFieldFocusNotifies() throws {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 100),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView?.addSubview(bar)
        bar.frame = NSRect(x: 0, y: 0, width: TerminalSearchBar.preferredWidth, height: 30)
        bar.update(with: .init(needle: "abc"))
        var focusCount = 0
        bar.onFieldFocus = { focusCount += 1 }

        bar.focusField()

        XCTAssertEqual(focusCount, 1)
        let editor = try XCTUnwrap(bar.searchField.currentEditor())
        XCTAssertEqual(editor.selectedRange, NSRange(location: 0, length: 3))
    }

    func testColorsFollowAppearanceChange() throws {
        func resolved(_ color: NSColor, in appearance: NSAppearance) -> CGColor {
            var result: CGColor?
            appearance.performAsCurrentDrawingAppearance { result = color.cgColor }
            return result!
        }
        let dark = try XCTUnwrap(NSAppearance(named: .darkAqua))
        let light = try XCTUnwrap(NSAppearance(named: .aqua))

        bar.appearance = dark
        XCTAssertEqual(bar.layer?.backgroundColor, resolved(.windowBackgroundColor, in: dark))
        XCTAssertEqual(bar.layer?.borderColor, resolved(.separatorColor, in: dark))

        bar.appearance = light
        XCTAssertEqual(bar.layer?.backgroundColor, resolved(.windowBackgroundColor, in: light))
        XCTAssertEqual(bar.layer?.borderColor, resolved(.separatorColor, in: light))
    }
}
