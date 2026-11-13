import AppKit

/// 標題列「我的單」按鈕的圖示：有未讀時在右上角疊一顆和清單內同樣式的紅圈。
/// 合成圖用繪製區塊，每次繪製才解析顏色，深淺色切換時自動跟上。
@MainActor
enum IssueListToolbarIcon {
    static let symbolName = "list.bullet.rectangle"

    /// 0 則不顯示紅圈。
    static func badgeText(unreadTotal: Int) -> String? {
        unreadTotal > 0 ? GitLabUnreadBadge.text(forCount: unreadTotal) : nil
    }

    static func description(isOn: Bool, unreadTotal: Int) -> String {
        let base = isOn ? "我的單（開啟中）" : "我的單"
        return unreadTotal > 0 ? "\(base)，\(unreadTotal) 則未讀" : base
    }

    static func image(isOn: Bool, unreadTotal: Int) -> NSImage? {
        let description = description(isOn: isOn, unreadTotal: unreadTotal)
        guard let badgeText = badgeText(unreadTotal: unreadTotal) else {
            return MainWindowController.toolbarImage(symbol: symbolName, description: description, isHighlighted: isOn)
        }
        guard let symbol = NSImage(systemSymbolName: symbolName, accessibilityDescription: nil)?
            .withSymbolConfiguration(MainWindowController.toolbarIconConfiguration) else { return nil }
        let height = GitLabPillView.height
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .semibold),
            .foregroundColor: NSColor.white,
        ]
        let textSize = (badgeText as NSString).size(withAttributes: attributes)
        let badgeWidth = max(height, textSize.width + 8)
        // 紅圈中心對齊圖示右上角，畫布向右與向上多留出超出的部分。
        let overflow = badgeWidth / 2
        let size = NSSize(width: symbol.size.width + overflow, height: symbol.size.height + height / 2)
        let image = NSImage(size: size, flipped: false) { _ in
            let color: NSColor = isOn ? .controlAccentColor : .labelColor
            let tinted = symbol.withSymbolConfiguration(NSImage.SymbolConfiguration(paletteColors: [color])) ?? symbol
            tinted.draw(in: NSRect(origin: .zero, size: symbol.size))
            let badge = NSRect(x: size.width - badgeWidth, y: size.height - height, width: badgeWidth, height: height)
            NSColor.systemRed.setFill()
            NSBezierPath(roundedRect: badge, xRadius: height / 2, yRadius: height / 2).fill()
            let textOrigin = NSPoint(x: badge.midX - textSize.width / 2, y: badge.midY - textSize.height / 2)
            (badgeText as NSString).draw(at: textOrigin, withAttributes: attributes)
            return true
        }
        image.accessibilityDescription = description
        image.isTemplate = false
        return image
    }
}
