import AppKit
import XCTest
@testable import Splex

/// Inspector 的分組卡片：卡片外的標題與附件、無彩圓角底、精簡內距與「提高對比」外框。
@MainActor
final class InspectorGroupViewTests: XCTestCase {
    func testTitleAndAccessoryAreOutsideTheCard() throws {
        let content = NSTextField(labelWithString: "內容")
        let group = InspectorGroupView(title: "TERMINALS", accessory: Typography.dataLabel("3"), content: content)
        layOut(group)

        let texts = descendants(of: NSTextField.self, in: group).map(\.stringValue)
        XCTAssertEqual(texts, ["TERMINALS", "3", "內容"])
        XCTAssertEqual(group.accessibilityRole(), .group)
        XCTAssertEqual(group.accessibilityLabel(), "TERMINALS")
        let titleLabel = try XCTUnwrap(descendants(of: NSTextField.self, in: group).first)
        let titleFrame = titleLabel.convert(titleLabel.bounds, to: group)
        let contentFrame = content.convert(content.bounds, to: group)
        XCTAssertGreaterThan(titleFrame.minY, contentFrame.maxY + InspectorGroup.padding - 0.5, "標題在卡片上方、卡片外")

        group.title = "作用中窗格 · Tab 2"
        XCTAssertTrue(descendants(of: NSTextField.self, in: group).map(\.stringValue).contains("作用中窗格 · Tab 2"))
        XCTAssertEqual(group.accessibilityLabel(), "作用中窗格 · Tab 2")
    }

    func testCardWithoutTitleHasNoHeader() {
        let content = NSTextField(labelWithString: "內容")
        let group = InspectorGroupView(content: content)
        layOut(group)
        XCTAssertEqual(descendants(of: NSTextField.self, in: group).filter { !$0.isHiddenOrHasHiddenAncestor }.map(\.stringValue),
                       ["內容"])
        let contentFrame = content.convert(content.bounds, to: group)
        XCTAssertEqual(group.bounds.maxY - contentFrame.maxY, InspectorGroup.padding, accuracy: 0.5, "沒有標題時卡片就在最上面")
    }

    func testCompactUsesSmallerPadding() {
        // 用沒有對齊內距的一般 View 量位置（NSTextField 的 frame 比對齊矩形左右各寬 2pt）。
        let content = NSView()
        content.heightAnchor.constraint(equalToConstant: 20).isActive = true
        let group = InspectorGroupView(content: content)
        layOut(group)
        XCTAssertEqual(content.convert(content.bounds, to: group).minX, InspectorGroup.padding, accuracy: 0.5)
        group.isCompact = true
        layOut(group)
        XCTAssertEqual(content.convert(content.bounds, to: group).minX, InspectorGroup.compactPadding, accuracy: 0.5)
    }

    /// 系統「提高對比」開啟時加 1pt 外框；平常只有無彩底色，沒有外框。
    func testIncreaseContrastAddsBorder() {
        let group = InspectorGroupView(content: NSTextField(labelWithString: "內容"))
        group.increasesContrast = false
        XCTAssertEqual(group.contentBorderWidth, 0)
        group.increasesContrast = true
        XCTAssertEqual(group.contentBorderWidth, InspectorGroup.increasedContrastBorderWidth)
    }

    // MARK: - 輔助

    private func layOut(_ group: InspectorGroupView) {
        group.frame = NSRect(x: 0, y: 0, width: 280, height: group.fittingSize.height)
        group.layoutSubtreeIfNeeded()
    }

    private func descendants<T: NSView>(of type: T.Type, in root: NSView) -> [T] {
        root.subviews.flatMap { subview in ((subview as? T).map { [$0] } ?? []) + descendants(of: type, in: subview) }
    }
}
