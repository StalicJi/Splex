import XCTest
@testable import Splex

@MainActor
private final class NoopScheduler: TerminalSearchScheduling {
    func schedule(after delay: TimeInterval, _ work: @escaping @MainActor () -> Void) -> () -> Void { {} }
}

/// 標題列搜尋列綁定窗格後與容器、controller 的接線；surface 沒有 attach libghostty，binding action 改由記錄器接收。
/// 搜尋列和終端機是兄弟 View（App 裡搜尋列在標題列），不在終端機的 responder chain 上。
@MainActor
final class TerminalSearchContainerTests: XCTestCase {
    private var actions: [String] = []
    private var pasteboard: NSPasteboard!
    private var controller: TerminalSearchController!
    private var surfaceView: GhosttySurfaceView!
    private var container: GhosttyTerminalContainerView!
    private var bar: TerminalSearchBar!
    private var surfaceFocusCount = 0

    override func setUp() async throws {
        try await super.setUp()
        actions = []
        surfaceFocusCount = 0
        pasteboard = NSPasteboard(name: .init("SplexTests.find.\(UUID().uuidString)"))
        controller = makeController()
        surfaceView = GhosttySurfaceView(frame: NSRect(x: 0, y: 0, width: 800, height: 400))
        container = GhosttyTerminalContainerView(surfaceView: surfaceView, search: controller)
        bar = TerminalSearchBar()
        bar.bind(to: target(controller: controller, focusView: surfaceView, commandResponder: container))
    }

    override func tearDown() {
        pasteboard.releaseGlobally()
        super.tearDown()
    }

    private func makeController() -> TerminalSearchController {
        TerminalSearchController(
            perform: { [unowned self] in actions.append($0) },
            findPasteboard: TerminalFindPasteboard(pasteboard: pasteboard),
            scheduler: NoopScheduler()
        )
    }

    private func target(
        controller: TerminalSearchController, focusView: NSView, commandResponder: NSResponder
    ) -> TerminalSearchTarget {
        TerminalSearchTarget(
            controller: controller, terminalFocusView: focusView, commandResponder: commandResponder,
            onFieldFocus: { [unowned self] in surfaceFocusCount += 1 })
    }

    private func validate(_ action: Selector) -> Bool {
        container.validateUserInterfaceItem(NSMenuItem(title: "", action: action, keyEquivalent: ""))
    }

