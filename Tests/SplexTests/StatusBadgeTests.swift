import AppKit
import XCTest
@testable import Splex

/// 狀態欄位顯示子代理與主對話的狀態：與終端機狀態同一個元件、同一套符號與顏色規則。
@MainActor
final class StatusBadgeTests: XCTestCase {
    /// Auto Layout 約束衝突只會被 XCTest 記成 warning、不會讓測試失敗；攔下來讓測試可以斷言沒有衝突。
    nonisolated(unsafe) private var layoutConflicts: [String] = []

    nonisolated override func record(_ issue: XCTIssue) {
        if issue.compactDescription.contains("Conflicting constraints") {
            layoutConflicts.append(issue.compactDescription)
        }
        super.record(issue)
    }

    func testSubagentStates() {
        XCTAssertEqual(Subagent.State.running.indicator,
                       StatusIndicator(token: "RUN", symbolName: "circle.fill", spokenName: "執行中", tone: .running))
        XCTAssertEqual(Subagent.State.completed.indicator,
                       StatusIndicator(token: "DONE", symbolName: "checkmark.circle", spokenName: "完成", tone: .exited))
        XCTAssertEqual(Subagent.State.failed("原因").indicator,
                       StatusIndicator(token: "FAIL", symbolName: "xmark.circle.fill", spokenName: "失敗", tone: .failed))
        XCTAssertEqual(Subagent.State.stopped.indicator,
                       StatusIndicator(token: "STOP", symbolName: "stop.circle", spokenName: "停止", tone: .exited))
    }

    /// 使用者 2026-11-22 決定：只留圓點，綠色實心＝RUN、空心＝IDLE、黃色實心＝WAIT；EXIT、FAIL 保留原本的符號。
    func testTerminalStatusSymbols() {
        XCTAssertEqual(SessionStatus.running.symbolName, "circle.fill")
        XCTAssertEqual(SessionStatus.waiting.symbolName, "circle.fill")
        XCTAssertEqual(SessionStatus.idle.symbolName, "circle")
        XCTAssertEqual(SessionStatus.exited.symbolName, "circle.slash")
        XCTAssertEqual(SessionStatus.failed.symbolName, "xmark.circle.fill")
    }

    /// RUN 和 WAIT 共用符號與光暈形狀，在深淺外觀下都由顏色區分。
    func testRunAndWaitDifferOnlyByColor() throws {
        for name in [NSAppearance.Name.darkAqua, .aqua] {
            let appearance = try XCTUnwrap(NSAppearance(named: name))
            let run = StatusColors.color(for: .running, palette: nil, appearance: appearance)
            let wait = StatusColors.color(for: .waiting, palette: nil, appearance: appearance)
            XCTAssertNotEqual(run, wait, "\(name)")
            XCTAssertGreaterThan(run.greenComponent, run.redComponent, "RUN 是綠色（\(name)）")
            XCTAssertGreaterThan(wait.redComponent, wait.blueComponent, "WAIT 是黃色（\(name)）")
            let badge = StatusBadge()
            badge.increasesContrast = false
            badge.appearance = appearance
            for status in [SessionStatus.running, .waiting] {
                badge.status = status
                badge.layoutSubtreeIfNeeded()
                let glyph = try XCTUnwrap(badge.subviews.first as? NSImageView)
                XCTAssertEqual(glyph.contentTintColor,
                               StatusColors.symbolColor(for: status, palette: StatusBadge.palette, appearance: appearance))
                XCTAssertEqual(badge.symbolName, "circle.fill")
                let (halo, _) = try decoration(in: badge)
                if name == .darkAqua {
                    XCTAssertTrue((6...8).contains(halo.shadowRadius))
                    XCTAssertGreaterThan(halo.shadowOpacity, 0)
                    XCTAssertNotNil(halo.shadowPath)
                } else {
                    XCTAssertEqual(halo.shadowOpacity, 0)
                }
            }
        }
    }

