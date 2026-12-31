import AppKit

@MainActor
class BotSheet: NSWindowController {
    let form = BotUI.column(spacing: Spacing.gutter)
    let save: NSButton = BotSheetButton(title: "儲存", target: nil, action: nil)
    fileprivate let cancel: NSButton = BotSheetButton(title: "取消", target: nil, action: nil)
    let error = BotUI.label("", subdued: true, wraps: true)
    private weak var parentWindow: NSWindow?
    var readPersistenceWarning: (() -> String?)?
    var afterSave: ((String?) -> Void)?
    private var persistenceWarning: String?
    private var fitsContent = false

    init(title: String, height: CGFloat) {
        let frame = NSRect(x: 0, y: 0, width: 430, height: height)
        let panel = BotSheetPanel(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: false)
        panel.title = title
        panel.contentView = ChromePanelView(frame: frame)
        super.init(window: panel)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func configure(fields: [NSView], fitsContent: Bool = false) {
        self.fitsContent = fitsContent
        guard let container = window?.contentView else { return }
        let title = BotUI.label(window?.title ?? "")
        title.font = Typography.textEmphasized
        cancel.target = self
        cancel.action = #selector(cancelSheet)
        cancel.bezelStyle = .rounded
        save.bezelStyle = .rounded
        cancel.keyEquivalent = "\u{1b}"
        save.target = self
        save.action = #selector(saveSheet)
        save.keyEquivalent = "\r"
        let footer = NSStackView(views: [NSView(), cancel, save])
        for view in [title] + fields + [error, footer] {
            form.addArrangedSubview(view)
            view.widthAnchor.constraint(equalTo: form.widthAnchor).isActive = true
        }
        error.isHidden = true
        if fitsContent {
            form.translatesAutoresizingMaskIntoConstraints = false
            container.addSubview(form)
            NSLayoutConstraint.activate([
                form.topAnchor.constraint(equalTo: container.topAnchor, constant: Spacing.section),
                form.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: Spacing.section),
                form.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -Spacing.section),
            ])
            resizeToFit()
        } else {
            BotUI.embed(form, in: container, inset: Spacing.section)
        }
    }

    func resizeToFit() {
        guard fitsContent, let window, let container = window.contentView else { return }
        container.layoutSubtreeIfNeeded()
        let height = ceil(form.fittingSize.height + 2 * Spacing.section)
        if abs(container.bounds.height - height) > 0.5 {
            window.setContentSize(NSSize(width: container.bounds.width, height: height))
        }
    }

    func present(on parent: NSWindow, focusing initial: NSView) {
        guard let window, parent.attachedSheet == nil else { return }
        parentWindow = parent
        window.initialFirstResponder = initial
        parent.beginSheet(window) { [self] response in
            self.window?.orderOut(nil)
            if response == .OK { afterSave?(persistenceWarning) }
        }
    }

    func showError(_ message: String, at field: NSTextField? = nil) {
        let label = field ?? error
        label.stringValue = message
        label.isHidden = message.isEmpty
        resizeToFit()
    }

    func finishSave() {
        persistenceWarning = readPersistenceWarning?()
        if let window { parentWindow?.endSheet(window, returnCode: .OK) }
    }

    @objc func saveSheet() {}

    @objc func cancelSheet() {
        if let window { parentWindow?.endSheet(window) }
    }
}

@MainActor
private final class BotSheetPanel: NSPanel {
    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, let sheet = windowController as? BotConfigurationSheet,
           sheet.handleKeyboard(event) { return }
        super.sendEvent(event)
    }
}

@MainActor
private final class BotSheetButton: NSButton {
    override var acceptsFirstResponder: Bool {
        window?.windowController is BotConfigurationSheet ? isEnabled : super.acceptsFirstResponder
    }
}

@MainActor
private final class BotSheetPopup: NSPopUpButton {
    override var acceptsFirstResponder: Bool { isEnabled }
}

