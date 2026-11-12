import AppKit

/// GitLab 檢視送出的選單動作，沿 responder chain 找人處理（`MainWindowController` 實作）。
@MainActor
@objc protocol GitLabActions {
    func toggleGitLab(_ sender: Any?)
    func refreshGitLab(_ sender: Any?)
    func openGitLabItemInBrowser(_ sender: Any?)
    func copyGitLabLink(_ sender: Any?)
    func copyGitLabPrompt(_ sender: Any?)
}

/// 版面數值（spec 4.3）。
enum GitLabLayout {
    /// 和 Git 歷史的標題列同高。
    static let toolbarHeight: CGFloat = 36
    static let listDefaultWidth: CGFloat = 340
    static let listMinimumWidth: CGFloat = 260
    static let listMaximumWidth: CGFloat = 480
    static let detailMinimumWidth: CGFloat = 320
    /// 詳細內容的閱讀寬度上限；右欄更寬時內容靠左、右邊留白。
    static let detailContentMaximumWidth: CGFloat = 760
    static let splitAutosaveName = "SplexGitLabSplit"
}

/// GitLab「我的單」檢視：上方 36pt 工具列（樣式同 Git 歷史），下方清單與詳細內容左右分欄；
/// 第一次讀取、沒有單、讀取失敗時，分欄的位置換成置中的說明。
@MainActor
final class GitLabViewController: NSViewController, NSSplitViewDelegate {
    private static let privacySettingsURL = URL(
        string: "x-apple.systempreferences:com.apple.preference.security?Privacy_LocalNetwork")!
    private static let messageMaximumWidth: CGFloat = 420

    /// 畫面上送出選單動作的按鈕（走 responder chain）。「打開隱私權與安全性設定」與留言的「重試」只在畫面內處理。
    static let buttonActions: [Selector] = [
        #selector(GitLabActions.refreshGitLab(_:)),
        #selector(GitLabActions.toggleGitLab(_:)),
        #selector(GitLabActions.copyGitLabPrompt(_:)),
        #selector(GitLabActions.openGitLabItemInBrowser(_:)),
        #selector(GitLabActions.copyGitLabLink(_:)),
    ]

    /// 不同的置中說明；相同就不重建。
    private enum Message: Equatable {
        case loading
        case empty
        case failure(GitLabError)
    }

    var onClose: (() -> Void)?

    private let board: GitLabBoard
    private let pasteboard: NSPasteboard
    private let openURL: (URL) -> Void

