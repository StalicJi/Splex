import AppKit
import XCTest
@testable import Splex

@MainActor
final class TerminalCommandTests: XCTestCase {
    func testContextMenuDispatchesToClickedPaneAfterActivePaneChanges() throws {
        let area = TerminalAreaView(frame: NSRect(x: 0, y: 0, width: 800, height: 500))
        let clickedPane = PaneID()
        let otherPane = PaneID()
        let clicked = RecordingTerminalSession()
        let other = RecordingTerminalSession()
        let panes: [PaneID: PaneContent] = [
            clickedPane: .live(SessionID(), clicked), otherPane: .live(SessionID(), other),
        ]
        let layout = SplitTree(pane: clickedPane).inserting(otherPane, beside: clickedPane, at: .right)
        area.display(layout: layout, panes: panes, activePane: clickedPane, isLive: { _ in true })

        var openedLinks: [URL] = []
        let link = try XCTUnwrap(URL(string: "https://example.com/clicked"))
        let request = TerminalContextMenuRequest(
            hadSelection: true, link: TerminalContextMenuLink(open: { openedLinks.append(link) }))
        let menu = try XCTUnwrap(clicked.makeContextMenu?(request), "點到的 session 應能向終端機區域取得選單")
        area.display(layout: layout, panes: panes, activePane: otherPane, isLive: { _ in true })
        XCTAssertTrue(area.activeTerminalView === other.view)

        var paneActions: [(PaneID, PaneHeaderAction)] = []
        area.onPaneAction = { paneActions.append(($0, $1)) }
        for title in ["拷貝", "貼上", "全選", "尋找…", "使用所選範圍尋找", "開啟連結", "清除畫面"] {
            let count = clicked.commands.count
            try choose(title, in: menu)
            XCTAssertEqual(clicked.commands.count, count + 1, title)
            switch (title, clicked.commands.last) {
            case ("拷貝", .copy?), ("貼上", .paste?), ("全選", .selectAll?), ("尋找…", .startSearch?),
                 ("使用所選範圍尋找", .searchSelection?), ("開啟連結", .openLink?), ("清除畫面", .clearScreen?):
                break
            default:
                XCTFail("點到的窗格沒有收到「\(title)」指令")
            }
        }
        for title in ["向右分割", "向下分割", "關閉窗格"] {
            try choose(title, in: menu)
        }
        XCTAssertEqual(clicked.commands.count, 7)
        XCTAssertTrue(other.commands.isEmpty)
        XCTAssertEqual(openedLinks, [link])
        XCTAssertEqual(paneActions.map(\.0), [clickedPane, clickedPane, clickedPane])
        XCTAssertEqual(paneActions.map(\.1), [.splitRight, .splitDown, .close])

        clicked.allowsPaste = false
        let validated = try XCTUnwrap(clicked.makeContextMenu?(request))
        XCTAssertFalse(try item("貼上", in: validated).isEnabled)
        XCTAssertTrue(try item("全選", in: validated).isEnabled)
    }

    func testSessionWithDefaultCapabilitiesDoesNotProduceContextMenu() {
        let session: any TerminalSession = FakeTerminalSession(configuration: TerminalSessionConfiguration())
        let area = TerminalAreaView(frame: NSRect(x: 0, y: 0, width: 800, height: 500))
        let pane = PaneID()
        area.display(layout: SplitTree(pane: pane), panes: [pane: .live(SessionID(), session)],
                     activePane: pane, isLive: { _ in true })

        XCTAssertNil(session.makeContextMenu?(TerminalContextMenuRequest(hadSelection: true, link: nil)))
        XCTAssertFalse(session.canPerform(.selectAll, selectionBeforeClick: true))
    }

    private func item(_ title: String, in menu: NSMenu) throws -> NSMenuItem {
        try XCTUnwrap(menu.items.first {
            ($0.attributedTitle?.string ?? $0.title).prefix { $0 != "\t" } == title
        }, "選單應有「\(title)」")
    }

    private func choose(_ title: String, in menu: NSMenu) throws {
        let item = try item(title, in: menu)
        XCTAssertNotNil(item.target, title)
        XCTAssertTrue(item.isEnabled, title)
        menu.performActionForItem(at: menu.index(of: item))
    }
}

@MainActor
final class RecordingTerminalSession: TerminalSession {
    let view = NSView()
    let title = "zsh"
    var workingDirectory: String?
    weak var delegate: TerminalSessionDelegate?
    let needsCloseConfirmation = false
    var isVisible = true
    let codingAgent: CodingAgent? = nil
    var makeContextMenu: TerminalContextMenuProvider?
    var commandsEnabled = true
    var allowsPaste = true
    private(set) var commands: [TerminalCommand] = []

    func canPerform(_ command: TerminalCommand, selectionBeforeClick: Bool?) -> Bool {
        if case .paste = command { return commandsEnabled && allowsPaste }
        return commandsEnabled
    }

    func perform(_ command: TerminalCommand) {
        commands.append(command)
        if case .openLink(let link) = command { link.open() }
    }

    func sendText(_ text: String) {}
    func sendReturnKey() {}
    func close() {}
}

@MainActor
final class RecordingTerminalEngine: TerminalEngine {
    let needsQuitConfirmation = false
    var onTerminalThemeChange: ((TerminalTheme) -> Void)?

    func makeSession(configuration: TerminalSessionConfiguration) throws -> TerminalSession {
        RecordingTerminalSession()
    }

    func shutdown() {}
}
