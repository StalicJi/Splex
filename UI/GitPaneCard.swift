import AppKit

/// Git 歷史的一張卡片，跟終端機窗格同一個樣子：上方 32pt 標題列（灰色等寬標題、標題後的附加元件、右側按鈕），
/// 下方是內容；8pt 圓角、1pt Chrome 細線色外框。
///
/// 背景用 `textBackgroundColor`，不用終端機主題色：diff 與語法上色是照系統外觀設計的，
/// 主題與系統外觀不一致（深色主題配淺色系統）時會看不清楚。
@MainActor
final class GitPaneCard: NSView {
    static let headerHeight = PaneHeaderView.height

    let titleLabel = Typography.dataLabel()
    /// 標題列（附加元件與按鈕放在這裡），測試與外層排版用。
    let header = NSStackView()
    let content: NSView

    /// - Parameters:
    ///   - prefix: 放在標題前面的元件（例如收合日誌欄的按鈕）。
    ///   - leading: 接在標題後面的元件（例如分支按鈕、分頁）。
    ///   - trailing: 靠右的按鈕，由左至右。
    init(title: String, prefix: [NSView] = [], leading: [NSView] = [], trailing: [NSView] = [], content: NSView) {
        self.content = content
        super.init(frame: .zero)
        wantsLayer = true
        redrawChromeWhenContrastChanges()
        layer?.cornerRadius = PaneCard.cornerRadius
        layer?.borderWidth = 1
        layer?.masksToBounds = true

        titleLabel.font = Typography.dataEmphasized
        titleLabel.stringValue = title
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.setContentCompressionResistancePriority(.defaultLow + 1, for: .horizontal)
        titleLabel.isHidden = title.isEmpty
        let spacer = NSView()
        spacer.setContentHuggingPriority(.init(1), for: .horizontal)
        header.setViews(prefix + [titleLabel] + leading + [spacer] + trailing, in: .leading)
        header.spacing = Spacing.small
        header.edgeInsets = NSEdgeInsets(
            top: 0, left: prefix.isEmpty ? Spacing.gutter : Spacing.tight, bottom: 0, right: Spacing.small)
        // 卡片被拉寬拉高時，標題列與內容不能用高 hugging 把視窗縮小（理由同 Git 歷史的標頭）。
        header.setHuggingPriority(.defaultLow, for: .horizontal)
        header.setClippingResistancePriority(.defaultLow, for: .horizontal)

        for subview in [header, content] {
            subview.translatesAutoresizingMaskIntoConstraints = false
            addSubview(subview)
        }
        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: topAnchor),
            header.leadingAnchor.constraint(equalTo: leadingAnchor),
            header.trailingAnchor.constraint(equalTo: trailingAnchor),
            header.heightAnchor.constraint(equalToConstant: Self.headerHeight),
            content.topAnchor.constraint(equalTo: header.bottomAnchor),
            content.leadingAnchor.constraint(equalTo: leadingAnchor),
            content.trailingAnchor.constraint(equalTo: trailingAnchor),
            content.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel(title)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("GitPaneCard 不支援從 Interface Builder 建立")
    }

    var title: String {
        get { titleLabel.stringValue }
        set {
            titleLabel.stringValue = newValue
            titleLabel.toolTip = newValue
            titleLabel.isHidden = newValue.isEmpty
            setAccessibilityLabel(newValue)
        }
    }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = NSColor.textBackgroundColor.cgColor
            layer?.borderColor = Chrome.hairline(increasesContrast: chromeIncreasesContrast).cgColor
        }
    }

    /// 卡片標題列上的純圖示按鈕：無框、`secondaryLabelColor`，tooltip 寫動作與快捷鍵。
    static func iconButton(
        _ symbolName: String, label: String, shortcut: String?, target: AnyObject?, action: Selector
    ) -> NSButton {
        let button = PixelAlignedIconButton(
            image: NSImage(systemSymbolName: symbolName, accessibilityDescription: label)!, target: target, action: action)
        button.title = ""
        button.imagePosition = .imageOnly
        button.isBordered = false
        button.contentTintColor = .secondaryLabelColor
        button.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 12, weight: .regular)
        button.toolTip = shortcut.map { "\(label)（\($0)）" } ?? label
        button.setAccessibilityLabel(label)
        button.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            button.widthAnchor.constraint(equalToConstant: PaneHeaderView.iconButtonSize),
            button.heightAnchor.constraint(equalToConstant: PaneHeaderView.iconButtonSize),
        ])
        return button
    }

    /// 標題列上的文字按鈕（複製 hash、翻譯、逐檔／全部）：無框、11pt。`isLink` 為 true 時用連結色。
    static func textButton(_ title: String, isLink: Bool = false, target: AnyObject?, action: Selector) -> NSButton {
        let button = NSButton(title: title, target: target, action: action)
        button.isBordered = false
        button.setContentHuggingPriority(.required, for: .horizontal)
        setTextButtonTitle(button, title, isLink: isLink, isSelected: false)
        return button
    }

    /// 文字按鈕的標題樣式：連結色、選取中（粗體加底線，像 Tab 的選取）或一般的次要文字色。
    static func setTextButtonTitle(_ button: NSButton, _ title: String, isLink: Bool = false, isSelected: Bool) {
        var attributes: [NSAttributedString.Key: Any] = [
            .font: isSelected ? NSFont.systemFont(ofSize: 11, weight: .semibold) : NSFont.systemFont(ofSize: 11),
            .foregroundColor: isLink ? NSColor.linkColor : isSelected ? NSColor.labelColor : NSColor.secondaryLabelColor,
        ]
        if isSelected {
            attributes[.underlineStyle] = NSUnderlineStyle.single.rawValue
            attributes[.baselineOffset] = 0
        }
        button.attributedTitle = NSAttributedString(string: title, attributes: attributes)
        button.setAccessibilityLabel(title)
    }
}
