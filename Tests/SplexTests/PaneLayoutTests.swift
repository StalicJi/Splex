import AppKit
import XCTest
@testable import Splex

/// 版面操作：依方向移動焦點、放大窗格、平均分配、調整分隔線，以及 Ghostty keybind 的轉送。
@MainActor
final class PaneLayoutTests: XCTestCase {
    private var engine = FakeTerminalEngine()
    private let bounds = CGRect(x: 0, y: 0, width: 1000, height: 800)

    private func makeManager() -> WorkspaceManager {
        WorkspaceManager(
            document: WorkspaceDocument(),
            sessions: TerminalSessionManager(engine: engine),
            autosaver: nil,
            directoryExists: { $0 == "/work/a" }, locateConversation: { _ in nil })
    }

    /// 建立左右兩個窗格的 Workspace，右邊（新的）窗格為作用中。
    private func makeTwoPaneWorkspace(
        _ manager: WorkspaceManager
    ) throws -> (workspace: WorkspaceID, left: PaneID, right: PaneID) {
        let id = try manager.createWorkspace(name: "A", workingDirectory: "/work/a", linkToProject: false)
        let left = try XCTUnwrap(manager.workspace(id)?.selectedTab?.activePaneID)
        manager.split(left, placement: .right, in: id)
        let right = try XCTUnwrap(manager.workspace(id)?.selectedTab?.activePaneID)
        XCTAssertNotEqual(left, right)
        return (id, left, right)
    }

    private func tab(_ manager: WorkspaceManager, _ id: WorkspaceID) throws -> TerminalTabModel {
        try XCTUnwrap(manager.workspace(id)?.selectedTab)
    }

    // MARK: - 依方向移動焦點

    func testFocusByDirectionMovesToGeometricNeighbor() throws {
        let manager = makeManager()
        let (id, left, right) = try makeTwoPaneWorkspace(manager)

        manager.focusAdjacentPane(.direction(.left), in: id)
        XCTAssertEqual(try tab(manager, id).activePaneID, left)

        manager.focusAdjacentPane(.direction(.left), in: id)
        XCTAssertEqual(try tab(manager, id).activePaneID, left, "到邊緣時不循環")

        manager.focusAdjacentPane(.direction(.right), in: id)
        XCTAssertEqual(try tab(manager, id).activePaneID, right)
    }

    // MARK: - 放大窗格

    func testToggleZoomShowsOnlyActivePane() throws {
        let manager = makeManager()
        let (id, _, right) = try makeTwoPaneWorkspace(manager)

        manager.toggleZoom(in: id)
        XCTAssertEqual(try tab(manager, id).zoomedPaneID, right)
        XCTAssertEqual(try tab(manager, id).visibleLayout.paneIDs, [right])
        XCTAssertEqual(try tab(manager, id).layout.paneIDs.count, 2, "放大不改變實際版面")

        manager.toggleZoom(in: id)
        XCTAssertNil(try tab(manager, id).zoomedPaneID)
        XCTAssertEqual(try tab(manager, id).visibleLayout.paneIDs.count, 2)
    }

    func testToggleZoomIsIgnoredWithSinglePane() throws {
        let manager = makeManager()
        let id = try manager.createWorkspace(name: "A", workingDirectory: "/work/a", linkToProject: false)
        manager.toggleZoom(in: id)
        XCTAssertNil(try tab(manager, id).zoomedPaneID)
    }

    func testMovingFocusToAnotherPaneEndsZoom() throws {
        let manager = makeManager()
        let (id, left, _) = try makeTwoPaneWorkspace(manager)
        manager.toggleZoom(in: id)

        manager.focusAdjacentPane(.direction(.left), in: id)

        XCTAssertEqual(try tab(manager, id).activePaneID, left)
        XCTAssertNil(try tab(manager, id).zoomedPaneID)
    }

