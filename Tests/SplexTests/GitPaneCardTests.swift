import AppKit
import XCTest
@testable import Splex

/// Git 歷史的卡片跟終端機窗格同一個樣子：32pt 標題列、灰色等寬標題、8pt 圓角、1pt 外框。
@MainActor
final class GitPaneCardTests: XCTestCase {
    func testCardLooksLikeTerminalPane() throws {
        let body = NSView()
        let button = GitPaneCard.iconButton("arrow.clockwise", label: "重新整理", shortcut: "⌘R", target: nil, action: #selector(NSView.layout))
        let card = GitPaneCard(title: "git log", trailing: [button], content: body)
        let window = ChromeWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 300),
                                  styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.orderOut(nil) }
        window.contrastOverride = false
        window.contentView?.addSubview(card)
        card.frame = NSRect(x: 0, y: 0, width: 400, height: 300)
        card.layoutSubtreeIfNeeded()
        card.updateLayer()

        XCTAssertEqual(GitPaneCard.headerHeight, PaneHeaderView.height)
        XCTAssertEqual(card.header.frame.height, PaneHeaderView.height)
        XCTAssertEqual(body.frame.height, 300 - PaneHeaderView.height)
        XCTAssertEqual(card.titleLabel.font, Typography.dataEmphasized)
        XCTAssertEqual(card.titleLabel.textColor, NSColor.secondaryLabelColor)
        XCTAssertEqual(card.layer?.cornerRadius, PaneCard.cornerRadius)
        XCTAssertEqual(card.layer?.borderWidth, 1)
        card.effectiveAppearance.performAsCurrentDrawingAppearance {
            XCTAssertEqual(card.layer?.borderColor, Chrome.hairline(increasesContrast: false).cgColor)
        }
        XCTAssertEqual(card.layer?.shadowOpacity, 0)
        XCTAssertNotNil(card.layer?.backgroundColor)
        XCTAssertEqual(card.accessibilityLabel(), "git log")

        XCTAssertEqual(button.frame.size, NSSize(width: PaneHeaderView.iconButtonSize, height: PaneHeaderView.iconButtonSize))
        XCTAssertEqual(button.toolTip, "重新整理（⌘R）")
        XCTAssertEqual(button.title, "")
        XCTAssertGreaterThan(button.frame.minX, 300, "按鈕靠右")
    }

    func testTitleCanChangeAndHideWhenEmpty() {
        let card = GitPaneCard(title: "", content: NSView())
        XCTAssertTrue(card.titleLabel.isHidden)
        card.title = "commit abc1234"
        XCTAssertFalse(card.titleLabel.isHidden)
        XCTAssertEqual(card.accessibilityLabel(), "commit abc1234")
    }

    func testTextButtonShowsSelection() {
        let button = GitPaneCard.textButton("逐檔", target: nil, action: #selector(NSView.layout))
        XCTAssertEqual(button.attributedTitle.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor, .secondaryLabelColor)
        GitPaneCard.setTextButtonTitle(button, "逐檔", isSelected: true)
        XCTAssertEqual(button.attributedTitle.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor, .labelColor)
        XCTAssertNotNil(button.attributedTitle.attribute(.underlineStyle, at: 0, effectiveRange: nil))
        XCTAssertEqual(button.accessibilityLabel(), "逐檔")
    }
}
