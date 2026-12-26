import AppKit
import XCTest
@testable import Splex

/// Inspector 的分組卡片：無彩圓角底、四邊內距（精簡時較小）與「提高對比」外框。
@MainActor
final class InspectorGroupViewTests: XCTestCase {
    func testContentHasPaddingOnAllSides() {
        let content = fixedHeightContent()
        let group = InspectorGroupView(content: content)
        layOut(group)

        assertPadding(InspectorGroup.padding, around: content, in: group)
    }

    func testCompactUsesSmallerPadding() {
        let content = fixedHeightContent()
        let group = InspectorGroupView(content: content)
        layOut(group)

        group.isCompact = true
        layOut(group)

        assertPadding(InspectorGroup.compactPadding, around: content, in: group)
    }

    /// 無彩淺底與圓角，沒有陰影。
    func testCardHasNeutralFillAndRoundedCorners() throws {
        let group = InspectorGroupView(content: fixedHeightContent())
        group.increasesContrast = false
        group.appearance = NSAppearance(named: .aqua)
        layOut(group)

        // 卡片是 InspectorGroupView 裡有底色的那層。
        let layer = try XCTUnwrap(group.subviews.compactMap(\.layer).first { $0.backgroundColor != nil })
        var expectedFill: CGColor?
        group.effectiveAppearance.performAsCurrentDrawingAppearance { expectedFill = InspectorGroup.fill.cgColor }
        XCTAssertEqual(layer.backgroundColor, expectedFill)
        XCTAssertEqual(layer.cornerRadius, InspectorGroup.cornerRadius)
        XCTAssertEqual(layer.shadowOpacity, 0)
        XCTAssertTrue(layer.sublayers?.allSatisfy { $0.shadowPath == nil } ?? true)
    }

    /// 系統「提高對比」開啟時加 1pt 外框；平常只有無彩底色，沒有外框。
    func testIncreaseContrastAddsBorder() {
        let group = InspectorGroupView(content: NSTextField(labelWithString: "內容"))
        group.increasesContrast = false
        XCTAssertEqual(group.contentBorderWidth, 0)
        group.increasesContrast = true
        XCTAssertEqual(group.contentBorderWidth, InspectorGroup.increasedContrastBorderWidth)
        group.effectiveAppearance.performAsCurrentDrawingAppearance {
            let fillLayer = group.subviews.compactMap(\.layer).first { $0.backgroundColor != nil }
            XCTAssertEqual(fillLayer?.borderColor, NSColor.separatorColor.cgColor)
            XCTAssertEqual(fillLayer?.shadowOpacity, 0)
        }
    }

    // MARK: - 輔助

    /// 用沒有對齊內距的一般 View 量位置（NSTextField 的 frame 比對齊矩形左右各寬 2pt）。
    private func fixedHeightContent() -> NSView {
        let content = NSView()
        content.heightAnchor.constraint(equalToConstant: 20).isActive = true
        return content
    }

    private func assertPadding(_ padding: CGFloat, around content: NSView, in group: InspectorGroupView,
                               file: StaticString = #filePath, line: UInt = #line) {
        let frame = content.convert(content.bounds, to: group)
        XCTAssertEqual(frame.minX, padding, accuracy: 0.5, "左", file: file, line: line)
        XCTAssertEqual(group.bounds.maxX - frame.maxX, padding, accuracy: 0.5, "右", file: file, line: line)
        XCTAssertEqual(frame.minY, padding, accuracy: 0.5, "下", file: file, line: line)
        XCTAssertEqual(group.bounds.maxY - frame.maxY, padding, accuracy: 0.5, "上", file: file, line: line)
    }

    private func layOut(_ group: InspectorGroupView) {
        group.frame = NSRect(x: 0, y: 0, width: 280, height: group.fittingSize.height)
        group.layoutSubtreeIfNeeded()
    }
}
