import AppKit

@MainActor
class BotSheet: NSWindowController {
    let form = BotUI.column(spacing: Spacing.gutter)
    let save = NSButton(title: "儲存", target: nil, action: nil)
    let error = BotUI.label("", subdued: true, wraps: true)
    private weak var parentWindow: NSWindow?
    var afterDismiss: (() -> Void)?

    init(title: String, height: CGFloat) {
        let frame = NSRect(x: 0, y: 0, width: 430, height: height)
        let panel = NSPanel(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: false)
        panel.title = title
        panel.contentView = ChromePanelView(frame: frame)
        super.init(window: panel)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func configure(fields: [NSView]) {
        guard let container = window?.contentView else { return }
        let title = BotUI.label(window?.title ?? "")
        title.font = Typography.textEmphasized
        let cancel = NSButton(title: "取消", target: self, action: #selector(cancelSheet))
        cancel.bezelStyle = .rounded
        save.bezelStyle = .rounded
        cancel.keyEquivalent = "\u{1b}"
        save.target = self
        save.action = #selector(saveSheet)
        save.keyEquivalent = "\r"
        let footer = NSStackView(views: [NSView(), cancel, save])
        for view in [title] + fields + [error, NSView(), footer] {
            form.addArrangedSubview(view)
            view.widthAnchor.constraint(equalTo: form.widthAnchor).isActive = true
        }
        error.isHidden = true
        BotUI.embed(form, in: container, inset: Spacing.section)
    }

    func present(on parent: NSWindow, focusing initial: NSView) {
        guard let window, parent.attachedSheet == nil else { return }
        parentWindow = parent
        window.initialFirstResponder = initial
        parent.beginSheet(window) { [self] _ in
            self.window?.orderOut(nil)
            afterDismiss?()
        }
    }

    func showError(_ message: String, at field: NSTextField? = nil) {
        let label = field ?? error
        label.stringValue = message
        label.isHidden = message.isEmpty
    }

    @objc func saveSheet() {}

    @objc func cancelSheet() {
        if let window { parentWindow?.endSheet(window) }
    }
}

@MainActor
final class BotConfigurationSheet: BotSheet {
    let name = NSTextField(string: "")
    let responsibility = NSTextField(string: "")
    let agent = NSPopUpButton()
    let project = NSPopUpButton()
    let nameError = BotUI.label("", subdued: true, wraps: true)
    let projectError = BotUI.label("", subdued: true, wraps: true)
    let privacy = BotUI.label("", subdued: true, wraps: true)

    private(set) var savedBot: Bot?
    private let projects: [ProjectModel]
    private let saveConfiguration: (BotConfiguration) throws -> Bot

    init(bot: Bot?, projects: [ProjectModel], save: @escaping (BotConfiguration) throws -> Bot) {
        self.projects = projects
        saveConfiguration = save
        super.init(title: bot == nil ? "新增 Bot" : "編輯 Bot", height: 332)

        name.stringValue = bot?.name ?? ""
        responsibility.stringValue = bot?.responsibility ?? ""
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
            field("職責", control: responsibility),
            field("AI", control: agent, error: privacy),
            field("專案", control: project, error: projectError),
        ])
    }

    private var selectedProject: ProjectModel? {
        let offset = project.numberOfItems - projects.count
        let index = project.indexOfSelectedItem - offset
        return projects.indices.contains(index) ? projects[index] : nil
    }

    private func saveButtonState() { save.isEnabled = selectedProject != nil }

    @objc func updatePrivacy() {
        privacy.stringValue = TaskAgent.allCases[agent.indexOfSelectedItem].botPrivacyExplanation
    }

    @objc private func updateProject() {
        saveButtonState()
        showError(selectedProject == nil ? "請選擇專案。" : "", at: projectError)
    }

    override func saveSheet() {
        guard let project = selectedProject else { return }
        showError("", at: nameError)
        showError("")
        do {
            let config = BotConfiguration(name: name.stringValue, responsibility: responsibility.stringValue,
                                          agent: TaskAgent.allCases[agent.indexOfSelectedItem], projectID: project.id)
            savedBot = try saveConfiguration(config)
            cancelSheet()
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

    private func field(_ label: String, control: NSControl, error: NSTextField? = nil) -> NSView {
        control.setAccessibilityLabel(label)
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
final class BotMemorySheet: BotSheet, NSTextViewDelegate {
    let textView: NSTextView
    let countLabel = Typography.dataLabel()
    private let saveMemory: (String) throws -> Void

    init(memory: String, save: @escaping (String) throws -> Void) {
        let scroll = NSTextView.scrollableTextView()
        textView = scroll.documentView as! NSTextView
        saveMemory = save
        super.init(title: "修改記憶", height: 300)
        textView.isRichText = false
        textView.isAutomaticLinkDetectionEnabled = false
        textView.font = Typography.text
        textView.setAccessibilityLabel("記憶")
        textView.string = memory
        textView.delegate = self
        scroll.borderType = .bezelBorder
        scroll.setContentHuggingPriority(.defaultLow - 1, for: .vertical)
        configure(fields: [scroll, countLabel])
        textDidChange(Notification(name: NSText.didChangeNotification))
    }

    func textDidChange(_ notification: Notification) {
        countLabel.stringValue = "\(textView.string.count.formatted()) / \(BotCenter.memoryLimit.formatted()) 字"
        save.isEnabled = textView.string.count <= BotCenter.memoryLimit
        showError(save.isEnabled ? "" : BotActionError.longMemory.localizedDescription)
    }

    override func saveSheet() {
        do {
            try saveMemory(textView.string)
            cancelSheet()
        } catch {
            showError(error.localizedDescription)
        }
    }
}
