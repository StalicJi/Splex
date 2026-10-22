import XCTest
@testable import Splex

@MainActor
private final class ManualScheduler: TerminalSearchScheduling {
    struct Entry {
        var delay: TimeInterval
        var work: @MainActor () -> Void
        var isCancelled = false
    }
    private(set) var entries: [Entry] = []

    func schedule(after delay: TimeInterval, _ work: @escaping @MainActor () -> Void) -> () -> Void {
        entries.append(Entry(delay: delay, work: work))
        let index = entries.count - 1
        return { [weak self] in self?.entries[index].isCancelled = true }
    }

    func fireAll() {
        for entry in entries where !entry.isCancelled { entry.work() }
    }
}

@MainActor
private final class FakePresenter: TerminalSearchPresenting {
    var shown: [TerminalSearchState] = []
    var focusCount = 0
    var hideCount = 0
    func showSearch(_ state: TerminalSearchState) { shown.append(state) }
    func focusSearchField() { focusCount += 1 }
    func hideSearch() { hideCount += 1 }
}

@MainActor
final class TerminalSearchControllerTests: XCTestCase {
    private var actions: [String] = []
    private var pasteboard: NSPasteboard!
    private var scheduler: ManualScheduler!
    private var presenter: FakePresenter!
    private var controller: TerminalSearchController!

    override func setUp() {
        super.setUp()
        actions = []
        pasteboard = NSPasteboard(name: .init("SplexTests.find.\(UUID().uuidString)"))
        scheduler = ManualScheduler()
        presenter = FakePresenter()
        controller = TerminalSearchController(
            perform: { [unowned self] in actions.append($0) },
            pasteboard: pasteboard,
            scheduler: scheduler
        )
        controller.presenter = presenter
    }

    override func tearDown() {
        pasteboard.releaseGlobally()
        super.tearDown()
    }

    private var pasteboardString: String? { pasteboard.string(forType: .string) }

    func testBeginWithNeedleWritesPasteboardAndSearches() {
        controller.begin(needle: "x")
        XCTAssertEqual(actions, ["search:x"])
        XCTAssertEqual(pasteboardString, "x")
        XCTAssertEqual(presenter.shown.last?.needle, "x")
        XCTAssertEqual(presenter.focusCount, 1)
    }

    func testBeginWithoutNeedleReadsPasteboard() {
        pasteboard.clearContents()
        pasteboard.setString("err", forType: .string)
        controller.begin(needle: nil)
        XCTAssertEqual(controller.state?.needle, "err")
        XCTAssertEqual(actions, ["search:err"])
    }

    func testBeginWithEmptyPasteboardSendsNothing() {
        pasteboard.clearContents()
        controller.begin(needle: nil)
        XCTAssertEqual(controller.state?.needle, "")
        XCTAssertEqual(actions, [])
        XCTAssertEqual(presenter.shown.count, 1)
        XCTAssertEqual(presenter.focusCount, 1)
    }

    func testBeginWhileSearchingKeepsNeedleAndRefocuses() {
        controller.begin(needle: "abc")
        actions.removeAll()
        controller.begin(needle: nil)
        XCTAssertEqual(actions, [])
        XCTAssertEqual(controller.state?.needle, "abc")
        XCTAssertEqual(presenter.focusCount, 2)
        controller.begin(needle: "xyz")
        XCTAssertEqual(actions, ["search:xyz"])
        XCTAssertEqual(pasteboardString, "xyz")
    }

    func testShortNeedleIsDelayedAndOnlyLastIsSent() {
        pasteboard.clearContents()
        controller.begin(needle: nil)
        controller.needleDidChange("a")
        controller.needleDidChange("ab")
        XCTAssertEqual(actions, [])
        XCTAssertTrue(scheduler.entries[0].isCancelled)
        scheduler.fireAll()
        XCTAssertEqual(actions, ["search:ab"])
        XCTAssertEqual(pasteboardString, "ab")
    }

    func testLongOrEmptyNeedleIsSentImmediately() {
        pasteboard.clearContents()
        controller.begin(needle: nil)
        controller.needleDidChange("abc")
        XCTAssertEqual(actions, ["search:abc"])
        controller.needleDidChange("")
        XCTAssertEqual(actions, ["search:abc", "search:"])
    }

    func testSameNormalizedNeedleIsNotResent() {
        pasteboard.clearContents()
        controller.begin(needle: nil)
        controller.needleDidChange("a b")
        let sentCount = actions.count
        let scheduledCount = scheduler.entries.count
        controller.needleDidChange("a\nb")
        XCTAssertEqual(actions.count, sentCount)
        XCTAssertEqual(scheduler.entries.count, scheduledCount)
    }

    func testNextAndPreviousSendNavigation() {
        controller.begin(needle: "abc")
        controller.next()
        controller.previous()
        XCTAssertEqual(actions.suffix(2), ["navigate_search:next", "navigate_search:previous"])
    }

    func testNextFlushesPendingNeedle() {
        pasteboard.clearContents()
        controller.begin(needle: nil)
        controller.needleDidChange("ab")
        controller.next()
        XCTAssertEqual(actions, ["search:ab", "navigate_search:next"])
        XCTAssertTrue(scheduler.entries[0].isCancelled)
        scheduler.fireAll()
        XCTAssertEqual(actions.count, 2, "已送出的搜尋不能在排程觸發時重送")
    }

    func testRequestEndSendsEndSearchWithoutHiding() {
        controller.begin(needle: "abc")
        controller.requestEnd()
        XCTAssertEqual(actions.last, "end_search")
        XCTAssertNotNil(controller.state)
        XCTAssertEqual(presenter.hideCount, 0)
    }

    func testEndHidesAndIgnoresLateCallbacks() {
        controller.begin(needle: "abc")
        controller.update(total: 3)
        controller.update(selected: 0)
        XCTAssertEqual(presenter.shown.last?.counterText, "1/3")

        controller.end()
        XCTAssertNil(controller.state)
        XCTAssertEqual(presenter.hideCount, 1)
        let shownCount = presenter.shown.count
        controller.update(total: 5)
        XCTAssertNil(controller.state)
        XCTAssertEqual(presenter.shown.count, shownCount)

        controller.begin(needle: "abc")
        controller.update(total: -1)
        XCTAssertNil(controller.state?.total)
    }

    func testStopCancelsPendingAndIgnoresEverything() {
        pasteboard.clearContents()
        controller.begin(needle: nil)
        controller.needleDidChange("ab")
        controller.stop()
        scheduler.fireAll()
        XCTAssertFalse(actions.contains("search:ab"))
        controller.begin(needle: "x")
        XCTAssertEqual(actions, [])
        XCTAssertNil(controller.state)
    }

    func testRefreshFromPasteboardReplacesOnlyWhenDifferent() {
        controller.refreshFromPasteboard()
        XCTAssertEqual(actions, [])

        controller.begin(needle: "abc")
        actions.removeAll()
        pasteboard.clearContents()
        pasteboard.setString("def", forType: .string)
        controller.refreshFromPasteboard()
        XCTAssertEqual(actions, ["search:def"])
        XCTAssertEqual(controller.state?.needle, "def")
        controller.refreshFromPasteboard()
        XCTAssertEqual(actions, ["search:def"])
    }
}
