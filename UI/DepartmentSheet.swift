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
            workspace.addItems(withTitles: workspaces.map(\.workspace.name))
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
            first.addItems(withTitles: departments.map(\.name))
            second.addItems(withTitles: departments.map(\.name))
            second.selectItem(at: 1)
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

    private func loadWorkspace() {
        guard case .create(let choices) = mode, choices.indices.contains(workspace.indexOfSelectedItem) else { return }
        let selected = choices[workspace.indexOfSelectedItem]
        if !editedName { name.stringValue = selected.project }
        launch.removeAllItems()
        launch.addItems(withTitles: ["新分頁 claude", "新分頁 codex"] + selected.panes.map { "沿用 · \($0.title)" })
    }

    private func loadRecipients() {
        recipient.removeAllItems()
        if let title = first.titleOfSelectedItem { recipient.addItem(withTitle: title) }
        if let title = second.titleOfSelectedItem, title != first.titleOfSelectedItem { recipient.addItem(withTitle: title) }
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
                if case .create(let choices) = mode, choices.indices.contains(workspace.indexOfSelectedItem) {
                    let selected = choices[workspace.indexOfSelectedItem]
                    if let pane = selectedPane(in: selected) { try validatePane(pane, selected.workspace) }
                }
            }
            valid = validName && validDuty && validPane && submission != nil
        case .conversation:
            let validTopic = check(nameIssue, visible: !name.stringValue.isEmpty) {
                _ = try DepartmentCenter.validatedTopic(name.stringValue)
            }
            let validBody = check(bodyIssue, visible: !body.string.isEmpty || first.indexOfSelectedItem == second.indexOfSelectedItem) {
                guard first.indexOfSelectedItem != second.indexOfSelectedItem else { throw DepartmentError.participantsMustDiffer }
                try DepartmentCenter.validateBody(body.string)
            }
            valid = validTopic && validBody && submission != nil
        }
        save.isEnabled = valid && !working
        fit()
    }

    private func selectedPane(in workspace: WorkspaceChoice) -> PaneID? {
        let index = launch.indexOfSelectedItem - 2
        return workspace.panes.indices.contains(index) ? workspace.panes[index].id : nil
    }

    private var submission: Submission? {
        switch mode {
        case .create(let choices):
            guard choices.indices.contains(workspace.indexOfSelectedItem), launch.indexOfSelectedItem >= 0 else { return nil }
            let choice = choices[workspace.indexOfSelectedItem]
            return .create(DepartmentDraft(name: name.stringValue, duty: duty.stringValue, workspaceID: choice.workspace.id,
                                           agentType: launch.indexOfSelectedItem == 1 ? .codex : .claude,
                                           paneID: selectedPane(in: choice)))
        case .edit(let department):
            return .edit(department.id, name: name.stringValue, duty: duty.stringValue)
        case .conversation(let departments):
            let a = first.indexOfSelectedItem
            let b = second.indexOfSelectedItem
            guard departments.indices.contains(a), departments.indices.contains(b), a != b else { return nil }
            return .conversation(topic: name.stringValue, first: departments[a].id, second: departments[b].id,
                                 recipient: departments[recipient.indexOfSelectedItem == 0 ? a : b].id, body: body.string)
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
