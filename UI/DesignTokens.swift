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
/// 等寬字用於資料（代號、branch、路徑、編號、數量）與 WORKSPACES 標題：11pt 的 SF Mono 在視覺上與 12pt 的 SF Pro 等高。
@MainActor
enum Typography {
    /// 名稱與一般文字。
    static let text = NSFont.systemFont(ofSize: 12)
    /// 選取中、需要注意的名稱。
    static let textEmphasized = NSFont.systemFont(ofSize: 12, weight: .semibold)
    /// branch、路徑、數量、編號，以及標題列用量的供應商短名、百分比與時段。
    static let data = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
    /// 作用中窗格標題列的名稱：等寬字加粗。
    static let dataEmphasized = NSFont.monospacedSystemFont(ofSize: 11, weight: .semibold)
    /// 短代號（SSH、子代理數、Git 變更狀態）。
    static let token = NSFont.monospacedSystemFont(ofSize: 11, weight: .semibold)

    /// 區段標題：同一個字級，靠大寫、字重與字距區分層次。
    /// 標題不是資料，所以用系統字而不是等寬字。
    static func sectionHeader(_ text: String) -> NSTextField {
        let label = NSTextField(labelWithString: text)
        label.attributedStringValue = sectionHeaderText(text)
        label.setAccessibilityRole(.staticText)
        return label
    }

    /// Sidebar 的 WORKSPACES 使用獨立的等寬字樣式。
    static func sectionHeaderMono(_ text: String) -> NSTextField {
        let label = NSTextField(labelWithString: text.uppercased())
        label.attributedStringValue = NSAttributedString(string: label.stringValue, attributes: [
            .font: data,
            .foregroundColor: NSColor.secondaryLabelColor,
            .kern: 1.5,
        ])
        label.setAccessibilityRole(.staticText)
        return label
    }

    /// 區段標題的文字樣式；不是由 `sectionHeader` 建立的 label（例如 Inspector 的「AI 窗格」）用它設定文字。
    static func sectionHeaderText(_ text: String) -> NSAttributedString {
        NSAttributedString(string: text, attributes: [
            .font: textEmphasized,
            .foregroundColor: NSColor.secondaryLabelColor,
            .kern: 0.4,
        ])
    }

