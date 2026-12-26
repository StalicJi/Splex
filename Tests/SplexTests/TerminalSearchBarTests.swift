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
    private var fieldFocusCount = 0

    override func setUp() async throws {
        try await super.setUp()
        actions = []
        fieldFocusCount = 0
        pasteboard = NSPasteboard(name: .init("SplexTests.find.\(UUID().uuidString)"))
        controller = TerminalSearchController(
            perform: { [unowned self] in actions.append($0) },
            findPasteboard: TerminalFindPasteboard(pasteboard: pasteboard),
            scheduler: NoopScheduler()
        )
        controller.begin(needle: "abc")
        bar = TerminalSearchBar()
        bar.bind(to: TerminalSearchTarget(
            controller: controller, terminalFocusView: NSView(), commandResponder: NSResponder(),
            onFieldFocus: { [unowned self] in fieldFocusCount += 1 }))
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

    /// 有字時按 Esc 只還焦點（還給終端機由 `TerminalSearchContainerTests` 驗證），沒字時才結束搜尋。
    func testEscapeEndsOnlyWithoutText() {
        bar.searchField.stringValue = "abc"
        XCTAssertTrue(command(#selector(NSResponder.cancelOperation(_:))))
        XCTAssertFalse(actions.contains("end_search"))

        bar.searchField.stringValue = ""
        XCTAssertTrue(command(#selector(NSResponder.cancelOperation(_:))))
        XCTAssertEqual(actions.last, "end_search")
    }

    func testUnboundBarIgnoresInput() {
        bar.bind(to: nil)
        let count = actions.count
        bar.searchField.stringValue = "error"
        bar.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: bar.searchField))
        try? XCTUnwrap(button(labeled: "往上找")).performClick(nil)
        XCTAssertEqual(actions.count, count)
    }

    /// 標題列上比外框大一級：加高、字與按鈕放大。
    func testSizedForTitlebar() {
        XCTAssertEqual(bar.fittingSize.height, TerminalSearchBar.height)
        XCTAssertEqual(bar.searchField.font?.pointSize, 13)
        XCTAssertGreaterThanOrEqual(bar.fittingSize.width, TerminalSearchBar.minimumWidth)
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

        bar.focusField()

        XCTAssertEqual(fieldFocusCount, 1)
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
        let window = ChromeWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 100),
                                  styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.orderOut(nil) }
        window.contrastOverride = false
        window.contentView?.addSubview(bar)
        bar.appearance = dark
        XCTAssertEqual(bar.layer?.backgroundColor, resolved(Chrome.titlebar, in: dark))
        XCTAssertEqual(bar.layer?.borderColor, resolved(Chrome.hairline(increasesContrast: false), in: dark))

        bar.appearance = light
        XCTAssertEqual(bar.layer?.backgroundColor, resolved(Chrome.titlebar, in: light))
        XCTAssertEqual(bar.layer?.borderColor, resolved(Chrome.hairline(increasesContrast: false), in: light))

        window.contrastOverride = true
        NSWorkspace.shared.notificationCenter.post(
            name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: NSWorkspace.shared)
        XCTAssertEqual(bar.layer?.borderColor, resolved(.separatorColor, in: light))
    }
}
