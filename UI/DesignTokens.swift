import AppKit

/// 主畫面共用的間距與字級。各欄（Sidebar、內容區、Inspector）都從這裡取值，左側起點與字級才會一致。
///
/// 間距以 4pt 為基準；`gutter` 是所有欄位內容的左右邊界，讓三欄的文字起點對齊。
enum Spacing {
    static let hairline: CGFloat = 2
    static let tight: CGFloat = 4
    static let small: CGFloat = 8
    static let gutter: CGFloat = 12
    static let section: CGFloat = 16
}

/// 外框只用一個字級（12pt），層次只靠字重、大寫、反白與分隔線，跟終端機狀態列的做法一樣。
///
/// 等寬字只用在資料上（狀態字、branch、路徑、編號、數量）：11pt 的 SF Mono 在視覺上與 12pt 的 SF Pro 等高。
@MainActor
enum Typography {
    /// 名稱與一般文字。
    static let text = NSFont.systemFont(ofSize: 12)
    /// 選取中、需要注意的名稱。
    static let textEmphasized = NSFont.systemFont(ofSize: 12, weight: .semibold)
    /// branch、路徑、數量、編號。
    static let data = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
    /// 狀態字（WAIT／RUN／EXIT／FAIL）。
    static let token = NSFont.monospacedSystemFont(ofSize: 11, weight: .semibold)

    /// 區段標題（WORKSPACES、QUICK ACCESS）：同一個字級，靠大寫、字重與字距區分層次。
    /// 標題不是資料，所以用系統字而不是等寬字。
    static func sectionHeader(_ text: String) -> NSTextField {
        let label = NSTextField(labelWithString: text)
        label.attributedStringValue = NSAttributedString(string: text, attributes: [
            .font: textEmphasized,
            .foregroundColor: NSColor.secondaryLabelColor,
            .kern: 0.4,
        ])
        label.setAccessibilityRole(.staticText)
        return label
    }

    static func dataLabel(_ text: String = "", color: NSColor = .secondaryLabelColor) -> NSTextField {
        let label = NSTextField(labelWithString: text)
        label.font = data
        label.textColor = color
        label.lineBreakMode = .byTruncatingMiddle
        return label
    }
}

/// 終端機窗格的卡片外觀：卡片之間、卡片與終端機區域邊緣都留同樣的間隙。
enum PaneCard {
    static let gap: CGFloat = Spacing.small
    static let cornerRadius: CGFloat = 8
}

extension NSView {
    /// 只把畫面上方及／或下方的兩個角做成圓角，用在標題列與終端機上下拼成一張卡片的情況。
    ///
    /// layer 的 minY 在非 flipped 的 View 是底邊、在 flipped 的 View 是頂邊，所以要依 `isFlipped` 換算。
    @MainActor
    func roundCorners(top: Bool, bottom: Bool, radius: CGFloat = PaneCard.cornerRadius) {
        wantsLayer = true
        guard let layer else { return }
        let minYCorners: CACornerMask = [.layerMinXMinYCorner, .layerMaxXMinYCorner]
        let maxYCorners: CACornerMask = [.layerMinXMaxYCorner, .layerMaxXMaxYCorner]
        let (topCorners, bottomCorners) = isFlipped ? (minYCorners, maxYCorners) : (maxYCorners, minYCorners)
        var corners: CACornerMask = []
        if top { corners.formUnion(topCorners) }
        if bottom { corners.formUnion(bottomCorners) }
        layer.cornerRadius = corners.isEmpty ? 0 : radius
        layer.maskedCorners = corners
        layer.masksToBounds = true
    }
}

/// 細分隔線，用在狀態列區段之間（像 tmux 狀態列的 `│`）。
@MainActor
enum Rule {
    static func vertical(height: CGFloat = 12) -> NSView {
        let rule = NSBox()
        rule.boxType = .separator
        rule.translatesAutoresizingMaskIntoConstraints = false
        rule.widthAnchor.constraint(equalToConstant: 1).isActive = true
        rule.heightAnchor.constraint(equalToConstant: height).isActive = true
        return rule
    }
}

extension NSColor {
    /// 以相對亮度判斷是否為深色背景。
    var isDark: Bool {
        guard let rgb = usingColorSpace(.sRGB) else { return false }
        let luminance = 0.2126 * rgb.redComponent + 0.7152 * rgb.greenComponent + 0.0722 * rgb.blueComponent
        return luminance < 0.5
    }

    /// 與這個背景搭配的外觀：深色背景上用淺色文字，反之亦然。終端機主題與系統外觀不同時（例如深色主題配淺色系統）文字才看得清楚。
    var matchingAppearance: NSAppearance? {
        NSAppearance(named: isDark ? .darkAqua : .aqua)
    }
}
