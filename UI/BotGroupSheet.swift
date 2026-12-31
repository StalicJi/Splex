import AppKit

@MainActor
final class BotGroupSheet: BotSheet, NSTextFieldDelegate {
    let name = NSTextField(string: "")
    let lead = NSPopUpButton()
    let developer = NSPopUpButton()
    private let disclosure = BotUI.column()
    private let eligibilityNote = BotUI.label("正在確認小組成員…", subdued: true, wraps: true)
    private let center: BotCenter
    private let work: BotWorkCoordinator
    private let project: (ProjectID) -> ProjectModel?
    private let editChecks: (String, NSWindow, @escaping () -> Void) -> Void
    private var eligibleDevelopers: [BotID: String] = [:]
    private var candidates: [Bot] = []
    private var groups: [BotGroup]?
    private var discussionMembership: [String?] = []
    private var validation: Task<Void, Never>?
    private var saving = false
    private(set) var savedGroup: BotGroup?

    init(center: BotCenter, work: BotWorkCoordinator, project: @escaping (ProjectID) -> ProjectModel?,
         editChecks: @escaping (String, NSWindow, @escaping () -> Void) -> Void) {
        self.center = center
        self.work = work
        self.project = project
        self.editChecks = editChecks
        super.init(title: "新增工作小組", height: 350)
        name.delegate = self
        lead.menu?.autoenablesItems = false
        developer.menu?.autoenablesItems = false
        lead.target = self
        lead.action = #selector(leadChanged)
        save.title = "新增"
        save.isEnabled = false

        let checks = VerticalScrollView(content: disclosure)
        checks.prefersContentHeight()
        checks.heightAnchor.constraint(lessThanOrEqualToConstant: 150).isActive = true
        let edit = BotUI.button("編輯檢查…") { [weak self] in
            guard let self, let root = selectedProject?.rootDirectory, let window else { return }
            self.editChecks(root, window) { [weak self] in self?.showDisclosure() }
        }
        editButton = edit
        edit.isEnabled = false
        let fields = [("名字", name as NSView), ("負責人", lead as NSView), ("開發者", developer as NSView)].map {
            title, control in
            control.setAccessibilityLabel(title)
            let label = BotUI.label(title)
            label.widthAnchor.constraint(equalToConstant: 58).isActive = true
            let row = NSStackView(views: [label, control])
            row.alignment = .centerY
            control.trailingAnchor.constraint(equalTo: row.trailingAnchor).isActive = true
            return row
        }
        configure(fields: fields + [eligibilityNote, checks, NSStackView(views: [edit, NSView()])])
        refreshCandidates()
    }

    private weak var editButton: NSButton?
    private var selectedLead: BotID? { selectedBot(in: lead) }
    private var selectedDeveloper: BotID? { selectedBot(in: developer) }

    private func selectedBot(in popup: NSPopUpButton) -> BotID? {
        guard let item = popup.selectedItem, item.isEnabled else { return nil }
        return item.representedObject as? BotID
    }
    private var selectedProject: ProjectModel? {
        candidates.first { $0.id == selectedLead }.flatMap { project($0.projectID) }
    }

    func refreshCandidates() {
        let bots = center.bots
        let memberships = bots.map { center.discussionMembership?($0.id) }
        guard bots != candidates || groups != work.groups || memberships != discussionMembership else { return }
        discussionMembership = memberships
        candidates = bots
        groups = work.groups
        validation?.cancel()
        save.isEnabled = false
        lead.isEnabled = false
        developer.isEnabled = false
        editButton?.isEnabled = false
        eligibilityNote.isHidden = false
        eligibilityNote.stringValue = "正在確認小組成員…"
        validation = Task { [weak self, work] in
            var leads: [BotID: String] = [:]
            var developers: [BotID: String] = [:]
            for bot in bots {
                if Task.isCancelled { return }
                leads[bot.id] = await work.ineligibility(of: bot.id, as: .lead)
                developers[bot.id] = await work.ineligibility(of: bot.id, as: .developer)
            }
            guard !Task.isCancelled, let self else { return }
            eligibleDevelopers = developers
            validation = nil
            fill(lead) { bot in
                leads[bot.id] ?? (bots.contains {
                    $0.id != bot.id && $0.projectID == bot.projectID && developers[$0.id] == nil
                } ? nil : "同專案沒有可選的 Codex 開發者。")
            }
            leadChanged()
        }
    }