@MainActor
final class BotConfigurationSheet: BotSheet {
    let name = NSTextField(string: "")
    let responsibility: NSTextView
    let agent: NSPopUpButton = BotSheetPopup()
    let project: NSPopUpButton = BotSheetPopup()
    let nameError = BotUI.label("", subdued: true, wraps: true)
    let projectError = BotUI.label("", subdued: true, wraps: true)
    let privacy = BotUI.label("", subdued: true, wraps: true)
    private let lockNote = BotUI.label("", subdued: true, wraps: true)
    var readGroupLock: (() -> Bool)?
    var readLockedConfiguration: (() -> BotConfiguration?)?
    private var lockedConfiguration: BotConfiguration?
    private var avatarChoices: [[BotAvatarChoice]] = []
    private let avatarOutline = BotAvatarSelectionOutline()
    private var chosenAvatar: BotAvatarStyle?

    private(set) var savedBot: Bot?
    private let projects: [ProjectModel]
    private let saveConfiguration: (BotConfiguration) throws -> Bot

    init(bot: Bot?, projects: [ProjectModel], suggestedAvatar: BotAvatarStyle = .square, avatarCompanion: Bot? = nil,
         save: @escaping (BotConfiguration) throws -> Bot) {
        let editor = NSTextView.scrollableTextView()
        responsibility = editor.documentView as! NSTextView
        self.projects = projects
        saveConfiguration = save
        super.init(title: bot == nil ? "新增 Bot" : "編輯 Bot", height: 332)

        self.save.title = bot == nil ? "新增" : "儲存"
        name.stringValue = bot?.name ?? ""
        responsibility.string = bot?.responsibility ?? ""
        responsibility.font = Typography.text
        responsibility.isRichText = false
        responsibility.allowsUndo = true
        responsibility.isAutomaticLinkDetectionEnabled = false
        responsibility.textContainerInset = NSSize(width: Spacing.tight, height: Spacing.tight)
        responsibility.setAccessibilityLabel("職責")
        editor.borderType = .bezelBorder
        let lineHeight = responsibility.layoutManager?.defaultLineHeight(for: Typography.text) ?? 16
        editor.heightAnchor.constraint(equalToConstant: ceil(lineHeight * 4) + 2 * Spacing.tight + 4).isActive = true
        agent.addItems(withTitles: TaskAgent.allCases.map(\.botDisplayName))
        agent.selectItem(at: TaskAgent.allCases.firstIndex(of: bot?.agent ?? .claude) ?? 0)
        agent.target = self
        agent.action = #selector(updatePrivacy)
        if let bot, !projects.contains(where: { $0.id == bot.projectID }) {
            project.addItem(withTitle: "原專案已不存在")
        }
        let offset = project.numberOfItems
        projects.forEach { entry in
            let item = NSMenuItem(title: entry.name, action: nil, keyEquivalent: "")
            item.toolTip = entry.rootDirectory
            project.menu?.addItem(item)
        }
        if let selected = projects.firstIndex(where: { $0.id == bot?.projectID }) {
            project.selectItem(at: selected + offset)
        }
        if offset > 0 || projects.isEmpty {
            showError(projects.isEmpty ? "請先建立 Workspace 並關聯 Project。" : "請選擇專案。", at: projectError)
        }
        project.target = self
        project.action = #selector(updateProject)
        if project.numberOfItems == 0 { project.addItem(withTitle: "無可用的專案") }
        project.isEnabled = !projects.isEmpty
        saveButtonState()
        updatePrivacy()
        nameError.isHidden = true
        configure(fields: [
            field("名字", control: name, error: nameError),
            field("職責", control: editor, focusedView: responsibility),
            field("頭像", control: avatarPicker(selected: bot?.avatar ?? suggestedAvatar, companion: avatarCompanion)),
            field("AI", control: agent, error: privacy),
            field("專案", control: project, error: projectError),
            lockNote,
        ], fitsContent: true)
        form.addSubview(avatarOutline, positioned: .above, relativeTo: nil)
        if let selected = avatarChoices.joined().first(where: { $0.state == .on }) {
            avatarOutline.show(around: selected)
        }
        lockNote.isHidden = true
        resizeToFit()
    }

    private var selectedProject: ProjectModel? {
        let offset = project.numberOfItems - projects.count
        let index = project.indexOfSelectedItem - offset
        return projects.indices.contains(index) ? projects[index] : nil
    }

    private func saveButtonState() { save.isEnabled = lockedConfiguration != nil || selectedProject != nil }

