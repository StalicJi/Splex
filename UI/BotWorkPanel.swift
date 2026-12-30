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
    private var buttons: [Control: NSButton] = [:]
    private var updateTime: ((Date) -> Void)?
    private var timer: Timer?

    private enum Control: Hashable {
        case back, editChecks, work(BotWorkID), action(BotWork.Action), output(CheckOutput)
    }

    private struct CheckOutput: Hashable {
        let work: BotWorkID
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
        let turnStartedAt: Date?
        let dispatchedAt: Date?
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
                                taskState: work.flatMap { coordinator.taskState(for: $0.id) }, canEditChecks: canEditChecks,
                                turnStartedAt: work.flatMap { coordinator.turnStartedAt(for: $0, in: group) },
                                dispatchedAt: work.flatMap { coordinator.dispatchedAt(for: $0.id, in: group) })
        guard next != presentation else { return }
        let previousWork = presentation?.selected?.id
        presentation = next
        if selectionChanged { openedOutputs.removeAll() }
        render(resetScroll: selectionChanged, previousWork: previousWork)
    }

    var onSelect: ((BotWorkID?) -> Void)?

    override func cancelOperation(_ sender: Any?) {
        if selectedWork != nil { onSelect?(nil) }
        else { nextResponder?.doCommand(by: #selector(cancelOperation(_:))) }
    }

    private func render(resetScroll: Bool = false, previousWork: BotWorkID? = nil) {
        guard let presentation else { return }
        let clip = scroll.contentView
        let before = clip.bounds.origin
        let focusedControl = buttons.first { $0.value === window?.firstResponder }?.key
        buttons.removeAll()
        updateTime = nil
        column.arrangedSubviews.forEach { $0.removeFromSuperview() }
        if let work = presentation.selected { detail(work, presentation: presentation) }
        else { list(presentation) }
        layoutSubtreeIfNeeded()
        var rowToReveal: NSView?
        if let focusedControl {
            let firstWork = presentation.sections.compactMap(\.first).first?.id
            let listFallback = previousWork.flatMap { buttons[.work($0)] } ?? firstWork.flatMap { buttons[.work($0)] }
            let fallback = presentation.selected == nil ? listFallback : buttons[.back]
            if let button = buttons[focusedControl] ?? fallback, window?.makeFirstResponder(button) == true,
               presentation.selected == nil, resetScroll || buttons[focusedControl] == nil {
                rowToReveal = button.superview
            }
        }
        let bottom = max(0, (scroll.documentView?.bounds.height ?? 0) - clip.bounds.height)
        clip.scroll(to: NSPoint(x: 0, y: resetScroll ? 0 : min(before.y, bottom)))
        scroll.reflectScrolledClipView(clip)
        if let rowToReveal { rowToReveal.scrollToVisible(rowToReveal.bounds) }
        updateClock()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        updateClock()
    }

    override func viewDidHide() {
        super.viewDidHide()
        updateClock()
    }

    override func viewDidUnhide() {
        super.viewDidUnhide()
        updateClock()
    }

    override func layout() {
        super.layout()
        updateClock()
    }

    private func updateClock() {
        guard let updateTime, window != nil, !isHiddenOrHasHiddenAncestor, !visibleRect.isEmpty else {
            timer?.invalidate()
            timer = nil
            return
        }
        updateTime(Date())
        guard timer == nil else { return }
        let clock = Timer(timeInterval: 1, repeats: true) { [weak self] clock in
            guard let self else { clock.invalidate(); return }
            MainActor.assumeIsolated { self.updateClock() }
        }
        timer = clock
        RunLoop.main.add(clock, forMode: .common)
    }

    private func list(_ presentation: Presentation) {
        add(heading(presentation.group.name))
        let count = presentation.sections.reduce(0) { $0 + $1.count }
        add(reading("\(count) 件工作", subdued: true))
        for (section, works) in zip(BotWork.Section.allCases, presentation.sections) where !works.isEmpty {
            add(sectionHeading("\(section.title)（\(works.count)）"))
            for work in works {
                let button = button(work.brief.title, for: .work(work.id)) { [weak self] in self?.onSelect?(work.id) }
                button.alignment = .left
                button.lineBreakMode = .byTruncatingTail
                let marker = BotWorkTimeline.status(for: work)
                let ending = work.state == .finished ? "，\(marker.spokenName)" : ""
                button.setAccessibilityLabel("\(work.brief.title)，\(work.stateText)\(ending)")
                button.toolTip = work.stateText
                let row = BotUI.column([button, status(work)], spacing: Spacing.hairline)
                button.widthAnchor.constraint(equalTo: row.widthAnchor).isActive = true
                let line = NSStackView(views: [marker.badge(), row])
                line.alignment = .top
                line.spacing = Spacing.tight
                add(line)
            }
        }
    }

    private func detail(_ work: BotWork, presentation: Presentation) {
        let timeline = BotWorkTimeline(work, lead: presentation.lead ?? "負責人",
                                       developer: presentation.developer ?? "開發者",
                                       taskState: presentation.taskState, turnStartedAt: presentation.turnStartedAt,
                                       dispatchedAt: presentation.dispatchedAt)
        add(button("‹ 工作清單", for: .back) { [weak self] in self?.onSelect?(nil) })
        add(heading(work.brief.title))
        add(statusRow(timeline))
        let actions = BotWork.Action.displayOrder.filter(presentation.actions.contains).map { action in
            let title = action == .deletePlan ? "刪除" : action == .stop ? "停止" : action.menuAction.groupTitle
            return button(title, for: .action(action), accented: action == .openReview) { [weak self] in
                self?.onAction?(action, work.id)
            }
        }
        if !actions.isEmpty { add(BotWorkFlow(actions)) }
        section("交辦內容")
        let items = BotUI.column(work.brief.items.map { reading("• \($0)") }, spacing: Spacing.tight)
        for item in items.arrangedSubviews { item.widthAnchor.constraint(equalTo: items.widthAnchor).isActive = true }
        add(items)

        let edit = button("編輯檢查…", for: .editChecks) { [weak self] in self?.onEditChecks?() }
        edit.isEnabled = presentation.canEditChecks
        section("經過", action: edit)
        let events = BotWorkTimelineView(nodes: timeline.nodes) { round, step, output in
            showOutput(output, at: CheckOutput(work: work.id, round: round, step: step))
        }
        updateTime = events.updateTime
        add(events)

        section("差異")
        if let index = work.rounds.lastIndex(where: { $0.changes != nil }),
           let files = work.rounds[index].changes, !files.isEmpty {
            if index < work.rounds.count - 1 {
                add(reading("第 \(index + 1) 輪審查時的差異", subdued: true))
            }
            for file in files {
                let changes = if let added = file.insertions, let deleted = file.deletions {
                    "+\(added)  −\(deleted)"
                } else { "二進位檔" }
                add(reading("\(file.path)  \(changes)"))
            }
        } else {
            let activeDevelopment = work.state == .dispatching || work.state == .developing
            add(reading(activeDevelopment ? "開發完成後顯示" : "沒有差異紀錄。", subdued: true))
        }
    }

    private func showOutput(_ output: String, at id: CheckOutput) -> [NSView] {
        let open = openedOutputs.contains(id)
        let disclosure = button(open ? "收起輸出" : "展開輸出", for: .output(id)) { [weak self] in
            guard let self else { return }
            if open { openedOutputs.remove(id) } else { openedOutputs.insert(id) }
            render()
        }
        disclosure.setAccessibilityLabel("第 \(id.round) 輪第 \(id.step + 1) 項輸出")
        guard open else { return [disclosure] }
        let label = reading(output, subdued: true)
        label.font = Typography.data
        label.lineBreakMode = .byCharWrapping
        return [disclosure, label]
    }

    private func button(_ title: String, for control: Control, accented: Bool = false, action: @escaping () -> Void) -> NSButton {
        let button = BotUI.button(title, accented: accented, action: action)
        buttons[control] = button
        return button
    }

    private func section(_ title: String, action: NSButton? = nil) {
        if let previous = column.arrangedSubviews.last { column.setCustomSpacing(Spacing.section, after: previous) }
        let label = sectionHeading(title)
        if let action { add(BotWorkFlow([label, action], centersSingleRow: true)) }
        else { add(label) }
    }

    private func sectionHeading(_ title: String) -> NSTextField {
        let label = Typography.sectionHeader(title)
        let text = NSMutableAttributedString(attributedString: label.attributedStringValue)
        text.addAttribute(.foregroundColor, value: BotUI.workSecondaryColor, range: NSRange(location: 0, length: text.length))
        label.attributedStringValue = text
        return label
    }

    private func statusRow(_ timeline: BotWorkTimeline) -> NSView {
        let label = reading(timeline.statusText)
        label.setAccessibilityLabel("\(timeline.status.spokenName)，\(timeline.statusText)")
        let row = NSStackView(views: [timeline.status.badge(), label])
        row.alignment = .top
        row.spacing = Spacing.tight
        return row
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
        if subdued { label.textColor = BotUI.workSecondaryColor }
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
