import AppKit

@MainActor
final class FilePaneHeaderView: NSView {
    var onActivate: (() -> Void)?
    var onMode: ((FilePaneState.Mode) -> Void)?
    var onOpenExternally: (() -> Void)?
    var onZoom: (() -> Void)?
    var onClose: (() -> Void)?

    private let icon = NSImageView()
    private let name = NSTextField(labelWithString: "")
    private let directory = Typography.dataLabel()
    private let modes = NSSegmentedControl(labels: ["預覽", "原始碼"], trackingMode: .selectOne, target: nil, action: nil)
    private let compactMode = PaneHeaderView.iconButton("chevron.left.forwardslash.chevron.right", fixedSize: false)
    private let external = PaneHeaderView.iconButton("arrow.up.right.square", fixedSize: false)
    private let zoom = PaneHeaderView.iconButton("arrow.up.left.and.arrow.down.right", fixedSize: false)
    private let close = PaneHeaderView.iconButton("xmark", fixedSize: false)
    private let rule = ChromeRuleView()

    private var canPreview = false
    private var mode: FilePaneState.Mode = .preview
    private static let rowHeight = PaneHeaderView.height
    private static let modeWidth: CGFloat = 94

    override var isFlipped: Bool { true }

    init() {
        super.init(frame: .zero)
        icon.image = NSImage(systemSymbolName: "doc.text", accessibilityDescription: nil)
        icon.symbolConfiguration = .init(pointSize: 13, weight: .regular)
        icon.contentTintColor = .secondaryLabelColor
        name.lineBreakMode = .byTruncatingMiddle
        modes.target = self
        modes.action = #selector(modeSelected)
        modes.segmentStyle = .rounded
        modes.font = Typography.text
        modes.setAccessibilityLabel("檔案顯示方式")
        configure(compactMode, #selector(toggleMode), "切換檔案顯示方式")
        configure(external, #selector(openExternally), "用預設 App 開啟")
        configure(zoom, #selector(toggleZoom), "放大窗格（⇧⌘↩）")
        configure(close, #selector(closePane), "關閉檔案（⌘W）")
        [icon, name, directory, modes, compactMode, external, zoom, close, rule].forEach { addSubview($0) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("不支援從 Interface Builder 建立") }

    func update(_ state: FilePaneState, focused: Bool, canPreview: Bool, mode: FilePaneState.Mode) {
        let url = state.url
        name.stringValue = url.lastPathComponent
        name.toolTip = state.path
        name.font = focused ? Typography.textEmphasized : Typography.text
        name.textColor = focused ? TechAccent.text : .labelColor
        let folder = url.deletingLastPathComponent().path
        directory.stringValue = (folder as NSString).abbreviatingWithTildeInPath
        directory.toolTip = state.path
        modes.selectedSegment = mode == .preview ? 0 : 1
        compactMode.toolTip = mode == .preview ? "切到原始碼" : "切到預覽"
        compactMode.setAccessibilityLabel(compactMode.toolTip)
        self.mode = mode
        self.canPreview = canPreview
        zoom.image = NSImage(systemSymbolName: state.isZoomed
            ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right", accessibilityDescription: nil)
        zoom.toolTip = state.isZoomed ? "還原窗格（⇧⌘↩）" : "放大窗格（⇧⌘↩）"
        zoom.setAccessibilityLabel(zoom.toolTip)
        needsLayout = true
    }

    func height(for width: CGFloat) -> CGFloat {
        if width >= inlineWidth { return Self.rowHeight }
        let actions = canPreview && width < fullToolsWidth + Spacing.small * 2 ? 4 : 3
        let columns = max(1, Int((width - Spacing.small * 2 + Spacing.tight) / step))
        let rows = (actions + columns - 1) / columns
        return Self.rowHeight + CGFloat(rows) * step
    }

    override func layout() {
        super.layout()
        let width = bounds.width
        let inline = width >= inlineWidth
        let usesSegments = canPreview && width >= fullToolsWidth + Spacing.small * 2
        let inset = min(Spacing.small, max(0, (width - PaneHeaderView.iconButtonSize) / 2))
        let rowSpace = max(0, width - inset * 2)
        let toolsWidth = usesSegments ? fullToolsWidth : iconToolsWidth + (canPreview ? step : 0)
        let nameSpace = inline ? max(0, rowSpace - toolsWidth - Spacing.tight) : rowSpace
        let iconWidth: CGFloat = nameSpace >= 30 ? 14 : 0
        icon.isHidden = iconWidth == 0
        icon.frame = CGRect(x: inset, y: (Self.rowHeight - 14) / 2, width: iconWidth, height: 14)
        let left = icon.frame.maxX + (iconWidth == 0 ? 0 : Spacing.tight)
        let textSpace = max(0, nameSpace - (left - inset))
        let nameWidth = min(ceil(name.attributedStringValue.size().width) + Spacing.tight, textSpace)
        let dirWidth = max(0, textSpace - nameWidth - Spacing.tight)
        name.frame = centered(name, x: left, width: nameWidth)
        directory.isHidden = dirWidth < 12
        directory.frame = centered(directory, x: name.frame.maxX + Spacing.tight, width: dirWidth)

        modes.isHidden = !usesSegments
        compactMode.isHidden = !canPreview || usesSegments
        let y = inline ? (Self.rowHeight - PaneHeaderView.iconButtonSize) / 2 : Self.rowHeight
        let controlsStart = max(inset, width - inset - toolsWidth)
        if usesSegments {
            modes.frame = CGRect(x: controlsStart, y: y, width: Self.modeWidth, height: PaneHeaderView.iconButtonSize)
        }
        let buttons = compactMode.isHidden ? [external, zoom, close] : [compactMode, external, zoom, close]
        let columns = usesSegments || inline ? buttons.count : max(1, Int((rowSpace + Spacing.tight) / step))
        let buttonsStart = usesSegments ? controlsStart + Self.modeWidth + Spacing.tight : controlsStart
        for (index, button) in buttons.enumerated() {
            button.frame = CGRect(x: buttonsStart + CGFloat(index % columns) * step,
                                  y: y + CGFloat(index / columns) * step,
                                  width: min(PaneHeaderView.iconButtonSize, rowSpace),
                                  height: PaneHeaderView.iconButtonSize)
        }
        rule.frame = CGRect(x: 0, y: bounds.height - 1, width: width, height: 1)
    }

    override func mouseDown(with event: NSEvent) { onActivate?() }

    private var step: CGFloat { PaneHeaderView.iconButtonSize + Spacing.tight }
    private var iconToolsWidth: CGFloat { step * 3 - Spacing.tight }
    private var fullToolsWidth: CGFloat { iconToolsWidth + (canPreview ? Self.modeWidth + Spacing.tight : 0) }
    private var inlineWidth: CGFloat { fullToolsWidth + Spacing.small * 2 + 30 }

    private func centered(_ label: NSTextField, x: CGFloat, width: CGFloat) -> CGRect {
        let height = ceil(label.intrinsicContentSize.height)
        return CGRect(x: x, y: floor((Self.rowHeight - height) / 2), width: width, height: height)
    }

    private func configure(_ button: NSButton, _ action: Selector, _ title: String) {
        button.target = self
        button.action = action
        button.toolTip = title
        button.setAccessibilityLabel(title)
    }

    @objc private func modeSelected() { onMode?(modes.selectedSegment == 0 ? .preview : .source) }
    @objc private func toggleMode() { onMode?(mode == .preview ? .source : .preview) }
    @objc private func openExternally() { onOpenExternally?() }
    @objc private func toggleZoom() { onZoom?() }
    @objc private func closePane() { onClose?() }
}