    /// WAIT 的實心圓用主題原本的黃，淺色外觀下也不調成橄欖色；計數數字（文字）仍調到 4.5:1。
    func testWaitSymbolKeepsThemeYellow() throws {
        let yellow = NSColor(srgbRed: 0xB5 / 255.0, green: 0x89 / 255.0, blue: 0, alpha: 1)
        let palette = ANSIPalette(red: .red, green: .green, yellow: yellow, brightBlack: .gray)
        let light = try XCTUnwrap(NSAppearance(named: .aqua))
        let symbol = StatusColors.symbolColor(for: .waiting, palette: palette, appearance: light)
        XCTAssertEqual(symbol.contrastRatio(with: yellow), 1, accuracy: 0.01)
        let previousPalette = StatusBadge.palette
        StatusBadge.palette = palette
        defer { StatusBadge.palette = previousPalette }
        let badge = StatusBadge()
        badge.increasesContrast = false
        badge.appearance = light
        badge.status = .waiting
        badge.layoutSubtreeIfNeeded()
        let glyph = try XCTUnwrap(badge.subviews.first as? NSImageView)
        XCTAssertEqual(glyph.contentTintColor, yellow)
        let (_, ring) = try decoration(in: badge)
        XCTAssertEqual(ring.fillColor, yellow.withAlphaComponent(0.12).cgColor)
        var background = NSColor.white
        light.performAsCurrentDrawingAppearance { background = NSColor.windowBackgroundColor.resolvedSRGB }
        let text = StatusColors.color(for: .waiting, palette: palette, appearance: light)
        XCTAssertGreaterThanOrEqual(text.contrastRatio(with: background), StatusColors.minimumTextContrast)
    }

    func testOnlyRunAndWaitAddDecorationAndHigherContrastRemovesIt() throws {
        let badge = StatusBadge()
        badge.increasesContrast = false
        let glyph = try XCTUnwrap(badge.subviews.first as? NSImageView)
        let (layer, ring) = try decoration(in: badge)
        for appearance in [NSAppearance.Name.darkAqua, .aqua] {
            badge.appearance = NSAppearance(named: appearance)
            for increasedContrast in [false, true] {
                badge.increasesContrast = increasedContrast
                for status in [SessionStatus.running, .waiting, .idle, .exited, .failed] {
                    badge.status = status
                    badge.layoutSubtreeIfNeeded()
                    let isDot = status == .running || status == .waiting
                    let showsShadow = isDot && !increasedContrast && appearance == .darkAqua
                    let showsRing = isDot && !increasedContrast && appearance == .aqua
                    XCTAssertEqual(layer.shadowOpacity > 0, showsShadow, "\(status)")
                    XCTAssertEqual(layer.shadowPath != nil, showsShadow)
                    XCTAssertEqual(ring.path != nil, showsRing)
                    if showsShadow {
                        XCTAssertEqual(layer.shadowColor, glyph.contentTintColor?.cgColor)
                        XCTAssertEqual(layer.shadowOffset, .zero)
                    }
                    if showsRing {
                        let path = try XCTUnwrap(ring.path)
                        let diameter = min(glyph.bounds.width, glyph.bounds.height)
                        XCTAssertEqual(path.boundingBox.width, diameter + 4, accuracy: 0.01)
                        XCTAssertEqual(path.boundingBox.height, diameter + 4, accuracy: 0.01)
                        let center = glyph.convert(NSPoint(x: glyph.bounds.midX, y: glyph.bounds.midY), to: badge)
                        XCTAssertEqual(path.boundingBox.midX + layer.frame.minX, center.x, accuracy: 0.01)
                        XCTAssertEqual(path.boundingBox.midY + layer.frame.minY, center.y, accuracy: 0.01)
                    }
                    XCTAssertEqual(badge.symbolName, status.symbolName)
                }
            }
        }
    }

