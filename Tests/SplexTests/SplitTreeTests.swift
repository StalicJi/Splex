import XCTest
@testable import Splex

final class SplitTreeTests: XCTestCase {
    private let a = PaneID()
    private let b = PaneID()
    private let c = PaneID()

    func testInsertRightPlacesNewPaneAfterExisting() {
        let tree = SplitTree(pane: a).inserting(b, beside: a, at: .right)
        XCTAssertEqual(tree.paneIDs, [a, b])
        guard case .split(let axis, let ratio, _, _) = tree.root else { return XCTFail("應該產生分割節點") }
        XCTAssertEqual(axis, .horizontal)
        XCTAssertEqual(ratio, 0.5)
    }

    func testInsertUpPlacesNewPaneBeforeExistingVertically() {
        let tree = SplitTree(pane: a).inserting(b, beside: a, at: .up)
        XCTAssertEqual(tree.paneIDs, [b, a])
        guard case .split(let axis, _, _, _) = tree.root else { return XCTFail("應該產生分割節點") }
        XCTAssertEqual(axis, .vertical)
    }

    func testInsertNextToUnknownPaneLeavesTreeUnchanged() {
        let tree = SplitTree(pane: a)
        XCTAssertEqual(tree.inserting(b, beside: c, at: .right), tree)
    }

    /// 拖進來的整個 Tab 放在窗格下方：保留它原本的左右分割，整棵子樹與原窗格上下堆疊。
    func testInsertSubtreeKeepsItsOwnSplit() {
        let dragged = SplitTree(pane: b).inserting(c, beside: b, at: .right)
        let tree = SplitTree(pane: a).inserting(dragged, beside: a, at: .down)
        XCTAssertEqual(tree.paneIDs, [a, b, c])
        guard case .split(let axis, _, let first, let second) = tree.root else { return XCTFail("應該產生分割節點") }
        XCTAssertEqual(axis, .vertical)
        XCTAssertEqual(first, .pane(id: a))
        XCTAssertEqual(second, dragged.root)
    }

    func testRemovingPaneCollapsesSplitIntoSibling() {
        let tree = SplitTree(pane: a)
            .inserting(b, beside: a, at: .right)
            .inserting(c, beside: b, at: .down)
        let removed = tree.removing(b)
        XCTAssertEqual(removed?.paneIDs, [a, c])
    }

    func testRemovingLastPaneReturnsNil() {
        XCTAssertNil(SplitTree(pane: a).removing(a))
    }

    func testNeighborWrapsAround() {
        let tree = SplitTree(pane: a).inserting(b, beside: a, at: .right).inserting(c, beside: b, at: .right)
        XCTAssertEqual(tree.neighbor(of: a, .next), b)
        XCTAssertEqual(tree.neighbor(of: c, .next), a)
        XCTAssertEqual(tree.neighbor(of: a, .previous), c)
        XCTAssertNil(SplitTree(pane: a).neighbor(of: a, .next))
    }

    func testLayoutSplitsBoundsByRatioWithDivider() {
        let tree = SplitTree(pane: a).inserting(b, beside: a, at: .right)
        let layout = tree.layout(in: CGRect(x: 0, y: 0, width: 201, height: 100), dividerThickness: 1)

        XCTAssertEqual(layout.paneFrames[a], CGRect(x: 0, y: 0, width: 100, height: 100))
        XCTAssertEqual(layout.paneFrames[b], CGRect(x: 101, y: 0, width: 100, height: 100))
        XCTAssertEqual(layout.dividers.count, 1)
        XCTAssertEqual(layout.dividers[0].frame, CGRect(x: 100, y: 0, width: 1, height: 100))
    }

    func testSettingRatioIsClampedAndTargetsPath() {
        let tree = SplitTree(pane: a).inserting(b, beside: a, at: .right).inserting(c, beside: b, at: .down)
        let updated = tree.settingRatio(0.99, at: [true])

        guard case .split(_, let rootRatio, _, let second) = updated.root,
              case .split(_, let innerRatio, _, _) = second else { return XCTFail("版面結構不符") }
        XCTAssertEqual(rootRatio, 0.5, "根節點比例不應改變")
        XCTAssertEqual(innerRatio, SplitTree.maximumRatio)
    }

    func testDividerConvertsDragLocationToRatio() {
        let tree = SplitTree(pane: a).inserting(b, beside: a, at: .down)
        let divider = tree.layout(in: CGRect(x: 0, y: 0, width: 100, height: 400), dividerThickness: 1).dividers[0]
        XCTAssertEqual(divider.ratio(forDragLocation: CGPoint(x: 50, y: 100)), 0.25, accuracy: 0.001)
    }

    // MARK: - 依方向移動焦點

