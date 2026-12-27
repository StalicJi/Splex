import AppKit

@MainActor
final class DepartmentSheet: NSObject, NSTextFieldDelegate, NSTextViewDelegate {
    struct WorkspaceChoice {
        struct Pane {
            let id: PaneID
            let title: String
        }
        let workspace: WorkspaceModel
        let project: String
        let panes: [Pane]
    }

    enum Mode {
        case create([WorkspaceChoice])
        case edit(Department)
        case conversation([Department])
    }

    private enum LaunchChoice {
        case newTab(TaskAgent)
        case pane(PaneID)
    }

    enum Submission {
        case create(DepartmentDraft)
        case edit(DepartmentID, name: String, duty: String)
        case conversation(topic: String, first: DepartmentID, second: DepartmentID, recipient: DepartmentID, body: String)
    }

    let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 460, height: 300),
                        styleMask: [.titled], backing: .buffered, defer: false)
    private let name = NSTextField()
    private let duty = NSTextField()
    private let workspace = NSPopUpButton()
    private let launch = NSPopUpButton()
    private let first = NSPopUpButton()
    private let second = NSPopUpButton()
    private let recipient = NSPopUpButton()
    private let body = NSTextView()
    private let nameIssue = DepartmentViews.wrapped("", color: .secondaryLabelColor)
    private let dutyIssue = DepartmentViews.wrapped("", color: .secondaryLabelColor)
    private let launchIssue = DepartmentViews.wrapped("", color: .secondaryLabelColor)
    private let bodyIssue = DepartmentViews.wrapped("", color: .secondaryLabelColor)
    private let save = DepartmentButton("")
    private let cancel = DepartmentButton("取消")
    private let mode: Mode
    private let center: DepartmentCenter
    private let validatePane: (PaneID, WorkspaceModel) throws -> Void
    private let submit: (Submission) async throws -> Void
    private var working = false
    private var editedName = false

    init(
        mode: Mode, center: DepartmentCenter,
        validatePane: @escaping (PaneID, WorkspaceModel) throws -> Void,
        submit: @escaping (Submission) async throws -> Void
    ) {
        self.mode = mode
        self.center = center
        self.validatePane = validatePane
        self.submit = submit
        super.init()

        let fields: [NSView]
        switch mode {
        case .create(let workspaces):
            panel.title = "新增部門"
            save.title = "建立"
            let duplicateNames = Dictionary(grouping: workspaces, by: \.workspace.name)
            for choice in workspaces {
                let model = choice.workspace
                let title = duplicateNames[model.name, default: []].count > 1
                    ? "\(model.name) · \(model.workingDirectory)" : model.name
                appendChoice(title, value: model.id, to: workspace)
            }
            fields = [field("名稱", name, issue: nameIssue), field("職責", duty, issue: dutyIssue),
                      field("Workspace", workspace), field("執行方式", launch, issue: launchIssue)]
            loadWorkspace()
        case .edit(let department):
            panel.title = "編輯部門"
            save.title = "儲存"
            name.stringValue = department.name
            duty.stringValue = department.duty
            fields = [field("名稱", name, issue: nameIssue), field("職責", duty, issue: dutyIssue)]
        case .conversation(let departments):
            panel.title = "新增對話"
            save.title = "開始對話"
            for department in departments {
                appendChoice(department.name, value: department.id, to: first)
                appendChoice(department.name, value: department.id, to: second)
            }
            if let id = departments.dropFirst().first?.id {
                second.select(second.itemArray.first { $0.representedObject as? DepartmentID == id })
            }
            loadRecipients()
            let editor = NSScrollView()
            editor.borderType = .bezelBorder
            editor.documentView = body
            editor.hasVerticalScroller = true
            editor.autohidesScrollers = true
            editor.heightAnchor.constraint(equalToConstant: 94).isActive = true
            body.font = NSFont.systemFont(ofSize: ReadingType.bodySize)
            body.isRichText = false
            body.isVerticallyResizable = true
            body.autoresizingMask = [.width]
            body.textContainer?.widthTracksTextView = true
            body.textContainerInset = NSSize(width: 4, height: 4)
            body.setAccessibilityLabel("內容")
            body.delegate = self
            fields = [field("主題", name, issue: nameIssue), field("第一個部門", first), field("第二個部門", second),
                      field("先交給誰", recipient), field("內容", editor, issue: bodyIssue)]
        }
        save.setAccessibilityLabel(save.title)
        save.keyEquivalent = "\r"
        save.onPress = { [weak self] in self?.submitForm() }
        cancel.keyEquivalent = "\u{1B}"
        cancel.onPress = { [weak self] in self?.end() }
        for formField in [name, duty] { formField.delegate = self }
        for choice in [workspace, launch, first, second, recipient] {
            choice.target = self
            choice.action = #selector(choiceChanged(_:))
        }
        let buttons = DepartmentViews.row([DepartmentViews.spacer(), cancel, save])
        let form = DepartmentViews.column(fields + [buttons], spacing: Spacing.gutter)
        let surface = NSView()
        panel.contentView = surface
        DepartmentViews.pin(form, in: surface, inset: 16)
        panel.initialFirstResponder = name
        refresh()
        fit()
    }

    func present(in window: NSWindow) {
        window.beginSheet(panel) { [self] _ in panel.orderOut(nil) }
    }

    func controlTextDidChange(_ notification: Notification) {
        if notification.object as? NSTextField === name { editedName = true }
        refresh()
    }

    func textDidChange(_ notification: Notification) { refresh() }

    @objc private func choiceChanged(_ sender: NSPopUpButton) {
        if sender === workspace { loadWorkspace() }
        if sender === first || sender === second { loadRecipients() }
        refresh()
    }

    private func appendChoice(_ title: String, value: Any, to popup: NSPopUpButton) {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.representedObject = value
        popup.menu?.addItem(item)
        if popup.selectedItem == nil { popup.select(item) }
    }

    private var selectedWorkspace: WorkspaceChoice? {
        guard case .create(let choices) = mode, let id = workspace.selectedItem?.representedObject as? WorkspaceID else {
            return nil
        }
        return choices.first { $0.workspace.id == id }
    }

    private var chosenLaunch: LaunchChoice? { launch.selectedItem?.representedObject as? LaunchChoice }

    private var participants: (first: DepartmentID, second: DepartmentID)? {
        guard let a = first.selectedItem?.representedObject as? DepartmentID,
              let b = second.selectedItem?.representedObject as? DepartmentID, a != b else { return nil }
        return (a, b)
    }

    private func loadWorkspace() {
        guard let selectedWorkspace else { return }
        if !editedName { name.stringValue = selectedWorkspace.project }
        launch.removeAllItems()
        appendChoice("新分頁 claude", value: LaunchChoice.newTab(.claude), to: launch)
        appendChoice("新分頁 codex", value: LaunchChoice.newTab(.codex), to: launch)
        for pane in selectedWorkspace.panes {
            appendChoice("沿用 · \(pane.title)", value: LaunchChoice.pane(pane.id), to: launch)
        }
    }

    private func loadRecipients() {
        let previous = recipient.selectedItem?.representedObject as? DepartmentID
        recipient.removeAllItems()
        var inserted = Set<DepartmentID>()
        for item in [first.selectedItem, second.selectedItem].compactMap({ $0 }) {
            guard let id = item.representedObject as? DepartmentID, inserted.insert(id).inserted else { continue }
            appendChoice(item.title, value: id, to: recipient)
        }
        if let item = recipient.itemArray.first(where: { $0.representedObject as? DepartmentID == previous }) {
            recipient.select(item)
        }
    }

    private func field(_ title: String, _ input: NSView, issue: NSTextField? = nil) -> NSView {
        let caption = DepartmentViews.label(title, font: Typography.textEmphasized)
        input.setAccessibilityLabel(title)
        if let issue {
            issue.setAccessibilityLabel("\(title)問題")
            issue.isHidden = true
        }
        return DepartmentViews.column([caption, input] + [issue].compactMap { $0 }, spacing: 4)
    }

    private func check(_ issue: NSTextField, visible: Bool, _ validate: () throws -> Void) -> Bool {
        do {
            try validate()
            issue.isHidden = true
            return true
        } catch {
            issue.stringValue = error.localizedDescription
            issue.isHidden = !visible
            return false
        }
    }

    private func refresh() {
        let valid: Bool
        switch mode {
        case .create, .edit:
            let existing: DepartmentID? = if case .edit(let department) = mode { department.id } else { nil }
            let validName = check(nameIssue, visible: !name.stringValue.isEmpty) {
                _ = try center.validatedName(name.stringValue, excluding: existing)
            }
            let validDuty = check(dutyIssue, visible: !duty.stringValue.isEmpty) {
                _ = try DepartmentCenter.validatedDuty(duty.stringValue)
            }
            let validPane = check(launchIssue, visible: true) {
                if let selectedWorkspace, case .pane(let pane) = chosenLaunch {
                    try validatePane(pane, selectedWorkspace.workspace)
                }
            }
            valid = validName && validDuty && validPane && submission != nil
        case .conversation:
            let validTopic = check(nameIssue, visible: !name.stringValue.isEmpty) {
                _ = try DepartmentCenter.validatedTopic(name.stringValue)
            }
            let validBody = check(bodyIssue, visible: !body.string.isEmpty || participants == nil) {
                guard participants != nil else { throw DepartmentError.participantsMustDiffer }
                try DepartmentCenter.validateBody(body.string)
            }
            valid = validTopic && validBody && submission != nil
        }
        save.isEnabled = valid && !working
        fit()
    }

    private var submission: Submission? {
        switch mode {
        case .create:
            guard let choice = selectedWorkspace, let chosenLaunch else { return nil }
            var draft = DepartmentDraft(name: name.stringValue, duty: duty.stringValue, workspaceID: choice.workspace.id,
                                        agentType: .claude)
            switch chosenLaunch {
            case .newTab(let agent): draft.agentType = agent
            case .pane(let id): draft.paneID = id
            }
            return .create(draft)
        case .edit(let department):
            return .edit(department.id, name: name.stringValue, duty: duty.stringValue)
        case .conversation:
            guard let participants, let next = recipient.selectedItem?.representedObject as? DepartmentID,
                  next == participants.first || next == participants.second else { return nil }
            return .conversation(topic: name.stringValue, first: participants.first, second: participants.second,
                                 recipient: next, body: body.string)
        }
    }

    private func submitForm() {
        guard !working, save.isEnabled, let submission else { return }
        working = true
        save.isEnabled = false
        cancel.isEnabled = false
        for input in [name, duty, workspace, launch, first, second, recipient] as [NSControl] { input.isEnabled = false }
        body.isEditable = false
        Task { @MainActor in
            do {
                try await submit(submission)
                end()
            } catch {
                working = false
                cancel.isEnabled = true
                for input in [name, duty, workspace, launch, first, second, recipient] as [NSControl] { input.isEnabled = true }
                body.isEditable = true
                refresh()
                let issue = switch mode {
                case .create: launchIssue
                case .edit: nameIssue
                case .conversation: bodyIssue
                }
                issue.stringValue = error.localizedDescription
                issue.isHidden = false
                fit()
            }
        }
    }

    private func fit() {
        guard let surface = panel.contentView, let form = surface.subviews.first else { return }
        let size = NSSize(width: 460, height: ceil(form.fittingSize.height) + 32)
        if abs(surface.bounds.height - size.height) > 1 { panel.setContentSize(size) }
    }

    private func end() { panel.sheetParent?.endSheet(panel) }
}