    func testLightDotDecorationFitsInsideItsOwnLayer() throws {
        let badge = StatusBadge()
        badge.increasesContrast = false
        badge.appearance = NSAppearance(named: .aqua)
        badge.status = .running
        badge.layoutSubtreeIfNeeded()
        let candidates = (badge.layer?.sublayers ?? []) + badge.subviews.compactMap(\.layer)
        let layer = try XCTUnwrap(candidates.first {
            $0.sublayers?.contains { ($0 as? CAShapeLayer)?.path != nil } == true
        })
        let ring = try XCTUnwrap(layer.sublayers?.compactMap { $0 as? CAShapeLayer }.first)
        let path = try XCTUnwrap(ring.path)
        XCTAssertTrue(layer.bounds.contains(path.boundingBox))
    }

    func testSystemContrastNotificationPreservesAnExplicitBadgeSetting() {
        let badge = StatusBadge()
        for increasesContrast in [false, true] {
            badge.increasesContrast = increasesContrast
            NSWorkspace.shared.notificationCenter.post(
                name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: NSWorkspace.shared)
            XCTAssertEqual(badge.increasesContrast, increasesContrast)
        }
    }

    private func decoration(in badge: StatusBadge) throws -> (CALayer, CAShapeLayer) {
        let layer = try XCTUnwrap(badge.layer?.sublayers?.first {
            $0.sublayers?.contains { $0 is CAShapeLayer } == true
        })
        let ring = try XCTUnwrap(layer.sublayers?.compactMap { $0 as? CAShapeLayer }.first)
        return (layer, ring)
    }

    /// 每個狀態都只有一顆符號、不寫狀態字，寬度固定；名稱在 tooltip。
    func testBadgeShowsOnlyTheSymbol() {
        let badge = StatusBadge()
        for indicator in SessionStatus.allCases.map(\.indicator) + [Subagent.State.completed.indicator, Subagent.State.stopped.indicator] {
            badge.indicator = indicator
            XCTAssertTrue(texts(in: badge).isEmpty, "\(indicator.token) 不寫狀態字")
            XCTAssertEqual(badge.symbolName, indicator.symbolName)
            XCTAssertEqual(badge.toolTip, indicator.spokenName)
            XCTAssertEqual(badge.fittingSize.width, StatusBadge.size, accuracy: 0.5)
        }
        badge.indicator = Subagent.State.completed.indicator
        XCTAssertNil(badge.status, "子代理狀態不是終端機狀態")
    }

    /// 終端機狀態可直接設定與讀回；沒有底色色塊。
    func testSessionStatusRoundTripsWithoutPlate() {
        let badge = StatusBadge()
        badge.status = .waiting
        XCTAssertEqual(badge.status, .waiting)
        XCTAssertEqual(badge.indicator, SessionStatus.waiting.indicator)
        XCTAssertNil(badge.layer?.backgroundColor)
        XCTAssertTrue(badge.layer?.sublayers?.allSatisfy { $0.backgroundColor == nil } ?? true)
    }

    /// 直接 addSubview（沒經過 NSStackView）時，frame 換算出的約束要和自己的寬高一致，不能有約束衝突。
    func testBadgeAddedWithoutStackKeepsItsSize() throws {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 40), styleMask: [], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.orderOut(nil) }
        let container = try XCTUnwrap(window.contentView)

        let badge = StatusBadge()
        badge.status = .running
        container.addSubview(badge)
        container.layoutSubtreeIfNeeded()
        XCTAssertEqual(badge.frame.size, NSSize(width: StatusBadge.size, height: StatusBadge.size))
        XCTAssertEqual(layoutConflicts, [], "放進畫面不應該有約束衝突")
    }

    private func texts(in root: NSView) -> [String] {
        root.subviews.flatMap { subview -> [String] in
            guard !subview.isHidden else { return [] }
            return ((subview as? NSTextField).map { [$0.stringValue] } ?? []) + texts(in: subview)
        }
    }
}
