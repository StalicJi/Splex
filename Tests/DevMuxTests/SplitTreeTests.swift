import XCTest
@testable import DevMux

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

    func testCodableRoundTrip() throws {
        let tree = SplitTree(pane: a).inserting(b, beside: a, at: .right).inserting(c, beside: a, at: .down)
        let data = try JSONEncoder().encode(tree)
        XCTAssertEqual(try JSONDecoder().decode(SplitTree.self, from: data), tree)
    }
}