    func refreshProviderLock() {
        let current = readLockedConfiguration?()
        let grouped = readGroupLock?() == true
        let unlocked = current == nil && !grouped
        guard lockedConfiguration != current || agent.isEnabled != unlocked else { return }
        lockedConfiguration = current
        agent.isEnabled = unlocked
        project.isEnabled = unlocked && !projects.isEmpty
        if let current {
            agent.selectItem(at: TaskAgent.allCases.firstIndex(of: current.agent) ?? 0)
            let offset = project.numberOfItems - projects.count
            if let index = projects.firstIndex(where: { $0.id == current.projectID }) {
                project.selectItem(at: index + offset)
            } else if offset > 0 {
                project.selectItem(at: 0)
            }
        }
        updatePrivacy()
        updateProject()
        let note = if grouped { "小組成員不能更換 AI 或專案。" }
            else if current != nil { "有訊息正在處理或等待，暫時不能變更 AI 與專案。" }
            else { "" }
        showError(note, at: lockNote)
    }

    @objc func updatePrivacy() {
        privacy.stringValue = TaskAgent.allCases[agent.indexOfSelectedItem].botPrivacyExplanation
        resizeToFit()
    }

    @objc private func updateProject() {
        saveButtonState()
        showError(selectedProject == nil ? "請選擇專案。" : "", at: projectError)
    }

    override func saveSheet() {
        refreshProviderLock()
        guard let projectID = lockedConfiguration?.projectID ?? selectedProject?.id else { return }
        showError("", at: nameError)
        showError("")
        do {
            let config = BotConfiguration(name: name.stringValue, responsibility: responsibility.string,
                                          agent: lockedConfiguration?.agent ?? TaskAgent.allCases[agent.indexOfSelectedItem],
                                          projectID: projectID, avatar: chosenAvatar)
            savedBot = try saveConfiguration(config)
            finishSave()
        } catch let problem as BotActionError {
            switch problem {
            case .emptyName, .longName, .invalidName, .duplicateName:
                showError(problem.localizedDescription, at: nameError)
                window?.makeFirstResponder(name)
            default:
                showError(problem.localizedDescription)
            }
        } catch {
            showError(error.localizedDescription)
        }
    }

    private func avatarPicker(selected: BotAvatarStyle, companion: Bot?) -> NSView {
        let rows = [BotAvatarStyle.robots, BotAvatarStyle.roles].map { styles in
            let buttons = styles.map { style in
                let button = BotAvatarChoice(style)
                button.target = self
                button.action = #selector(selectAvatar(_:))
                if let companion, companion.avatar == style {
                    button.isEnabled = false
                    button.toolTip = "\(companion.name)正在使用"
                    button.setAccessibilityHelp(button.toolTip)
                }
                button.markSelected(style == selected)
                return button
            }
            avatarChoices.append(buttons)
            let row = NSStackView(views: buttons)
            row.spacing = Spacing.tight
            return row
        }
        return BotUI.column(rows, spacing: Spacing.tight)
    }

    @objc private func selectAvatar(_ button: BotAvatarChoice) {
        guard button.isEnabled else { return }
        chosenAvatar = button.style
        avatarChoices.joined().forEach { $0.markSelected($0 === button) }
        avatarOutline.show(around: button)
    }

    fileprivate func handleKeyboard(_ event: NSEvent) -> Bool {
        guard let window, event.modifierFlags.intersection([.command, .option, .control]).isEmpty else { return false }
        if let editor = window.firstResponder as? NSTextView, editor.hasMarkedText() { return false }
        let key = event.charactersIgnoringModifiers
        if key == "\t" || key == "\u{19}" {
            moveTabFocus(in: window, backwards: event.modifierFlags.contains(.shift))
            return true
        }
        guard let choice = window.firstResponder as? BotAvatarChoice else { return false }
        if key == " " {
            selectAvatar(choice)
            return true
        }
        let next: BotAvatarChoice?
        switch event.specialKey {
        case .leftArrow: next = nextAvatar(from: choice, offset: -1)
        case .rightArrow: next = nextAvatar(from: choice, offset: 1)
        case .upArrow: next = adjacentRowAvatar(from: choice, offset: -1)
        case .downArrow: next = adjacentRowAvatar(from: choice, offset: 1)
        default: return false
        }
        if let next { window.makeFirstResponder(next) }
        return true
    }

