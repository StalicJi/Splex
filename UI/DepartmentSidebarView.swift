import AppKit

struct DepartmentSidebarItem: Equatable {
    let department: Department
    let indicator: StatusIndicator
    let summary: String
    let pending: Bool
    var activity: DepartmentActivity? = nil
}

@MainActor
final class DepartmentSidebarView: NSStackView {
    static let cardHeight: CGFloat = 52
    fileprivate static let cardInset: CGFloat = 4
    private let global = DepartmentButton("全部暫停", symbol: "pause.fill")
    private let add = DepartmentButton("新增部門…", symbol: "plus")
    private let rows = NSStackView()
    private lazy var scroll = VerticalScrollView(content: rows)
    private lazy var rowsHeight = scroll.heightAnchor.constraint(equalToConstant: 0)
    private lazy var minimumRowsHeight = scroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 0)
    private lazy var maximumRowsHeight = scroll.heightAnchor.constraint(lessThanOrEqualToConstant: 0)
    private var items: [DepartmentSidebarItem] = []
    private var selected: DepartmentID?
    private var paused = false
    private var collapsed = false
    private var activityDots: [DepartmentCardActivityDots] = []

    private static let windowVisibilityChanges = [
        NSWindow.didChangeOcclusionStateNotification, NSWindow.didMiniaturizeNotification, NSWindow.didDeminiaturizeNotification,
    ]

    var onAction: ((DepartmentAction, DepartmentActionContext) -> Void)?
    var onSelect: ((DepartmentSidebarItem) -> Void)?

    init() {
        super.init(frame: .zero)
        orientation = .vertical
        alignment = .width
        spacing = 0
        add.image = NSImage(systemSymbolName: "plus", accessibilityDescription: "新增部門")
        add.symbolConfiguration = nil
        WorkspaceSidebarViewController.styleSectionAddButton(add, hint: add.title)
        add.onPress = { [weak self] in self?.onAction?(.newDepartment, .selection) }
        global.onPress = { [weak self] in self?.onAction?(.toggleAll, .selection) }
        let header = WorkspaceSidebarViewController.makeSectionHeader("DEPARTMENTS", addButton: add, actions: [global])

        rows.orientation = .vertical
        rows.alignment = .width
        rows.spacing = Spacing.small
        let inset = Self.cardInset
        rows.edgeInsets = NSEdgeInsets(top: inset, left: inset, bottom: inset, right: inset)
        scroll.scrollerStyle = .overlay
        scroll.isHidden = true
        rowsHeight.priority = VerticalScrollView.contentHeightPriority
        scroll.setContentHuggingPriority(.required, for: .vertical)
        NSLayoutConstraint.activate([rowsHeight, minimumRowsHeight, maximumRowsHeight])
        let line = DepartmentViews.line()
        for section in [header, scroll, line] {
            addArrangedSubview(section)
            section.widthAnchor.constraint(equalTo: widthAnchor).isActive = true
        }
        setCustomSpacing(Spacing.small, after: scroll)
        configure([], selected: nil, allPaused: false, canAdd: true)
        for name in [NSApplication.didHideNotification, NSApplication.didUnhideNotification] {
            NotificationCenter.default.addObserver(self, selector: #selector(updateActivityAnimations), name: name, object: nil)
        }
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(updateActivityAnimations),
            name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func configure(_ items: [DepartmentSidebarItem], selected: DepartmentID?, allPaused: Bool, canAdd: Bool) {
        add.isEnabled = canAdd
        global.isHidden = items.isEmpty
        global.toolTip = allPaused ? "全部繼續" : "全部暫停"
        global.setAccessibilityLabel(global.toolTip)
        paused = allPaused
        updateGlobalTitle()
        guard self.items != items || self.selected != selected else { return }
        let offset = self.items.isEmpty ? .zero : scroll.contentView.bounds.origin
        let previouslyFocused = (window?.firstResponder as? DepartmentSidebarRow)?.identifier
        var focusReplacement: DepartmentSidebarRow?
        self.items = items
        self.selected = selected
        activityDots.removeAll()
        rows.arrangedSubviews.forEach { rows.removeArrangedSubview($0); $0.removeFromSuperview() }
        scroll.isHidden = items.isEmpty
        for item in items {
            let id = item.department.id
            let row = DepartmentSidebarRow(item: item, selected: id == selected)
            row.onPress = { [weak self] in self?.onSelect?(item) }
            if let dots = row.activityView?.dots { activityDots.append(dots) }
            let menu = NSMenu()
            for action in [DepartmentAction.goToTerminal, .edit, .openTab, .remove] {
                let entry = action.menuItem(context: .department(id))
                if action == .edit { entry.title = "編輯…" }
                if action == .remove { entry.title = "移除…" }
                menu.addItem(entry)
            }
            row.menu = menu
            rows.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: rows.widthAnchor, constant: -2 * Self.cardInset).isActive = true
            if row.identifier == previouslyFocused { focusReplacement = row }
        }
        let visible = min(4, items.count)
        let rowHeight = Self.cardHeight + rows.spacing
        let height = CGFloat(visible) * rowHeight
        rowsHeight.constant = height
        minimumRowsHeight.constant = items.isEmpty ? 0 : rowHeight
        maximumRowsHeight.constant = height
        layoutSubtreeIfNeeded()
        if let focusReplacement { window?.makeFirstResponder(focusReplacement) }
        let clip = scroll.contentView
        let documentHeight = scroll.documentView?.bounds.height ?? 0
        let bottom = max(0, documentHeight - clip.bounds.height)
        clip.scroll(to: NSPoint(x: offset.x, y: max(0, min(offset.y, bottom))))
        scroll.reflectScrolledClipView(clip)
        updateActivityAnimations()
    }

    func setCollapsed(_ collapsed: Bool) {
        self.collapsed = collapsed
        updateActivityAnimations()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        for name in Self.windowVisibilityChanges {
            NotificationCenter.default.removeObserver(self, name: name, object: nil)
            if let window {
                NotificationCenter.default.addObserver(
                    self, selector: #selector(updateActivityAnimations), name: name, object: window)
            }
        }
        updateActivityAnimations()
    }

    override func viewDidHide() {
        super.viewDidHide()
        updateActivityAnimations()
    }

    override func viewDidUnhide() {
        super.viewDidUnhide()
        updateActivityAnimations()
    }

    @objc private func updateActivityAnimations() {
        guard !activityDots.isEmpty else { return }
        let visible = !collapsed && !isHiddenOrHasHiddenAncestor && !NSApp.isHidden
            && window?.isVisible == true && window?.occlusionState.contains(.visible) == true
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        for dots in activityDots {
            dots.updateAnimation(visible: visible, reduceMotion: reduceMotion)
        }
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        updateGlobalTitle()
    }

    private func updateGlobalTitle() {
        let compact = bounds.width > 0 && bounds.width < 232
        global.title = compact ? "" : (paused ? "全部繼續" : "全部暫停")
        global.imagePosition = compact ? .imageOnly : .imageLeading
        global.setSpacedSymbol(paused ? "play.fill" : "pause.fill", spacing: compact ? 0 : 4)
    }
}

@MainActor
final class DepartmentSidebarRow: DepartmentButton {
    let summary: NSTextField
    let duty: NSTextField
    let badge: DepartmentSidebarStatusBadge
    let activityView: DepartmentCardStatusView?
    private let attention: Bool
    private let selected: Bool
    private let paper = DepartmentSurface(radius: 8)

    init(item: DepartmentSidebarItem, selected: Bool) {
        self.selected = selected
        attention = item.pending
        badge = DepartmentSidebarStatusBadge(indicator: item.indicator)
        summary = DepartmentViews.label(item.summary, color: .secondaryLabelColor)
        duty = DepartmentViews.label(item.department.duty, color: .secondaryLabelColor)
        activityView = item.activity.map(DepartmentCardStatusView.init)
        super.init("")
        identifier = NSUserInterfaceItemIdentifier(item.department.id.description)
        isBordered = false
        var description = item.department.duty
        if let activity = item.activity, let activityView {
            description = activityView.statusText
            if let other = activityView.other { description += "，\(other.stringValue)" }
            toolTip = [item.department.duty, "對象：\(activity.partner.name)", "主題：\(activity.topic)",
                       activityView.statusText].joined(separator: "\n")
        } else {
            toolTip = item.department.duty
        }
        setAccessibilityLabel("\(item.department.name)，\(item.indicator.spokenName)，\(item.summary)，\(description)")
        duty.toolTip = item.department.duty
        duty.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let name = DepartmentViews.label(item.department.name, font: Typography.textEmphasized)
        let agent = Typography.dataLabel(item.department.agentType.rawValue)
        agent.setContentCompressionResistancePriority(.required, for: .horizontal)
        summary.setContentCompressionResistancePriority(.required, for: .horizontal)
        name.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let primary = DepartmentViews.row([name, agent, DepartmentViews.spacer(), summary], spacing: Spacing.tight)
        let text = DepartmentViews.column([primary, activityView?.inCardLine() ?? duty], spacing: Spacing.tight)
        text.setAccessibilityElement(false)
        let mark = DepartmentMarkView(number: item.department.markNumber, size: 28)
        let badgeBackground = DepartmentSidebarBadgeBackground(selected: selected)
        DepartmentViews.pin(badge, in: badgeBackground)
        DepartmentViews.pin(paper, in: self)
        for view in [mark, text, badgeBackground] {
            view.translatesAutoresizingMaskIntoConstraints = false
            paper.addSubview(view)
        }
        NSLayoutConstraint.activate([
            mark.leadingAnchor.constraint(
                equalTo: paper.leadingAnchor,
                constant: WorkspaceSidebarViewController.contentLeading - DepartmentSidebarView.cardInset),
            mark.centerYAnchor.constraint(equalTo: paper.centerYAnchor),
            text.leadingAnchor.constraint(equalTo: mark.trailingAnchor, constant: Spacing.small),
            text.trailingAnchor.constraint(equalTo: paper.trailingAnchor, constant: -9),
            text.centerYAnchor.constraint(equalTo: paper.centerYAnchor),
            badgeBackground.centerXAnchor.constraint(equalTo: mark.trailingAnchor, constant: -5),
            badgeBackground.centerYAnchor.constraint(equalTo: mark.bottomAnchor, constant: -4),
            badgeBackground.widthAnchor.constraint(equalToConstant: 14),
            badgeBackground.heightAnchor.constraint(equalTo: badgeBackground.widthAnchor),
        ])
        heightAnchor.constraint(equalToConstant: DepartmentSidebarView.cardHeight).isActive = true
        NotificationCenter.default.addObserver(
            self, selector: #selector(updateColors), name: StatusBadge.paletteDidChange, object: nil)
        updateColors()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func hitTest(_ point: NSPoint) -> NSView? {
        super.hitTest(point) == nil ? nil : self
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateColors()
    }

    @objc private func updateColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            paper.fill = selected ? Chrome.selected : nil
            paper.stroke = selected ? TechAccent.border(against: Chrome.panel, in: effectiveAppearance) : nil
            summary.textColor = attention ? StatusColors.color(for: .waiting, palette: StatusBadge.palette,
                                                               appearance: effectiveAppearance) : .secondaryLabelColor
        }
    }
}

@MainActor
final class DepartmentSidebarStatusBadge: NSView {
    private static let glyphSize: CGFloat = 10
    private let indicator: StatusIndicator
    private let glyph = NSImageView()
    private let halo = AccentHalo()
    private var contrastOverride: Bool?

    var symbolName: String { indicator.symbolName }
    var increasesContrast: Bool {
        get { contrastOverride ?? chromeIncreasesContrast }
        set {
            contrastOverride = newValue
            updateHalo()
        }
    }

    init(indicator: StatusIndicator) {
        self.indicator = indicator
        super.init(frame: .zero)
        setAccessibilityElement(false)
        toolTip = indicator.spokenName
        wantsLayer = true
        layer?.addSublayer(halo.layer)
        let symbol = NSImage(systemSymbolName: indicator.symbolName, accessibilityDescription: nil)
        glyph.image = symbol?.withSymbolConfiguration(.init(pointSize: 9, weight: .semibold))
        glyph.imageScaling = .scaleProportionallyDown
        glyph.setAccessibilityElement(false)
        glyph.translatesAutoresizingMaskIntoConstraints = false
        addSubview(glyph)
        NSLayoutConstraint.activate([
            glyph.widthAnchor.constraint(equalToConstant: Self.glyphSize),
            glyph.heightAnchor.constraint(equalTo: glyph.widthAnchor),
            glyph.centerXAnchor.constraint(equalTo: centerXAnchor),
            glyph.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        NotificationCenter.default.addObserver(
            self, selector: #selector(updateColors), name: StatusBadge.paletteDidChange, object: nil)
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(updateHalo), name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
            object: nil)
        updateColors()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateColors()
    }

    override func layout() {
        super.layout()
        updateHalo()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        updateHalo()
    }

    @objc private func updateColors() {
        glyph.contentTintColor = StatusColors.symbolColor(for: indicator.tone, palette: StatusBadge.palette,
                                                          appearance: effectiveAppearance)
        updateHalo()
    }

    @objc private func updateHalo() {
        let appearance = effectiveAppearance
        let isDot = indicator == SessionStatus.running.indicator || indicator == SessionStatus.waiting.indicator
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        halo.layer.frame = bounds
        appearance.performAsCurrentDrawingAppearance {
            halo.applyDot(to: halo.layer, color: glyph.contentTintColor ?? .clear, radius: Self.glyphSize / 2,
                          dark: Chrome.isDark(appearance), enabled: isDot && !increasesContrast)
        }
    }
}

@MainActor
private final class DepartmentSidebarBadgeBackground: NSView {
    private let selected: Bool

    init(selected: Bool) {
        self.selected = selected
        super.init(frame: .zero)
        setAccessibilityElement(false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        (selected ? Chrome.selected : Chrome.panel).setFill()
        NSBezierPath(ovalIn: bounds).fill()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }
}
