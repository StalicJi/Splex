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
    /// 作用中窗格標題列的名稱：等寬字加粗。
    static let dataEmphasized = NSFont.monospacedSystemFont(ofSize: 11, weight: .semibold)
    /// 狀態字（WAIT／RUN／EXIT／FAIL）。
    static let token = NSFont.monospacedSystemFont(ofSize: 11, weight: .semibold)

    /// 區段標題（WORKSPACES）：同一個字級，靠大寫、字重與字距區分層次。
    /// 標題不是資料，所以用系統字而不是等寬字。
    static func sectionHeader(_ text: String) -> NSTextField {
        let label = NSTextField(labelWithString: text)
        label.attributedStringValue = sectionHeaderText(text)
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
    static let title = NSFont.systemFont(ofSize: 15, weight: .semibold)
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
/// 底色是無彩的灰，不是狀態色，所以不違反 One Plate Rule（WAIT 仍是唯一的有色色塊）。
@MainActor
enum InspectorGroup {
    static let cornerRadius: CGFloat = 8
    static let padding: CGFloat = Spacing.small
    /// Inspector 很窄（`compactWidth` 以下）時的內距。
    static let compactPadding: CGFloat = Spacing.tight
    /// Inspector 窄於這個寬度時改用精簡版面：狀態欄位只有符號、經過時間移到 tooltip。
    static let compactWidth: CGFloat = 260
    /// 底色是 `quaternaryLabelColor`（Tab 滑過時的底）的一半濃度：深淺色都看得出範圍，又比滑過的 Tab 安靜。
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