    private func moveTabFocus(in window: NSWindow, backwards: Bool) {
        // AppKit 會依系統鍵盤導覽設定略過按鈕，表單需要固定的順序。
        let avatar = avatarChoices.joined().first { $0.state == .on }
        let candidates: [NSView?] = [name, responsibility, avatar, agent, project, cancel, save]
        let stops = candidates.compactMap { $0 }.filter { ($0 as? NSControl)?.isEnabled != false }
        let current = window.firstResponder.flatMap { focused in
            stops.firstIndex { view in
                view === focused || (view as? NSTextField)?.currentEditor() === focused
                    || (view is BotAvatarChoice && focused is BotAvatarChoice)
            }
        }
        let index = current.map { ($0 + (backwards ? -1 : 1) + stops.count) % stops.count }
            ?? (backwards ? stops.count - 1 : 0)
        window.makeFirstResponder(stops[index])
    }

    private func nextAvatar(from choice: BotAvatarChoice, offset: Int) -> BotAvatarChoice? {
        let enabled = avatarChoices.joined().filter(\.isEnabled)
        guard let index = enabled.firstIndex(where: { $0 === choice }) else { return nil }
        return enabled[(index + offset + enabled.count) % enabled.count]
    }

    private func adjacentRowAvatar(from choice: BotAvatarChoice, offset: Int) -> BotAvatarChoice? {
        guard let rowIndex = avatarChoices.firstIndex(where: { $0.contains(where: { $0 === choice }) }),
              let column = avatarChoices[rowIndex].firstIndex(where: { $0 === choice }),
              avatarChoices.indices.contains(rowIndex + offset) else { return nil }
        return avatarChoices[rowIndex + offset].enumerated().filter { $0.element.isEnabled }
            .min { abs($0.offset - column) < abs($1.offset - column) }?.element
    }

    private func field(
        _ label: String, control: NSView, error: NSTextField? = nil, focusedView: NSView? = nil
    ) -> NSView {
        (focusedView ?? control).setAccessibilityLabel(label)
        let title = BotUI.label(label)
        title.widthAnchor.constraint(equalToConstant: 36).isActive = true
        let field = NSStackView(views: [title, control])
        field.alignment = .centerY
        let column = BotUI.column([field], spacing: Spacing.tight)
        field.widthAnchor.constraint(equalTo: column.widthAnchor).isActive = true
        if let error {
            column.addArrangedSubview(error)
            error.leadingAnchor.constraint(equalTo: control.leadingAnchor).isActive = true
            error.trailingAnchor.constraint(equalTo: column.trailingAnchor).isActive = true
        }
        return column
    }
}

@MainActor
private final class BotAvatarChoice: NSButton {
    private let icon: BotAvatar
    var style: BotAvatarStyle { icon.style }

    init(_ style: BotAvatarStyle) {
        icon = BotAvatar(style, size: .picker)
        super.init(frame: icon.frame)
        isBordered = false
        title = ""
        setButtonType(.pushOnPushOff)
        setAccessibilityLabel(style.spokenName)
        toolTip = style.spokenName
        focusRingType = .exterior
        BotUI.embed(icon, in: self)
        widthAnchor.constraint(equalToConstant: 40).isActive = true
        heightAnchor.constraint(equalTo: widthAnchor).isActive = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var acceptsFirstResponder: Bool { isEnabled }

    override func hitTest(_ point: NSPoint) -> NSView? {
        super.hitTest(point) == nil ? nil : self
    }

    override func draw(_ dirtyRect: NSRect) {}
    override var focusRingMaskBounds: NSRect { bounds }
    override func drawFocusRingMask() {
        NSBezierPath(roundedRect: bounds, xRadius: 9.6, yRadius: 9.6).fill()
    }

    func markSelected(_ selected: Bool) {
        state = selected ? .on : .off
        setAccessibilityValue(selected ? "已選取" : "")
        icon.alphaValue = isEnabled ? 1 : 0.45
    }
}

@MainActor
private final class BotAvatarSelectionOutline: NSView {
    private let stroke = CAShapeLayer()
    private var position: [NSLayoutConstraint] = []