    /// 終端機與搜尋列並排放進視窗，另外放一個輸入框代表 Sidebar 等其他地方。
    @discardableResult
    private func makeWindow() -> (NSWindow, NSTextField) {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 400),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        addTeardownBlock { window.close() }
        let otherField = NSTextField(frame: NSRect(x: 0, y: 0, width: 100, height: 22))
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 800, height: 400))
        container.frame = root.bounds
        bar.frame = NSRect(x: 400, y: 360, width: TerminalSearchBar.preferredWidth, height: TerminalSearchBar.height)
        root.addSubview(container)
        root.addSubview(bar)
        root.addSubview(otherField)
        window.contentView = root
        return (window, otherField)
    }

    private func isFocusInside(_ view: NSView, of window: NSWindow) -> Bool {
        (window.firstResponder as? NSView)?.isDescendant(of: view) ?? false
    }

    func testShowAndHideFollowSearch() {
        XCTAssertTrue(bar.isHidden, "還沒搜尋前不顯示")
        XCTAssertTrue(surfaceView.subviews.isEmpty, "搜尋列不放進 surface 或容器")

        controller.begin(needle: "abc")
        XCTAssertFalse(bar.isHidden)
        XCTAssertEqual(bar.searchField.stringValue, "abc")

        controller.end()
        XCTAssertTrue(bar.isHidden)
    }

    /// 分割窗格各自保留搜尋：搜尋列換綁定時顯示新窗格的狀態，換回來照原樣顯示。
    func testRebindingShowsEachPaneOwnSearch() {
        let otherController = makeController()
        let otherSurface = GhosttySurfaceView(frame: .zero)
        let otherTarget = target(
            controller: otherController, focusView: otherSurface,
            commandResponder: GhosttyTerminalContainerView(surfaceView: otherSurface, search: otherController))
        let firstTarget = bar.target
        controller.begin(needle: "abc")

        bar.bind(to: otherTarget)
        XCTAssertTrue(bar.isHidden, "換到沒在搜尋的窗格就收起")
        XCTAssertNil(controller.presenter, "不在作用中的窗格不再推狀態給搜尋列")
        controller.update(total: 7)
        XCTAssertTrue(bar.isHidden, "背景窗格的結果更新不會讓搜尋列出現")

        otherController.begin(needle: "xyz")
        XCTAssertFalse(bar.isHidden)
        XCTAssertEqual(bar.searchField.stringValue, "xyz")

        bar.bind(to: firstTarget)
        XCTAssertFalse(bar.isHidden)
        XCTAssertEqual(bar.searchField.stringValue, "abc")
        XCTAssertEqual(bar.counterText, "-/7", "換回來時顯示背景期間更新的結果")

        bar.bind(to: nil)
        XCTAssertTrue(bar.isHidden, "終端機被蓋住時收起")
        XCTAssertNotNil(controller.state, "搜尋狀態仍留在窗格裡")
    }

    func testFindItemsValidateAgainstSearchState() {
        XCTAssertFalse(validate(#selector(GhosttyTerminalContainerView.findNext(_:))))
        XCTAssertFalse(validate(#selector(GhosttyTerminalContainerView.findPrevious(_:))))
        XCTAssertFalse(validate(#selector(GhosttyTerminalContainerView.startSearch(_:))), "沒有 surface")
        XCTAssertFalse(validate(#selector(GhosttyTerminalContainerView.searchSelection(_:))), "沒有選取")

        controller.begin(needle: "abc")

        XCTAssertTrue(validate(#selector(GhosttyTerminalContainerView.findNext(_:))))
        XCTAssertTrue(validate(#selector(GhosttyTerminalContainerView.findPrevious(_:))))
        container.findNext(nil)
        XCTAssertEqual(actions.last, "navigate_search:next")
        container.findPrevious(nil)
        XCTAssertEqual(actions.last, "navigate_search:previous")

        controller.update(total: 0)
        XCTAssertFalse(validate(#selector(GhosttyTerminalContainerView.findNext(_:))), "沒有結果時與搜尋列的按鈕一致")
        XCTAssertFalse(validate(#selector(GhosttyTerminalContainerView.findPrevious(_:))))
    }

    func testHideReturnsFocusFromBarToSurface() {
        let (window, otherField) = makeWindow()

        controller.begin(needle: "abc")
        XCTAssertTrue(isFocusInside(bar, of: window), "開始搜尋時焦點在搜尋框")

        controller.end()
        XCTAssertTrue(window.firstResponder === surfaceView, "焦點原本在搜尋列，就還給 surface")

        controller.begin(needle: "abc")
        XCTAssertTrue(window.makeFirstResponder(otherField))
        controller.end()
        XCTAssertTrue(isFocusInside(otherField, of: window), "焦點原本在別處就不動")
    }

    /// 焦點在搜尋框時換了作用中窗格：交還給視窗，由上層把焦點給新的作用中終端機，字不會打進別的窗格的搜尋。
    func testRebindingWhileTypingGivesUpFocus() {
        let (window, _) = makeWindow()
        controller.begin(needle: "abc")
        XCTAssertTrue(isFocusInside(bar, of: window))

        let otherController = makeController()
        otherController.begin(needle: "xyz")
        bar.bind(to: target(controller: otherController, focusView: NSView(), commandResponder: NSResponder()))

        XCTAssertTrue(window.firstResponder === window)
        XCTAssertEqual(bar.searchField.stringValue, "xyz")
    }

    func testFieldFocusAndEscapeRouteThroughTarget() {
        let (window, _) = makeWindow()

        controller.begin(needle: "abc")
        XCTAssertEqual(surfaceFocusCount, 1, "輸入框取得焦點視同這個窗格取得焦點")

        bar.searchField.stringValue = "abc"
        XCTAssertTrue(bar.control(
            bar.searchField, textView: NSTextView(), doCommandBy: #selector(NSResponder.cancelOperation(_:))))
        XCTAssertTrue(window.firstResponder === surfaceView, "有字時按 Esc 把焦點還給終端機")
        XCTAssertFalse(bar.isHidden, "搜尋列保留")
    }

    /// 搜尋列不在終端機的 responder chain 上，選單的搜尋指令要由搜尋列轉給容器。
    func testMenuCommandsFromSearchFieldReachContainer() throws {
        let (window, _) = makeWindow()
        controller.begin(needle: "abc")
        let fieldEditor = try XCTUnwrap(window.firstResponder)

        XCTAssertTrue(fieldEditor.tryToPerform(#selector(GhosttyTerminalContainerView.findNext(_:)), with: nil))
        XCTAssertEqual(actions.last, "navigate_search:next")
        XCTAssertTrue(fieldEditor.tryToPerform(#selector(GhosttyTerminalContainerView.findPrevious(_:)), with: nil))
        XCTAssertEqual(actions.last, "navigate_search:previous")

        // 選單驗證：沿 responder chain 找到搜尋列，啟用判斷與容器一致。
        let item = NSMenuItem(title: "", action: #selector(GhosttyTerminalContainerView.findNext(_:)), keyEquivalent: "")
        XCTAssertTrue(bar.validateUserInterfaceItem(item))
        controller.update(total: 0)
        XCTAssertFalse(bar.validateUserInterfaceItem(item), "沒有結果時停用，與容器相同")
        bar.bind(to: nil)
        XCTAssertFalse(bar.validateUserInterfaceItem(item), "沒有綁定窗格時停用")
    }
}