    /// a 在左半邊；右半邊上方 b、下方 c。
    private var leftAndStackedRight: SplitTree {
        SplitTree(pane: a).inserting(b, beside: a, at: .right).inserting(c, beside: b, at: .down)
    }

    func testDirectionalNeighborFollowsGeometry() {
        let tree = leftAndStackedRight
        XCTAssertEqual(tree.neighbor(of: b, .direction(.down)), c)
        XCTAssertEqual(tree.neighbor(of: c, .direction(.up)), b)
        XCTAssertEqual(tree.neighbor(of: b, .direction(.left)), a)
        XCTAssertEqual(tree.neighbor(of: c, .direction(.left)), a)
    }

    func testDirectionalNeighborDoesNotWrapAround() {
        let tree = leftAndStackedRight
        XCTAssertNil(tree.neighbor(of: a, .direction(.left)))
        XCTAssertNil(tree.neighbor(of: b, .direction(.up)))
        XCTAssertNil(tree.neighbor(of: b, .direction(.right)))
    }

    func testDirectionalNeighborPrefersPaneAlignedWithCurrent() {
        // 從左邊的 a 往右，b 與 c 都相鄰且距離相同，選與 a 頂端對齊的 b（版面順序較前）。
        XCTAssertEqual(leftAndStackedRight.neighbor(of: a, .direction(.right)), b)
    }

    func testDirectionalNeighborSkipsPanesWithoutOverlap() {
        // 上方 a、b 並排，下方 c 橫跨整列：從 b 往下應到 c；從 c 往上選左上的 a。
        let tree = SplitTree(pane: a).inserting(c, beside: a, at: .down).inserting(b, beside: a, at: .right)
        XCTAssertEqual(tree.neighbor(of: b, .direction(.down)), c)
        XCTAssertEqual(tree.neighbor(of: c, .direction(.up)), a)
        XCTAssertNil(tree.neighbor(of: a, .direction(.left)))
    }

    // MARK: - 調整大小

    func testResizingMovesNearestDividerOnMatchingAxis() {
        let tree = leftAndStackedRight
        let bounds = CGRect(x: 0, y: 0, width: 1000, height: 800)

        // b 往下：調整 b / c 之間的分隔線（右半邊高度 800），比例 +0.1。
        XCTAssertEqual(tree.resizing(b, .down, by: 80, in: bounds).ratio(at: [true]) ?? 0, 0.6, accuracy: 0.0001)
        // b 往左：b 沒有上下方向以外的近親分割，往上找到根節點（寬度 1000），比例 -0.1。
        XCTAssertEqual(tree.resizing(b, .left, by: 100, in: bounds).ratio(at: []) ?? 0, 0.4, accuracy: 0.0001)
    }

    func testResizingIsClampedAndIgnoresPaneWithoutMatchingSplit() {
        let tree = leftAndStackedRight
        let bounds = CGRect(x: 0, y: 0, width: 1000, height: 800)
        XCTAssertEqual(tree.resizing(a, .right, by: 5000, in: bounds).ratio(at: []), SplitTree.maximumRatio)
        XCTAssertEqual(tree.resizing(a, .down, by: 50, in: bounds), tree, "a 上下方向沒有分割，不變")
        XCTAssertEqual(SplitTree(pane: a).resizing(a, .left, by: 10, in: bounds), SplitTree(pane: a))
    }

    // MARK: - 平均分配

    func testEqualizedGivesEveryPaneSameWidthAlongAxis() {
        // a | b | c（巢狀：a | (b | c)）平均後每個窗格寬度相同。
        let tree = SplitTree(pane: a).inserting(b, beside: a, at: .right).inserting(c, beside: b, at: .right)
            .settingRatio(0.8, at: [])
        let layout = tree.equalized().layout(in: CGRect(x: 0, y: 0, width: 900, height: 100), dividerThickness: 0)
        XCTAssertEqual(layout.paneFrames[a]?.width, 300)
        XCTAssertEqual(layout.paneFrames[b]?.width, 300)
        XCTAssertEqual(layout.paneFrames[c]?.width, 300)
    }

    func testEqualizedCountsOnlyPanesAlongSameAxis() {
        // a | (b / c)：右半邊上下分割不影響左右的比例，兩層都回到 0.5。
        let tree = leftAndStackedRight.settingRatio(0.2, at: []).settingRatio(0.7, at: [true])
        let equalized = tree.equalized()
        XCTAssertEqual(equalized.ratio(at: []), 0.5)
        XCTAssertEqual(equalized.ratio(at: [true]), 0.5)
    }

    func testCodableRoundTrip() throws {
        let tree = SplitTree(pane: a).inserting(b, beside: a, at: .right).inserting(c, beside: a, at: .down)
        let data = try JSONEncoder().encode(tree)
        XCTAssertEqual(try JSONDecoder().decode(SplitTree.self, from: data), tree)
    }
}