    /// 卡片內的小標（例如 Inspector 的「子代理」）：比區段標題低一階，所以用一般字重、不全大寫。
    static func subsectionTitle(_ text: String) -> NSTextField {
        let label = NSTextField(labelWithString: text)
        label.font = Typography.text
        label.textColor = .secondaryLabelColor
        label.lineBreakMode = .byTruncatingTail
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

/// 閱讀區（GitLab 詳細內容的單標題、描述與留言內文）：One Size Rule 的唯一例外。
/// 這裡是讀長文的地方，不是外框；其他資訊（單號、byline、小標、按鈕）仍用 `Typography`。
@MainActor
enum ReadingType {
    static let title = NSFont.systemFont(ofSize: 18, weight: .semibold)
    static let bodySize: CGFloat = 13
    /// 等寬字比內文小 1pt，視覺上才等高（和外框 12pt／11pt 同一個道理）。
    static let monoSize: CGFloat = 12
    static let lineHeightMultiple: CGFloat = 1.35

    /// Markdown 標題依層級的字級（比照 GitLab）：`#` 20、`##` 17、`###` 15，更小的層級和內文同大、只加粗。
    /// 閱讀區的例外字級，見 DESIGN.md 的 The One Size Rule。
    static func headingSize(level: Int) -> CGFloat {
        switch level {
        case 1: 20
        case 2: 17
        case 3: 15
        default: bodySize
        }
    }
}

/// 終端機窗格的卡片外觀：卡片之間、卡片與終端機區域邊緣都留同樣的間隙。
enum PaneCard {
    static let gap: CGFloat = Spacing.small
    static let cornerRadius: CGFloat = 8
}

/// Inspector 的分組卡片（`InspectorGroupView`）：無彩淺底、圓角、無陰影，把同一件事的資訊收在一起。
///
/// 底色是無彩的灰，不是狀態色。
@MainActor
enum InspectorGroup {
    static let cornerRadius: CGFloat = 8
    static let padding: CGFloat = Spacing.small
    /// Inspector 很窄（`compactWidth` 以下）時的內距。
    static let compactPadding: CGFloat = Spacing.tight
    /// Inspector 窄於這個寬度時改用精簡版面：狀態欄位只有符號、經過時間移到 tooltip。
    static let compactWidth: CGFloat = 260
    /// 底色是 `quaternaryLabelColor` 的一半濃度，深淺色都看得出卡片範圍。
    static let fillStrength: CGFloat = 0.5
    /// 「提高對比」開啟時的外框寬度。
    static let increasedContrastBorderWidth: CGFloat = 1
    /// 樹狀線（子代理從屬於主對話）占的寬度；線在這段寬度的中間偏左。
    static let treeIndent: CGFloat = 14
    static let compactTreeIndent: CGFloat = 8

    /// 依目前的繪製外觀解析的底色，要在 `performAsCurrentDrawingAppearance` 裡取用。
    /// `withAlphaComponent` 會直接取代透明度，所以先解析出系統色原本的透明度再減半。
    static var fill: NSColor {
        let base = NSColor.quaternaryLabelColor.usingColorSpace(.sRGB) ?? .quaternaryLabelColor
        return base.withAlphaComponent(base.alphaComponent * fillStrength)
    }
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
        let rule = ChromeRuleView()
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

@MainActor
enum TechAccent {
    static let color = Chrome.adaptive("TechAccent", dark: 0x46D2F0, light: 0x0E93B8)
    static let text = Chrome.adaptive("TechAccentText", dark: 0x46D2F0, light: 0x0B6E8A)

    /// 以外框疊上實際底色後的亮度判斷。窗格傳入主題背景的外觀，其他卡片沿用所在 View 的外觀。
    static func border(against background: NSColor, in appearance: NSAppearance) -> NSColor {
        var result = NSColor.white
        appearance.performAsCurrentDrawingAppearance {
            let backdrop = background.resolvedSRGB
            let accent = color.resolvedSRGB
            let candidates = Chrome.isDark(appearance)
                ? [accent.withAlphaComponent(0.55), accent]
                : [accent, text.resolvedSRGB]
            result = candidates.first {
                $0.composited(over: backdrop).contrastRatio(with: backdrop) >= 3
            } ?? (NSColor.white.contrastRatio(with: backdrop) >= NSColor.black.contrastRatio(with: backdrop)
                  ? .white : .black)
        }
        return result
    }
}

@MainActor
enum Chrome {
    static let titlebar = adaptive("ChromeTitlebar", dark: 0x0A0A0A, light: 0xF3F5F8)
    static let panel = adaptive("ChromePanel", dark: 0x141414, light: 0xEEF1F5)
    static let statusBar = adaptive("ChromeStatusBar", dark: 0x0A0A0A, light: 0xF3F5F8)
    static let selected = adaptive("ChromeSelected", dark: 0x2B2B2B, light: 0xFFFFFF)
    static let hover = adaptive("ChromeHover", dark: 0x1F1F1F, light: 0xF9FAFC)
    private static let standardHairline = adaptive("ChromeHairline", dark: 0x2B2B2B, light: 0xDADFE6)
    static func hairline(increasesContrast: Bool) -> NSColor {
        increasesContrast ? .separatorColor : standardHairline
    }

    static func isDark(_ appearance: NSAppearance) -> Bool {
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
    }

    static var increasesContrast: Bool { NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast }

    fileprivate static func adaptive(_ name: String, dark: UInt32, light: UInt32) -> NSColor {
        func rgb(_ value: UInt32) -> NSColor {
            NSColor(srgbRed: CGFloat((value >> 16) & 255) / 255,
                    green: CGFloat((value >> 8) & 255) / 255,
                    blue: CGFloat(value & 255) / 255, alpha: 1)
        }
        let darkColor = rgb(dark)
        let lightColor = rgb(light)
        return NSColor(name: NSColor.Name(name)) { appearance in
            appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? darkColor : lightColor
        }
    }
}

@MainActor
enum MainWindowSurface {
    static let terminalDefault = Chrome.adaptive("TerminalBackground", dark: 0x141414, light: 0xECEEF1)
    static let windowPanel = adaptive("WindowPanelBackground", dark: Chrome.panel, light: .windowBackgroundColor)
    static let textPanel = adaptive("TextPanelBackground", dark: Chrome.panel, light: .textBackgroundColor)
    static let gitFileList = adaptive("GitFileListBackground", dark: Chrome.panel, light: .controlBackgroundColor)
    static let gitHistory = adaptive("GitHistoryBackground", dark: Chrome.titlebar, light: .windowBackgroundColor)

    private static func adaptive(_ name: String, dark: NSColor, light: NSColor) -> NSColor {
        NSColor(name: NSColor.Name(name)) { appearance in
            let color = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
            var resolved = NSColor.black
            appearance.performAsCurrentDrawingAppearance { resolved = color.resolvedSRGB }
            return resolved
        }
    }
}

extension NSColor {
    /// 呼叫端提供實色底，兩色先轉成 sRGB，再按前景色的透明度混色。
    func composited(over background: NSColor) -> NSColor {
        let foreground = usingColorSpace(.sRGB) ?? .black
        let backdrop = background.resolvedSRGB
        let alpha = foreground.alphaComponent
        return NSColor(srgbRed: backdrop.redComponent + (foreground.redComponent - backdrop.redComponent) * alpha,
                       green: backdrop.greenComponent + (foreground.greenComponent - backdrop.greenComponent) * alpha,
                       blue: backdrop.blueComponent + (foreground.blueComponent - backdrop.blueComponent) * alpha,
                       alpha: 1)
    }
}