    private func fill(_ popup: NSPopUpButton, reason: (Bot) -> String?) {
        let previous = popup.selectedItem?.representedObject as? BotID
        popup.removeAllItems()
        for bot in candidates {
            let problem = reason(bot)
            let title = problem.map { "\(bot.name) · \($0)" } ?? bot.name
            let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            item.representedObject = bot.id
            item.isEnabled = problem == nil
            item.toolTip = problem
            popup.menu?.addItem(item)
        }
        let available = popup.itemArray.filter(\.isEnabled)
        popup.select(available.first { ($0.representedObject as? BotID) == previous } ?? available.first)
        popup.isEnabled = !candidates.isEmpty
    }

    @objc private func leadChanged() {
        fill(developer) { bot in
            if let reason = eligibleDevelopers[bot.id] { return reason }
            guard let lead = candidates.first(where: { $0.id == selectedLead }) else { return "請先選擇負責人。" }
            if lead.id == bot.id { return "請選擇兩個不同的 Bot。" }
            return lead.projectID == bot.projectID ? nil : "兩位成員必須在同一個專案。"
        }
        let hasPair = selectedLead != nil && selectedDeveloper != nil
        eligibilityNote.stringValue = "請準備同專案的兩位 Bot，其中一位是可加入小組的 Codex 開發者。要跨專案或專案沒有 Git，請用『新增討論小組…』。"
        eligibilityNote.isHidden = hasPair
        showDisclosure()
        updateSave()
    }

    private func showDisclosure() {
        disclosure.arrangedSubviews.forEach { $0.removeFromSuperview() }
        editButton?.isEnabled = selectedProject != nil
        guard let project = selectedProject else { return }
        let settings = project.checkSettings ?? ProjectCheckSettings()
        let text = if !settings.hasChecks { "沒有設定檢查，負責人只能看差異審查。" }
            else if settings.runsAutomatically { "每次開發完會用你的權限執行，內容包含 Bot 剛寫的程式。" }
            else { "未開啟自動執行，開發完不會自動跑檢查。" }
        for line in ["\(project.name) 的檢查", text] + settings.checks.map({ "\($0.name)\n\($0.command)" }) {
            let label = BotUI.label(line, subdued: true, wraps: true)
            label.isSelectable = true
            disclosure.addArrangedSubview(label)
            label.widthAnchor.constraint(equalTo: disclosure.widthAnchor).isActive = true
        }
    }

    func controlTextDidChange(_ notification: Notification) { updateSave() }

    private func updateSave() {
        save.isEnabled = !saving && validation == nil && selectedLead != nil && selectedDeveloper != nil
            && !name.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    override func cancelSheet() {
        guard !saving else { return }
        validation?.cancel()
        super.cancelSheet()
    }

    override func saveSheet() {
        guard save.isEnabled, let lead = selectedLead, let developer = selectedDeveloper else { return }
        saving = true
        updateSave()
        let name = name.stringValue
        Task {
            do {
                savedGroup = try await work.createGroup(name: name, leadID: lead, developerID: developer)
                finishSave()
            } catch {
                showError(error.localizedDescription)
            }
            saving = false
            updateSave()
        }
    }
}

@MainActor
final class BotWorkResumeSheet: BotSheet {
    private let editor: NSTextView
    private let resume: (String) throws -> Void

    init(resume: @escaping (String) throws -> Void) {
        self.resume = resume
        let scroll = NSTextView.scrollableTextView()
        editor = scroll.documentView as! NSTextView
        super.init(title: "繼續 Bot 工作", height: 220)
        editor.isRichText = false
        editor.allowsUndo = true
        editor.font = Typography.text
        editor.setAccessibilityLabel("續作指示")
        scroll.borderType = .bezelBorder
        save.title = "繼續"
        configure(fields: [BotUI.label("可填續作指示，留白會重做停下的那一步。", subdued: true, wraps: true), scroll])
    }

    func present(on window: NSWindow) { present(on: window, focusing: editor) }

    override func saveSheet() {
        do {
            try resume(editor.string)
            finishSave()
        } catch {
            showError(error.localizedDescription)
        }
    }
}
