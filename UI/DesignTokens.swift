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

/// 字級：區段標題 → 說明 → 內文 → 列名稱，另有一級給 Inspector 的數字指標。
@MainActor
enum Typography {
    /// 說明文字、狀態列。
    static let caption = NSFont.systemFont(ofSize: 11)
    /// 一般值與內文。
    static let body = NSFont.systemFont(ofSize: 12)
    /// Sidebar 的 Workspace 名稱。
    static let rowTitle = NSFont.systemFont(ofSize: 13)
    static let rowTitleSelected = NSFont.systemFont(ofSize: 13, weight: .semibold)
    /// Inspector 的區段名稱。
    static let label = NSFont.systemFont(ofSize: 11, weight: .medium)
    /// Inspector 的數字指標；數字等寬，變動時不會左右跳動。
    static let metric = NSFont.monospacedDigitSystemFont(ofSize: 17, weight: .semibold)

    /// 區段標題（WORKSPACES、QUICK ACCESS、INSPECTOR）：小字、粗體、淡色、略加字距。
    static func sectionHeader(_ text: String) -> NSTextField {
        let label = NSTextField(labelWithString: text)
        label.attributedStringValue = NSAttributedString(string: text, attributes: [
            .font: NSFont.systemFont(ofSize: 11, weight: .semibold),
            .foregroundColor: NSColor.tertiaryLabelColor,
            .kern: 0.5,
        ])
        label.setAccessibilityRole(.staticText)
        return label
    }
}
