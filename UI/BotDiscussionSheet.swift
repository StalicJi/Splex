import AppKit

@MainActor
final class BotDiscussionSheet: BotSheet, NSTextFieldDelegate {
    let name = NSTextField(string: "")
    let host = NSPopUpButton()
    let disclosure = BotUI.label("", subdued: true, wraps: true)
    let localDisclosure = BotUI.label("討論存在這台電腦上，這台電腦的任何 Codex 都可能讀到。", subdued: true, wraps: true)
    private let candidates = BotUI.column()
    private let center: BotCenter
    private let discussion: BotDiscussionCoordinator
    private let project: (ProjectID) -> ProjectModel?
    private var chosen: [BotID] = []
    private var boxes: [BotID: NSButton] = [:]
    private var rows: [Candidate] = []
    private var creationProblem: String?
    private var submissionError: String?
    private(set) var savedGroup: BotDiscussion?

    private struct Candidate: Equatable {
        let id: BotID
        let name: String
        let agent: TaskAgent
        let projectName: String
        let problem: String?
    }

    init(center: BotCenter, discussion: BotDiscussionCoordinator, project: @escaping (ProjectID) -> ProjectModel?) {
        self.center = center
        self.discussion = discussion
        self.project = project
        super.init(title: "新增討論小組", height: 520)
        name.delegate = self
        name.setAccessibilityLabel("名字")
        host.setAccessibilityLabel("主持人")
        host.target = self
        host.action = #selector(hostChanged)
        save.title = "新增"
        let memberList = VerticalScrollView(content: candidates)
        memberList.hasVerticalScroller = true
        memberList.heightAnchor.constraint(equalToConstant: 196).isActive = true
        let hint = BotUI.label("專案沒有 Git 也可以。GitHub、GitLab 或只在這台電腦的資料夾都能加入。",
                               subdued: true, wraps: true)
        configure(fields: [field("名字", name), hint, memberList, field("主持人", host), disclosure, localDisclosure],
                  fitsContent: true)
        refreshCandidates()
    }

    private func field(_ title: String, _ input: NSView) -> NSStackView {
        let label = BotUI.label(title)
        label.widthAnchor.constraint(equalToConstant: 56).isActive = true
        let row = NSStackView(views: [label, input])
        row.alignment = .centerY
        input.trailingAnchor.constraint(equalTo: row.trailingAnchor).isActive = true
        return row
    }

    func refreshCandidates() {
        let next = center.bots.map { bot in
            Candidate(id: bot.id, name: bot.name, agent: bot.agent,
                      projectName: project(bot.projectID)?.name ?? "找不到專案",
                      problem: discussion.ineligibility(bot))
        }
        let nextCreationProblem = discussion.creationProblem
        let candidatesChanged = rows != next || host.numberOfItems == 0
        guard candidatesChanged || creationProblem != nextCreationProblem else { return }
        creationProblem = nextCreationProblem
        guard candidatesChanged else {
            validate()
            return
        }

        rows = next
        let ids = Set(next.map(\.id))
        chosen.removeAll { !ids.contains($0) }
        candidates.arrangedSubviews.forEach { $0.removeFromSuperview() }
        boxes.removeAll()
        for row in next {
            let box = NSButton(checkboxWithTitle: row.name, target: self, action: #selector(changeMember(_:)))
            box.setAccessibilityLabel("加入 \(row.name)")
            box.isEnabled = row.problem == nil || chosen.contains(row.id)
            box.state = chosen.contains(row.id) ? .on : .off
            let detail = [row.agent.botDisplayName, row.projectName, row.problem].compactMap { $0 }.joined(separator: " · ")
            box.setAccessibilityHelp(detail)
            let label = BotUI.label(detail, subdued: true, wraps: true)
            let line = BotUI.column([box, label], spacing: 2)
            candidates.addArrangedSubview(line)
            line.widthAnchor.constraint(equalTo: candidates.widthAnchor).isActive = true
            label.widthAnchor.constraint(equalTo: line.widthAnchor).isActive = true
            boxes[row.id] = box
        }
        updateSelection()
    }

    @objc private func changeMember(_ sender: NSButton) {
        guard let id = boxes.first(where: { $0.value === sender })?.key else { return }
        submissionError = nil
        if sender.state == .on { chosen.append(id) }
        else {
            chosen.removeAll { $0 == id }
            sender.isEnabled = rows.first { $0.id == id }?.problem == nil
        }
        updateSelection()
    }

    private func updateSelection() {
        let previous = host.selectedItem?.representedObject as? BotID
        host.removeAllItems()
        for id in chosen {
            guard let row = rows.first(where: { $0.id == id }) else { continue }
            host.addItem(withTitle: row.name)
            host.lastItem?.representedObject = id
        }
        host.isEnabled = !chosen.isEmpty
        if chosen.isEmpty { host.addItem(withTitle: "先勾選成員") }
        else if let previous, let item = host.itemArray.first(where: { $0.representedObject as? BotID == previous }) {
            host.select(item)
        }
        let agents = Set(rows.filter { chosen.contains($0.id) }.map(\.agent))
        let vendors = [(TaskAgent.claude, "Anthropic"), (.codex, "OpenAI")].filter { agents.contains($0.0) }.map(\.1)
        let destinations = vendors.isEmpty ? "勾選成員所使用的 AI 廠商" : vendors.joined(separator: "、")
        disclosure.stringValue = "Splex 會把對話、成員的記憶和讀到的檔案內容送到\(destinations)，其他成員也看得到。"
        validate()
    }

    func controlTextDidChange(_ notification: Notification) { formDidChange() }

    @objc private func hostChanged() { formDidChange() }

    private func formDidChange() {
        submissionError = nil
        validate()
    }

    private func validate() {
        let invalidMember = rows.first { chosen.contains($0.id) && $0.problem != nil }
        let reason = creationProblem
            ?? invalidMember.flatMap { member in member.problem.map { "\(member.name) · \($0)" } }
            ?? (chosen.count < 2 ? "請至少勾選兩位成員。" : chosen.count > 6 ? "最多可以勾選六位成員。" : nil)
            ?? (name.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "請輸入小組名字。" : nil)
        save.isEnabled = reason == nil
        showError([reason, submissionError == reason ? nil : submissionError].compactMap { $0 }.joined(separator: "\n"))
    }

    override func saveSheet() {
        submissionError = nil
        do {
            savedGroup = try discussion.create(name: name.stringValue, members: chosen,
                                               hostID: host.selectedItem?.representedObject as? BotID)
            finishSave()
        } catch {
            submissionError = error.localizedDescription
            validate()
        }
    }
}