    func testSplittingWhileZoomedEndsZoom() throws {
        let manager = makeManager()
        let (id, _, right) = try makeTwoPaneWorkspace(manager)
        manager.toggleZoom(in: id)

        manager.split(right, placement: .down, in: id)

        XCTAssertNil(try tab(manager, id).zoomedPaneID)
        XCTAssertEqual(try tab(manager, id).visibleLayout.paneIDs.count, 3)
    }

    func testClosingHiddenPaneKeepsZoomButClosingZoomedPaneEndsIt() throws {
        let manager = makeManager()
        let (id, left, right) = try makeTwoPaneWorkspace(manager)
        manager.split(right, placement: .down, in: id)
        let bottom = try tab(manager, id).activePaneID
        manager.toggleZoom(in: id)

        manager.closePane(left, in: id)
        XCTAssertEqual(try tab(manager, id).zoomedPaneID, bottom, "背景窗格的 Shell 結束不影響放大")

        manager.closePane(bottom, in: id)
        XCTAssertNil(try tab(manager, id).zoomedPaneID)
        XCTAssertEqual(try tab(manager, id).activePaneID, right)
    }

    func testZoomIsSavedAndOldDocumentsWithoutZoomStillDecode() throws {
        let manager = makeManager()
        let (id, _, right) = try makeTwoPaneWorkspace(manager)
        manager.toggleZoom(in: id)
        let zoomed = try tab(manager, id)

        let data = try JSONEncoder().encode(zoomed)
        XCTAssertEqual(try JSONDecoder().decode(TerminalTabModel.self, from: data).zoomedPaneID, right)

        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        json.removeValue(forKey: "zoomedPaneID")
        let oldData = try JSONSerialization.data(withJSONObject: json)
        XCTAssertNil(try JSONDecoder().decode(TerminalTabModel.self, from: oldData).zoomedPaneID)
    }

    // MARK: - 平均分配與調整大小

    func testEqualizeAndResizeUpdateRatio() throws {
        let manager = makeManager()
        let (id, _, _) = try makeTwoPaneWorkspace(manager)
        let tabID = try tab(manager, id).id

        manager.setSplitRatio(0.8, at: [], tab: tabID, in: id)
        manager.equalizeSplits(in: id)
        XCTAssertEqual(try tab(manager, id).layout.ratio(at: []), 0.5)

        // 作用中的是右邊窗格，往左移 100 點（寬 1000）→ 0.4。
        manager.resizeSplit(.left, by: 100, in: bounds, workspaceID: id)
        XCTAssertEqual(try tab(manager, id).layout.ratio(at: []) ?? 0, 0.4, accuracy: 0.0001)
    }

    // MARK: - Ghostty keybind 轉送

    func testTerminalLayoutRequestsAreHandled() throws {
        let manager = makeManager()
        let (id, left, right) = try makeTwoPaneWorkspace(manager)
        let rightSession = try XCTUnwrap(engine.createdSessions.last)
        // 實際的終端機 View 放在 TerminalAreaView 裡，調整大小時以它的大小換算比例。
        let container = NSView(frame: bounds)
        container.addSubview(rightSession.view)

        XCTAssertTrue(manager.terminalSession(rightSession, didRequest: .resizeSplit(.right, amount: 100)))
        XCTAssertEqual(try tab(manager, id).layout.ratio(at: []) ?? 0, 0.6, accuracy: 0.0001)

        XCTAssertTrue(manager.terminalSession(rightSession, didRequest: .equalizeSplits))
        XCTAssertEqual(try tab(manager, id).layout.ratio(at: []), 0.5)

        XCTAssertTrue(manager.terminalSession(rightSession, didRequest: .toggleSplitZoom))
        XCTAssertEqual(try tab(manager, id).zoomedPaneID, right)
        XCTAssertTrue(manager.terminalSession(rightSession, didRequest: .toggleSplitZoom))

        XCTAssertTrue(manager.terminalSession(rightSession, didRequest: .focusPane(.direction(.left))))
        XCTAssertEqual(try tab(manager, id).activePaneID, left)
    }
}