    init() {
        // 40pt 圖樣外預留 1pt 間隔和 2pt 外框，整個筆畫都在容器內。
        let side = BotAvatar.Size.picker.rawValue + 6
        super.init(frame: NSRect(x: 0, y: 0, width: side, height: side))
        translatesAutoresizingMaskIntoConstraints = false
        widthAnchor.constraint(equalToConstant: side).isActive = true
        heightAnchor.constraint(equalTo: widthAnchor).isActive = true
        setAccessibilityElement(false)
        wantsLayer = true
        stroke.frame = bounds
        stroke.fillColor = nil
        stroke.lineWidth = 2
        stroke.path = BotAvatar.silhouette(bounds.insetBy(dx: 3, dy: 3), outset: 2)
        layer?.addSublayer(stroke)
        updateStrokeColor()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func show(around choice: NSView) {
        NSLayoutConstraint.deactivate(position)
        position = [centerXAnchor.constraint(equalTo: choice.centerXAnchor),
                    centerYAnchor.constraint(equalTo: choice.centerYAnchor)]
        NSLayoutConstraint.activate(position)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateStrokeColor()
    }

    private func updateStrokeColor() {
        stroke.strokeColor = TechAccent.border(against: Chrome.panel, in: effectiveAppearance).cgColor
    }
}

@MainActor
final class BotMemorySheet: BotSheet, NSTextViewDelegate {
    let textView: NSTextView
    let countLabel = Typography.dataLabel()
    private let saveMemory: (String) throws -> Void
    private let readMemory: () throws -> String
    private var expectedMemory: String
    private let latest: NSTextView
    private let conflict: NSStackView

    init(memory: String, readMemory: @escaping () throws -> String, save: @escaping (String) throws -> Void) {
        let scroll = NSTextView.scrollableTextView()
        textView = scroll.documentView as! NSTextView
        saveMemory = save
        self.readMemory = readMemory
        expectedMemory = memory
        let latestScroll = NSTextView.scrollableTextView()
        latest = latestScroll.documentView as! NSTextView
        conflict = BotUI.column([Typography.sectionHeader("目前的記憶"), latestScroll], spacing: Spacing.tight)
        super.init(title: "修改記憶", height: 300)
        textView.isRichText = false
        textView.allowsUndo = true
        textView.isAutomaticLinkDetectionEnabled = false
        textView.font = Typography.text
        textView.setAccessibilityLabel("記憶")
        textView.string = memory
        textView.delegate = self
        scroll.borderType = .bezelBorder
        scroll.setContentHuggingPriority(.defaultLow - 1, for: .vertical)
        latest.isEditable = false
        latest.isRichText = false
        latest.font = Typography.text
        latest.setAccessibilityLabel("目前的記憶")
        latestScroll.borderType = .bezelBorder
        latestScroll.heightAnchor.constraint(equalToConstant: 84).isActive = true
        latestScroll.widthAnchor.constraint(equalTo: conflict.widthAnchor).isActive = true
        conflict.isHidden = true
        configure(fields: [scroll, countLabel, conflict])
        textDidChange(Notification(name: NSText.didChangeNotification))
    }

    func textDidChange(_ notification: Notification) {
        countLabel.stringValue = "\(textView.string.count.formatted()) / \(BotCenter.memoryLimit.formatted()) 字"
        save.isEnabled = textView.string.count <= BotCenter.memoryLimit
        let message = conflict.isHidden ? "" : "記憶已經有新內容。草稿已保留，請先查看目前的記憶。"
        showError(save.isEnabled ? message : BotActionError.longMemory.localizedDescription)
    }

    override func saveSheet() {
        do {
            let current = try readMemory()
            guard current == expectedMemory else {
                expectedMemory = current
                latest.string = current
                if conflict.isHidden, let window, let size = window.contentView?.bounds.size {
                    conflict.isHidden = false
                    window.setContentSize(NSSize(width: size.width, height: size.height + 126))
                }
                save.title = "確認覆寫"
                textDidChange(Notification(name: NSText.didChangeNotification))
                return
            }
            try saveMemory(textView.string)
            finishSave()
        } catch {
            showError(error.localizedDescription)
        }
    }
}
