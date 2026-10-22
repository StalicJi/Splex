import XCTest
@testable import Splex

@MainActor
private final class NoopScheduler: TerminalSearchScheduling {
    func schedule(after delay: TimeInterval, _ work: @escaping @MainActor () -> Void) -> () -> Void { {} }
}

/// 容器與 controller 的接線；surface 沒有 attach libghostty，binding action 改由記錄器接收。
@MainActor
final class TerminalSearchContainerTests: XCTestCase {
    private var actions: [String] = []
    private var pasteboard: NSPasteboard!
    private var controller: TerminalSearchController!
    private var surfaceView: GhosttySurfaceView!
    private var container: GhosttyTerminalContainerView!

    override func setUp() async throws {
        try await super.setUp()
        actions = []
        pasteboard = NSPasteboard(name: .init("SplexTests.find.\(UUID().uuidString)"))
        controller = TerminalSearchController(
            perform: { [unowned self] in actions.append($0) },
            findPasteboard: TerminalFindPasteboard(pasteboard: pasteboard),
            scheduler: NoopScheduler()
        )
        surfaceView = GhosttySurfaceView(frame: NSRect(x: 0, y: 0, width: 800, height: 400))
        container = GhosttyTerminalContainerView(surfaceView: surfaceView, search: controller)
    }

    override func tearDown() {
        pasteboard.releaseGlobally()
        super.tearDown()
    }

    private func validate(_ action: Selector) -> Bool {
        container.validateUserInterfaceItem(NSMenuItem(title: "", action: action, keyEquivalent: ""))
    }

    private func makeWindow() -> NSWindow {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 400),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        addTeardownBlock { window.close() }
        return window
    }

    private func isFocusInside(_ view: NSView, of window: NSWindow) -> Bool {
        (window.firstResponder as? NSView)?.isDescendant(of: view) ?? false
    }

    func testShowAndHideSearchBar() throws {
        XCTAssertNil(container.searchBar, "還沒搜尋前不建立搜尋列")

        controller.begin(needle: "abc")

        let bar = try XCTUnwrap(container.searchBar)
        XCTAssertFalse(bar.isHidden)
        XCTAssertTrue(bar.superview === container, "搜尋列是容器的子 View，不是 surface 的")
        XCTAssertTrue(surfaceView.subviews.isEmpty)
        XCTAssertEqual(bar.searchField.stringValue, "abc")

        controller.end()
        XCTAssertTrue(bar.isHidden)

        controller.begin(needle: "xyz")
        XCTAssertTrue(container.searchBar === bar, "再次搜尋重用同一個搜尋列")
        XCTAssertFalse(bar.isHidden)
    }

    /// 搜尋列一加進容器、還沒排版前，寬度就要放得下內容；寬度為 0 時排版會出現
    /// 「Unable to simultaneously satisfy constraints」（2026-10-22 實機 log 發現）。
    func testNewSearchBarFitsItsContentBeforeLayout() throws {
        controller.begin(needle: "abc")
        let bar = try XCTUnwrap(container.searchBar)

        XCTAssertGreaterThanOrEqual(bar.frame.width, bar.fittingSize.width, "建立時的寬度要容得下輸入框、計數與按鈕")
        XCTAssertGreaterThanOrEqual(bar.frame.height, bar.fittingSize.height)
    }

    func testSearchBarStaysInsideNarrowPane() throws {
        controller.begin(needle: "abc")
        let bar = try XCTUnwrap(container.searchBar)

        container.frame = NSRect(x: 0, y: 0, width: 800, height: 400)
        container.layoutSubtreeIfNeeded()
        XCTAssertEqual(bar.frame.width, 280)
        XCTAssertEqual(bar.frame.maxX, 788)
        XCTAssertEqual(bar.frame.maxY, 388)
        XCTAssertGreaterThan(bar.frame.height, 0)

        container.frame = NSRect(x: 0, y: 0, width: 200, height: 400)
        container.layoutSubtreeIfNeeded()
        XCTAssertEqual(bar.frame.width, 176)
        XCTAssertEqual(bar.frame.minX, 12)
        XCTAssertEqual(bar.frame.maxX, 188)
        XCTAssertEqual(surfaceView.frame, container.bounds, "surface 仍填滿容器")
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

    func testHideReturnsFocusFromBarToSurface() throws {
        let window = makeWindow()
        let otherField = NSTextField(frame: NSRect(x: 0, y: 0, width: 100, height: 22))
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 800, height: 400))
        container.frame = root.bounds
        root.addSubview(container)
        root.addSubview(otherField)
        window.contentView = root

        controller.begin(needle: "abc")
        let bar = try XCTUnwrap(container.searchBar)
        XCTAssertTrue(isFocusInside(bar, of: window), "開始搜尋時焦點在搜尋框")

        controller.end()
        XCTAssertTrue(window.firstResponder === surfaceView, "焦點原本在搜尋列，就還給 surface")

        controller.begin(needle: "abc")
        XCTAssertTrue(window.makeFirstResponder(otherField))
        controller.end()
        XCTAssertTrue(isFocusInside(otherField, of: window), "焦點原本在別處就不動")
    }

    func testSearchBarCallbacksRouteThroughSurface() throws {
        let window = makeWindow()
        window.contentView = container
        var surfaceFocusCount = 0
        surfaceView.onBecomeFirstResponder = { surfaceFocusCount += 1 }

        controller.begin(needle: "abc")
        XCTAssertEqual(surfaceFocusCount, 1, "輸入框取得焦點視同這個窗格取得焦點")

        let bar = try XCTUnwrap(container.searchBar)
        bar.onRequestTerminalFocus?()
        XCTAssertTrue(window.firstResponder === surfaceView)
    }
}
