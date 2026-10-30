import XCTest
@testable import Splex

final class PaneDropZoneTests: XCTestCase {
    private let left = PaneID()
    private let right = PaneID()

    /// 左右兩個窗格，中間留 10pt 間隙：左邊 0~100、右邊 110~210，高 100。
    private var layout: SplitLayout {
        SplitTree(pane: left).inserting(right, beside: left, at: .right)
            .layout(in: CGRect(x: 0, y: 0, width: 210, height: 100), dividerThickness: 10)
    }

    func testPointNearEdgeChoosesThatSide() throws {
        let bottom = try XCTUnwrap(layout.dropZone(at: CGPoint(x: 160, y: 95)))
        XCTAssertEqual(bottom.pane, right)
        XCTAssertEqual(bottom.placement, .down, "靠近下緣是上下堆疊")
        XCTAssertEqual(bottom.previewFrame, CGRect(x: 110, y: 50, width: 100, height: 50), "預覽框是窗格的下半部")
        XCTAssertEqual(bottom.destination, .beside(right, .down))

        XCTAssertEqual(layout.dropZone(at: CGPoint(x: 160, y: 5))?.placement, .up, "左上角原點，y 小的是上方")
        XCTAssertEqual(layout.dropZone(at: CGPoint(x: 5, y: 50))?.placement, .left)
        let rightSide = try XCTUnwrap(layout.dropZone(at: CGPoint(x: 95, y: 50)))
        XCTAssertEqual(rightSide.pane, left)
        XCTAssertEqual(rightSide.placement, .right)
        XCTAssertEqual(rightSide.previewFrame, CGRect(x: 50, y: 0, width: 50, height: 100))
    }

    func testPointInGapUsesNearestPane() {
        XCTAssertEqual(layout.dropZone(at: CGPoint(x: 103, y: 50))?.pane, left)
        XCTAssertEqual(layout.dropZone(at: CGPoint(x: 108, y: 50))?.pane, right)
        XCTAssertEqual(layout.dropZone(at: CGPoint(x: 108, y: 50))?.placement, .left)
    }

    func testEmptyLayoutHasNoDropZone() {
        XCTAssertNil(SplitLayout().dropZone(at: .zero))
    }
}
