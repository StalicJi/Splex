import AppKit

@MainActor
final class BotWorkPanel: NSView {
    var onAction: ((BotWork.Action, BotWorkID) -> Void)?
    var onEditChecks: (() -> Void)?
    private let column = BotUI.column(spacing: Spacing.gutter)
    private(set) lazy var scroll = VerticalScrollView(content: column)
    private(set) var selectedWork: BotWorkID?
    private var presentation: Presentation?
    private var openedOutputs: Set<CheckOutput> = []
    private let coordinator: BotWorkCoordinator

    private struct CheckOutput: Hashable {
        let round: Int
        let step: Int
    }

    private struct Presentation: Equatable {
        let group: BotGroup
        let lead: String?
        let developer: String?
        let sections: [[BotWork]]
        let selected: BotWork?
        let actions: Set<BotWork.Action>
        let taskState: TaskState?
        let canEditChecks: Bool
    }

    init(coordinator: BotWorkCoordinator) {
        self.coordinator = coordinator
        super.init(frame: .zero)
        scroll.setAccessibilityLabel("小組工作")
        BotUI.embed(scroll, in: self)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func show(_ group: BotGroup, workID: BotWorkID? = nil, canEditChecks: Bool) {
        let members = coordinator.members(of: group)
        let sections = BotWork.Section.allCases.map { coordinator.works(in: group.id, section: $0) }
        let work = workID.flatMap(coordinator.work).flatMap { $0.groupID == group.id ? $0 : nil }
        let selectionChanged = presentation?.group.id != group.id || selectedWork != work?.id
        selectedWork = work?.id
        let actions = work.map { coordinator.actions(for: $0.id) } ?? []
        let next = Presentation(group: group, lead: members.lead?.name, developer: members.developer?.name,
                                sections: sections, selected: work, actions: actions,
                                taskState: work.flatMap { coordinator.taskState(for: $0.id) }, canEditChecks: canEditChecks)
        guard next != presentation else { return }
        presentation = next
        if selectionChanged { openedOutputs.removeAll() }
        render(resetScroll: selectionChanged)
    }

    var onSelect: ((BotWorkID?) -> Void)?

    override func cancelOperation(_ sender: Any?) {
        if selectedWork != nil { onSelect?(nil) }
        else { nextResponder?.doCommand(by: #selector(cancelOperation(_:))) }
    }

    private func render(resetScroll: Bool = false) {
        guard let presentation else { return }
        let clip = scroll.contentView
        let before = clip.bounds.origin
        let focusedLabel = (window?.firstResponder as? NSButton).flatMap { button in
            button.isDescendant(of: column) ? button.accessibilityLabel() ?? button.title : nil
        }
        column.arrangedSubviews.forEach { $0.removeFromSuperview() }
        if let work = presentation.selected { detail(work, presentation: presentation) }
        else { list(presentation) }
        layoutSubtreeIfNeeded()
        let bottom = max(0, (scroll.documentView?.bounds.height ?? 0) - clip.bounds.height)
        clip.scroll(to: NSPoint(x: 0, y: resetScroll ? 0 : min(before.y, bottom)))
        scroll.reflectScrolledClipView(clip)
        if let focusedLabel {
            let buttons = column.arrangedSubviews.flatMap { view in
                (view as? NSButton).map { [$0] } ?? view.subviews.compactMap { $0 as? NSButton }
            }
            let button = buttons.first { ($0.accessibilityLabel() ?? $0.title) == focusedLabel } ?? buttons.first
            if let button { window?.makeFirstResponder(button) }
        }
    }

    private func list(_ presentation: Presentation) {
        add(heading(presentation.group.name))
        let count = presentation.sections.reduce(0) { $0 + $1.count }
        add(BotUI.label("\(count) 件工作", subdued: true))
        for (section, works) in zip(BotWork.Section.allCases, presentation.sections) where !works.isEmpty {
            add(Typography.sectionHeader("\(section.title)（\(works.count)）"))
            for work in works {
                let button = BotUI.button(work.brief.title) { [weak self] in self?.onSelect?(work.id) }
                button.alignment = .left
                button.lineBreakMode = .byTruncatingTail
                button.setAccessibilityLabel("\(work.brief.title)，\(work.stateText)")
                button.toolTip = work.stateText
                let row = BotUI.column([button, status(work)], spacing: Spacing.hairline)
                button.widthAnchor.constraint(equalTo: row.widthAnchor).isActive = true
                add(row)
            }
        }
    }

    private func detail(_ work: BotWork, presentation: Presentation) {
        add(BotUI.button("‹ 工作清單") { [weak self] in self?.onSelect?(nil) })
        add(heading(work.brief.title))
        add(status(work))
        if let reason = work.reason { add(reading(reason, subdued: true)) }
        section("派工內容")
        let lead = presentation.lead ?? "負責人"
        let developer = presentation.developer ?? "開發者"
        add(reading("\(lead) → \(developer)"))
        if let base = work.base {
            add(reading("基底 \(base.branch) · \(base.commit.prefix(12))", subdued: true))
            if base.hasUncommittedChanges { add(reading("開工時的未提交修改未帶入。", subdued: true)) }
        } else {
            add(reading("派工時會記錄基底。", subdued: true))
        }
        for item in work.brief.items { add(reading("• \(item)")) }

        section("測試結果")
        let edit = BotUI.button("編輯檢查…") { [weak self] in self?.onEditChecks?() }
        edit.isEnabled = presentation.canEditChecks
        add(edit)
        if work.rounds.isEmpty { add(reading("尚未執行檢查。", subdued: true)) }
        for (index, round) in work.rounds.enumerated() {
            add(heading("第 \(index + 1) 輪"))
            showCheck(round, index: index, previous: index > 0 ? work.rounds[index - 1] : nil)
        }

        section("退回紀錄（\(work.rejectionCount) 次）")
        for (index, reason) in work.rounds.filter({ $0.verdict == .returnForChanges }).compactMap(\.reason).enumerated() {
            add(reading("第 \(index + 1) 次 · \(reason)"))
        }

        section("差異")
        if work.state == .dispatching || work.state == .developing {
            add(reading("開發完成後顯示", subdued: true))
        } else if let index = work.rounds.lastIndex(where: { $0.changes != nil }),
                  let files = work.rounds[index].changes, !files.isEmpty {
            if index < work.rounds.count - 1 {
                add(reading("第 \(index + 1) 輪審查時的差異", subdued: true))
            }
            for file in files {
                let changes = if let added = file.insertions, let deleted = file.deletions {
                    "+\(added)  −\(deleted)"
                } else { "二進位檔" }
                add(reading("\(file.path)\n\(changes)"))
            }
        } else {
            add(reading("沒有差異紀錄。", subdued: true))
        }

        if work.taskID != nil {
            let restriction: String? = switch presentation.taskState {
            case nil: "任務已不在，無法開啟審閱、前往終端機或繼續。"
            case .missing: "worktree 遺失，無法開啟審閱或繼續。"
            case .cleanupFailed: "任務清理未完成，無法開啟審閱或繼續。"
            case .working, .reviewing: nil
            }
            if let restriction { add(reading(restriction, subdued: true)) }
        }
        for action in BotWork.Action.displayOrder where presentation.actions.contains(action) {
            let title = action == .deletePlan ? "刪除" : action == .stop ? "停止" : action.menuAction.groupTitle
            add(BotUI.button(title) { [weak self] in self?.onAction?(action, work.id) })
        }
    }

    private func showCheck(_ round: BotWorkRound, index: Int, previous: BotWorkRound?) {
        guard let check = round.check else {
            add(reading("尚未執行檢查。", subdued: true))
            return
        }
        if round.developerReply == nil, previous?.check == check {
            add(reading("這一輪沿用上一輪的檢查結果。", subdued: true))
        }
        if round.checkWasStale == true || round.checkApplies == false {
            add(reading("內容已變更，以下檢查結果不適用於這份差異。", subdued: true))
        }
        add(reading(check.statusText))
        for (stepIndex, step) in (check.run?.steps ?? []).enumerated() {
            let result: String = switch step.state {
            case .pending, .skipped: "未執行"
            case .running: "執行中"
            case .passed: "通過"
            case .failed: "失敗"
            case .timedOut: "逾時"
            }
            let duration = step.duration.map { " · \(BotUI.duration($0))" } ?? ""
            add(reading("\(step.name) · \(result)\(duration)"))
            switch step.state {
            case .failed, .timedOut:
                guard !step.outputTail.isEmpty else { continue }
                showOutput(step.outputTail, at: CheckOutput(round: index, step: stepIndex))
            default: break
            }
        }
    }

    private func showOutput(_ output: String, at id: CheckOutput) {
        let open = openedOutputs.contains(id)
        let disclosure = BotUI.button(open ? "收起輸出" : "展開輸出") { [weak self] in
            guard let self else { return }
            if open { openedOutputs.remove(id) } else { openedOutputs.insert(id) }
            render()
        }
        disclosure.setAccessibilityLabel("第 \(id.round + 1) 輪第 \(id.step + 1) 項輸出")
        add(disclosure)
        if open {
            let label = reading(output, subdued: true)
            label.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
            label.lineBreakMode = .byCharWrapping
            add(label)
        }
    }

    private func section(_ title: String) {
        let rule = ChromeRuleView()
        rule.heightAnchor.constraint(equalToConstant: 1).isActive = true
        add(rule)
        add(Typography.sectionHeader(title))
    }

    private func status(_ work: BotWork) -> NSTextField {
        let label = reading(work.state.label, subdued: true)
        if work.section == .needsDecision {
            let tone: SessionStatus = work.state == .needsAttention ? .failed : .waiting
            label.textColor = NSColor(name: nil) { appearance in
                MainActor.assumeIsolated { StatusColors.color(for: tone, palette: nil, appearance: appearance) }
            }
        }
        return label
    }

    private func heading(_ title: String) -> NSTextField {
        let label = reading(title)
        label.font = Typography.textEmphasized
        return label
    }

    private func reading(_ text: String, subdued: Bool = false) -> NSTextField {
        let label = BotUI.label(text, subdued: subdued, wraps: true)
        label.isSelectable = true
        return label
    }

    private func add(_ view: NSView) {
        column.addArrangedSubview(view)
        if view is NSButton {
            view.widthAnchor.constraint(lessThanOrEqualTo: column.widthAnchor).isActive = true
        } else {
            view.widthAnchor.constraint(equalTo: column.widthAnchor).isActive = true
        }
    }
}