    let toolbarView = NSView()
    let splitView = NSSplitView()
    let listView = GitLabListView()
    private(set) lazy var detailView = GitLabDetailView(openURL: openURL)
    private let messageView = NSView()
    private let titleLabel = Typography.sectionHeader("GITLAB")
    private let summaryLabel = NSTextField(labelWithString: "")
    private let failBadge = StatusBadge(style: .glyph)
    // target 為 nil：沿 responder chain 送到 `GitLabActions`；⌘R 由選單處理，按鈕不設快捷鍵。
    private let refreshButton = ContentHeaderButtons.refresh(
        target: nil, action: #selector(GitLabActions.refreshGitLab(_:)))
    // 關掉後回到的可能是終端機、審閱或 Git 歷史，所以 tooltip 寫「關閉」而不是「回到終端機」。
    private let closeButton = ContentHeaderButtons.close(
        label: "關閉", target: nil, action: #selector(GitLabActions.toggleGitLab(_:)))
    private var shownMessage: Message?

    init(board: GitLabBoard, pasteboard: NSPasteboard = .general,
         openURL: @escaping (URL) -> Void = { NSWorkspace.shared.open($0) }) {
        self.board = board
        self.pasteboard = pasteboard
        self.openURL = openURL
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("GitLabViewController 不支援從 Interface Builder 建立")
    }

    // MARK: - 建立畫面

    override func loadView() {
        let root = GitLabBackgroundView()
        view = root
        buildToolbar()
        buildBody(in: root)
        wireCallbacks()
        board.onChange = { [weak self] in self?.render() }
        render()
    }

    private func buildToolbar() {
        titleLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        summaryLabel.lineBreakMode = .byTruncatingTail
        summaryLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        failBadge.status = .failed
        failBadge.isHidden = true
        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow - 1, for: .horizontal)
        for button in [refreshButton, closeButton] {
            button.setContentCompressionResistancePriority(.required, for: .horizontal)
        }
        let stack = NSStackView(views: [titleLabel, failBadge, summaryLabel, spacer, refreshButton, closeButton])
        // 間距照 Git 歷史的標題列：按鈕之間 12pt，標題與摘要之間 8pt。
        stack.spacing = Spacing.gutter
        stack.setCustomSpacing(Spacing.small, after: titleLabel)
        stack.setCustomSpacing(Spacing.tight, after: failBadge)
        stack.translatesAutoresizingMaskIntoConstraints = false
        toolbarView.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: toolbarView.leadingAnchor, constant: Spacing.gutter),
            stack.trailingAnchor.constraint(equalTo: toolbarView.trailingAnchor, constant: -Spacing.gutter),
            stack.centerYAnchor.constraint(equalTo: toolbarView.centerYAnchor),
        ])
    }

    private func buildBody(in root: NSView) {
        let separator = NSBox()
        separator.boxType = .separator
        let body = NSView()
        splitView.isVertical = true
        splitView.dividerStyle = .thin
        splitView.delegate = self
        // 分欄還沒排版前先給非零的寬度，內部的 Auto Layout 才不會在寬度 0 時互相衝突。
        listView.frame = NSRect(x: 0, y: 0, width: GitLabLayout.listDefaultWidth, height: 400)
        detailView.frame = NSRect(x: 0, y: 0, width: GitLabLayout.detailMinimumWidth, height: 400)
        splitView.addSubview(listView)
        splitView.addSubview(detailView)
        // 子 View 都加好之後才設定 autosaveName，系統才有東西可以還原寬度。
        splitView.autosaveName = GitLabLayout.splitAutosaveName
        messageView.isHidden = true

        for subview in [toolbarView, separator, body] as [NSView] {
            subview.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(subview)
        }
        for subview in [splitView, messageView] {
            subview.translatesAutoresizingMaskIntoConstraints = false
            body.addSubview(subview)
            NSLayoutConstraint.activate([
                subview.leadingAnchor.constraint(equalTo: body.leadingAnchor),
                subview.trailingAnchor.constraint(equalTo: body.trailingAnchor),
                subview.topAnchor.constraint(equalTo: body.topAnchor),
                subview.bottomAnchor.constraint(equalTo: body.bottomAnchor),
            ])
        }
        NSLayoutConstraint.activate([
            toolbarView.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            toolbarView.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            toolbarView.topAnchor.constraint(equalTo: root.topAnchor),
            toolbarView.heightAnchor.constraint(equalToConstant: GitLabLayout.toolbarHeight),
            separator.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            separator.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            separator.topAnchor.constraint(equalTo: toolbarView.bottomAnchor),
            body.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            body.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            body.topAnchor.constraint(equalTo: separator.bottomAnchor),
            body.bottomAnchor.constraint(equalTo: root.bottomAnchor),
        ])
    }

    private func wireCallbacks() {
        listView.onSelect = { [weak self] id in self?.board.select(id, byUser: true) }
        listView.onCopyLink = { [weak self] in self?.copySelectedLink() }
        listView.onClose = { [weak self] in self?.onClose?() }
        detailView.onRetryNotes = { [weak self] in self?.board.retryNotes() }
    }

    override func viewWillAppear() {
        super.viewWillAppear()
        // 加進視窗時重畫一次；重新打開清單的相對時間，靠打開時的重新整理觸發 render。
        render()
    }

    override func cancelOperation(_ sender: Any?) {
        onClose?()
    }

    // MARK: - 對外動作

    func focusList() {
        view.window?.makeFirstResponder(listView.table)
    }

    func refresh() {
        board.refresh()
    }

    func openSelectedInBrowser() {
        guard let url = board.selectedItem.flatMap({ URL(string: $0.webURL) }) else { return }
        openURL(url)
    }

    func copySelectedLink() {
        guard let item = board.selectedItem else { return }
        copy(item.webURL, kind: .link)
    }

    func copySelectedPrompt() {
        guard let item = board.selectedItem else { return }
        copy(GitLabPrompt.text(for: item), kind: .prompt)
    }

    private func copy(_ text: String, kind: GitLabDetailView.CopyKind) {
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
        detailView.showCopied(kind)
    }

    @objc private func openPrivacySettings(_ sender: Any?) {
        openURL(Self.privacySettingsURL)
    }

    // MARK: - 依 board 狀態更新畫面

    private func render() {
        refreshButton.isEnabled = !board.isLoading
        switch board.state {
        case .idle, .loading(previous: nil):
            showMessage(.loading)
            setSummary("讀取中…")
        case .loading(previous: let snapshot?):
            showContent(of: snapshot)
            setSummary("讀取中…")
        case .loaded(let snapshot):
            if snapshot.items.isEmpty {
                showMessage(.empty)
            } else {
                showContent(of: snapshot)
            }
            setSummary(GitLabDisplayText.summary(of: board.visibleSections, fetchedAt: snapshot.fetchedAt))
        case .failed(let error, previous: nil):
            showMessage(.failure(error))
            setSummary("讀取失敗")
        case .failed(let error, previous: let snapshot?):
            showContent(of: snapshot)
            setFailureSummary(error, fetchedAt: snapshot.fetchedAt)
        }
    }

    private func showContent(of snapshot: GitLabBoard.Snapshot) {
        splitView.isHidden = false
        messageView.isHidden = true
        shownMessage = nil
        let now = Date()
        listView.apply(sections: board.visibleSections, isTruncated: snapshot.isTruncated,
                       selectedID: board.selectedID, isFresh: { [board] in board.isFresh($0) }, now: now)
        let item = board.selectedItem
        detailView.show(item: item, me: board.me, notes: item.flatMap { board.notesState(for: $0.id) },
                        baseURL: board.webBaseURL, now: now)
    }

    private func showMessage(_ message: Message) {
        splitView.isHidden = true
        messageView.isHidden = false
        guard message != shownMessage else { return }
        shownMessage = message
        for subview in messageView.subviews { subview.removeFromSuperview() }
        let content = makeMessageContent(message)
        content.translatesAutoresizingMaskIntoConstraints = false
        messageView.addSubview(content)
        NSLayoutConstraint.activate([
            content.centerXAnchor.constraint(equalTo: messageView.centerXAnchor),
            content.centerYAnchor.constraint(equalTo: messageView.centerYAnchor),
            content.widthAnchor.constraint(lessThanOrEqualToConstant: Self.messageMaximumWidth),
            content.leadingAnchor.constraint(greaterThanOrEqualTo: messageView.leadingAnchor, constant: Spacing.gutter),
        ])
    }

    private func makeMessageContent(_ message: Message) -> NSView {
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = Spacing.small
        switch message {
        case .loading:
            stack.addArrangedSubview(Self.centeredLabel("讀取中…", color: .secondaryLabelColor))
        case .empty:
            stack.addArrangedSubview(Self.centeredLabel("沒有指派給你或你開的單。", color: .secondaryLabelColor))
        case .failure(let error):
            stack.addArrangedSubview(Self.centeredLabel(error.message, color: .labelColor))
            if let hint = error.tokenHint {
                let command = Self.centeredLabel(hint.command, color: .labelColor)
                command.font = Typography.data
                stack.addArrangedSubview(command)
                if let note = hint.note {
                    stack.addArrangedSubview(Self.centeredLabel(note, color: .secondaryLabelColor))
                }
            }
            let refresh = NSButton(title: "重新整理", target: nil, action: #selector(GitLabActions.refreshGitLab(_:)))
            refresh.bezelStyle = .rounded
            refresh.font = Typography.text
            var actions: [NSView] = [refresh]
            if error.offersPrivacySettings {
                let privacy = NSButton(title: "打開隱私權與安全性設定", target: self, action: #selector(openPrivacySettings(_:)))
                privacy.bezelStyle = .rounded
                privacy.font = Typography.text
                actions.append(privacy)
                actions.append(Self.centeredLabel("› 區域網路", color: .secondaryLabelColor))
            }
            let row = NSStackView(views: actions)
            row.spacing = Spacing.small
            stack.setCustomSpacing(Spacing.section, after: stack.arrangedSubviews.last ?? refresh)
            stack.addArrangedSubview(row)
        }
        return stack
    }

    private static func centeredLabel(_ text: String, color: NSColor) -> NSTextField {
        let label = NSTextField(wrappingLabelWithString: text)
        label.font = Typography.text
        label.textColor = color
        label.alignment = .center
        label.isSelectable = true
        label.preferredMaxLayoutWidth = messageMaximumWidth
        return label
    }

    // MARK: - 工具列摘要

    private func setSummary(_ text: String) {
        failBadge.isHidden = true
        summaryLabel.toolTip = nil
        summaryLabel.attributedStringValue = Self.summaryText(text)
    }

    private func setFailureSummary(_ error: GitLabError, fetchedAt: Date) {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm"
        let reason = Self.shortReason(of: error)
        failBadge.status = .failed
        failBadge.isHidden = false
        summaryLabel.toolTip = error.message
        summaryLabel.attributedStringValue = Self.summaryText("更新失敗：\(reason)（顯示 \(formatter.string(from: fetchedAt)) 的資料）")
    }

    /// 完整說明太長，工具列只放第一句，並拿掉括號裡的補充（主機名稱、HTTP 狀態碼）；完整說明放在 tooltip。
    private static func shortReason(of error: GitLabError) -> String {
        let firstSentence = error.message.components(separatedBy: "。").first ?? error.message
        return firstSentence.components(separatedBy: "（").first ?? firstSentence
    }

    /// 張數與時間（數字、冒號、斜線）用 Data 字型，說明文字用 Text；整段都是次要色。
    private static func summaryText(_ text: String) -> NSAttributedString {
        let result = NSMutableAttributedString(string: text, attributes: [
            .font: Typography.text, .foregroundColor: NSColor.secondaryLabelColor,
        ])
        let dataCharacters = CharacterSet(charactersIn: "0123456789:/")
        var runStart: String.Index?
        func closeRun(at end: String.Index) {
            guard let start = runStart else { return }
            result.addAttribute(.font, value: Typography.data, range: NSRange(start..<end, in: text))
            runStart = nil
        }
        for index in text.indices {
            let isData = text[index].unicodeScalars.allSatisfy { dataCharacters.contains($0) }
            if isData, runStart == nil { runStart = index }
            if !isData { closeRun(at: index) }
        }
        closeRun(at: text.endIndex)
        return result
    }

    // MARK: - NSSplitViewDelegate

    func splitView(_ splitView: NSSplitView, constrainMinCoordinate proposedMinimumPosition: CGFloat,
                   ofSubviewAt dividerIndex: Int) -> CGFloat {
        max(proposedMinimumPosition, GitLabLayout.listMinimumWidth)
    }

    func splitView(_ splitView: NSSplitView, constrainMaxCoordinate proposedMaximumPosition: CGFloat,
                   ofSubviewAt dividerIndex: Int) -> CGFloat {
        let leavingDetailMinimum = splitView.bounds.width - splitView.dividerThickness - GitLabLayout.detailMinimumWidth
        return min(proposedMaximumPosition, GitLabLayout.listMaximumWidth, leavingDetailMinimum)
    }

    func splitView(_ splitView: NSSplitView, canCollapseSubview subview: NSView) -> Bool { false }

    /// 視窗大小改變時清單欄保持原寬（第一次排版用預設寬），多出來或不足的給詳細內容。
    func splitView(_ splitView: NSSplitView, resizeSubviewsWithOldSize oldSize: NSSize) {
        guard splitView.subviews.count == 2 else { return }
        let list = splitView.subviews[0]
        let detail = splitView.subviews[1]
        let total = splitView.bounds.width
        let divider = splitView.dividerThickness
        let wanted = list.frame.width > 0 ? list.frame.width : GitLabLayout.listDefaultWidth
        let widest = max(min(GitLabLayout.listMaximumWidth, total - divider - GitLabLayout.detailMinimumWidth),
                         GitLabLayout.listMinimumWidth)
        let listWidth = min(max(wanted, GitLabLayout.listMinimumWidth), widest)
        let height = splitView.bounds.height
        list.frame = NSRect(x: 0, y: 0, width: listWidth, height: height)
        detail.frame = NSRect(x: listWidth + divider, y: 0, width: max(total - listWidth - divider, 0), height: height)
    }
}

/// 背景是 `windowBackgroundColor`，不用卡片包住。
@MainActor
private final class GitLabBackgroundView: NSView {
    override var wantsUpdateLayer: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("GitLabBackgroundView 不支援從 Interface Builder 建立")
    }

    override func updateLayer() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
        }
    }
}
