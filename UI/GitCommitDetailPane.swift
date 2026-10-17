import AppKit

/// Commit 分頁：作者（頭像）、refs、SHA、parents、完整訊息，以及可以逐一展開 diff 的變更檔案清單。
///
/// 點檔名展開或收合該檔的 diff，嵌在檔名下方，高度依內容、最多 `maximumDiffHeight`；「Expand All」一次展開全部，
/// diff 依序一個一個載入，不會同時啟動大量 git 程序。parent 是連結，點了交給 `onSelectParent`。
@MainActor
final class GitCommitDetailPane: NSObject {
    static let maximumDiffHeight: CGFloat = 600

    var view: NSView { scrollView }
    var onSelectParent: ((String) -> Void)?
    /// 「在 Changes 開啟」：切到 Changes 分頁並選取該檔案。
    var onSelectChange: ((GitFileChange) -> Void)?

    private let scrollView = NSScrollView()
    private let stack = NSStackView()
    private let messageLabel = NSTextField(wrappingLabelWithString: "")
    private lazy var expandAllButton = NSButton(title: "Expand All", target: self, action: #selector(toggleAll))
    private var sections: [GitCommitFileSection] = []
    private var repository: GitRepository?

    private static let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .long
        formatter.timeStyle = .medium
        return formatter
    }()

    override init() {
        super.init()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = Spacing.gutter
        stack.edgeInsets = NSEdgeInsets(top: Spacing.gutter, left: Spacing.section, bottom: Spacing.section, right: Spacing.section)
        stack.translatesAutoresizingMaskIntoConstraints = false
        let document = FlippedView()
        document.translatesAutoresizingMaskIntoConstraints = false
        document.addSubview(stack)
        scrollView.documentView = document
        scrollView.hasVerticalScroller = true
        scrollView.borderType = .noBorder
        scrollView.drawsBackground = true
        scrollView.backgroundColor = .textBackgroundColor
        let clip = scrollView.contentView
        NSLayoutConstraint.activate([
            document.topAnchor.constraint(equalTo: clip.topAnchor),
            document.leadingAnchor.constraint(equalTo: clip.leadingAnchor),
            document.widthAnchor.constraint(equalTo: clip.widthAnchor),
            stack.topAnchor.constraint(equalTo: document.topAnchor),
            stack.leadingAnchor.constraint(equalTo: document.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: document.trailingAnchor),
            stack.bottomAnchor.constraint(equalTo: document.bottomAnchor),
        ])
        messageLabel.textColor = .secondaryLabelColor
        messageLabel.font = Typography.text
        expandAllButton.bezelStyle = .rounded
        expandAllButton.controlSize = .small
        scrollView.setAccessibilityLabel("Commit 詳情")
    }

    /// 讀取中、沒有選取或錯誤時的說明文字。
    func showMessage(_ message: String) {
        sections = []
        messageLabel.stringValue = message
        setRows([messageLabel])
    }

    func show(_ detail: GitCommitDetail, repository: GitRepository?) {
        self.repository = repository
        let commit = detail.commit
        sections = detail.changes.map { change in
            let section = GitCommitFileSection(change: change, commit: commit)
            section.onToggle = { [weak self] in self?.loadNextDiff() }
            section.onOpenInChanges = { [weak self] change in self?.onSelectChange?(change) }
            return section
        }
        updateExpandAllTitle()
        var rows: [NSView] = [authorRow(commit), fieldsGrid(commit), Self.separator(), messageView(detail), Self.separator()]
        rows.append(filesHeader(count: detail.changes.count))
        rows += sections.map(\.view)
        if detail.changes.isEmpty { rows.append(Self.secondaryLabel("沒有檔案變更。")) }
        setRows(rows)
        scrollView.contentView.scroll(to: .zero)
    }

    private func setRows(_ rows: [NSView]) {
        stack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        for row in rows {
            stack.addArrangedSubview(row)
            // 分隔線與檔案列撐滿寬度，其他依內容寬度靠左。
            if row is NSBox || sections.contains(where: { $0.view === row }) || row === filesHeaderRow {
                row.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -Spacing.section * 2).isActive = true
            }
        }
    }

    // MARK: - 展開與載入

    @objc private func toggleAll() {
        let expand = !sections.allSatisfy(\.isExpanded)
        sections.forEach { $0.setExpanded(expand) }
        updateExpandAllTitle()
        loadNextDiff()
    }

    /// 一次只載入一個檔案的 diff，載完再載下一個展開中、還沒載過的檔案。
    private func loadNextDiff() {
        updateExpandAllTitle()
        guard let repository, !sections.contains(where: \.isLoading),
              let next = sections.first(where: { $0.isExpanded && !$0.isLoaded })
        else { return }
        next.load(from: repository) { [weak self] in self?.loadNextDiff() }
    }

    private func updateExpandAllTitle() {
        expandAllButton.title = !sections.isEmpty && sections.allSatisfy(\.isExpanded) ? "Collapse All" : "Expand All"
        expandAllButton.isHidden = sections.isEmpty
    }

    // MARK: - 版面

    private var filesHeaderRow: NSView?

    /// 頭像加「AUTHOR」小標、姓名（粗體）與 email、時間。
    private func authorRow(_ commit: GitCommit) -> NSView {
        let caption = Self.caption("AUTHOR")
        let name = NSTextField(labelWithString: commit.authorName)
        name.font = NSFont.systemFont(ofSize: 14, weight: .semibold)
        let email = Self.secondaryLabel(commit.authorEmail)
        email.isSelectable = true
        let nameRow = NSStackView(views: [name, email])
        nameRow.spacing = Spacing.small
        nameRow.alignment = .firstBaseline
        let date = Self.secondaryLabel(Self.dateFormatter.string(from: commit.authorDate))
        let text = NSStackView(views: [caption, nameRow, date])
        text.orientation = .vertical
        text.alignment = .leading
        text.spacing = 2
        let row = NSStackView(views: [GitAvatarView(name: commit.authorName, diameter: 40), text])
        row.spacing = Spacing.gutter
        row.alignment = .centerY
        return row
    }

    /// REFS（Fork 風格標籤）、SHA（可選取）、PARENTS（連結）。
    private func fieldsGrid(_ commit: GitCommit) -> NSView {
        var rows: [[NSView]] = []
        if !commit.decorations.isEmpty {
            let badges = NSStackView(views: commit.decorations.map { GitBadgeView($0, tint: .controlAccentColor) })
            badges.spacing = Spacing.tight
            rows.append([Self.caption("REFS"), badges])
        }
        let sha = Typography.dataLabel(commit.sha, color: .labelColor)
        sha.isSelectable = true
        sha.lineBreakMode = .byClipping
        rows.append([Self.caption("SHA"), sha])
        if !commit.parents.isEmpty {
            let parents = NSStackView(views: commit.parents.map { parent in
                let button = NSButton(title: String(parent.prefix(7)), target: self, action: #selector(openParent(_:)))
                button.isBordered = false
                button.attributedTitle = NSAttributedString(string: String(parent.prefix(7)), attributes: [
                    .font: Typography.data, .foregroundColor: NSColor.linkColor,
                    .underlineStyle: NSUnderlineStyle.single.rawValue,
                ])
                button.identifier = NSUserInterfaceItemIdentifier(parent)
                button.toolTip = "跳到 \(parent.prefix(7))"
                return button
            })
            parents.spacing = Spacing.small
            rows.append([Self.caption("PARENTS"), parents])
        }
        let grid = NSGridView(views: rows)
        grid.rowSpacing = Spacing.tight + 2
        grid.columnSpacing = Spacing.gutter
        grid.column(at: 0).xPlacement = .trailing
        grid.rowAlignment = .firstBaseline
        // 標籤是自訂 View，沒有文字基線；REFS 那一列改成垂直置中，欄位名稱才會和標籤對齊。
        if !commit.decorations.isEmpty { grid.row(at: 0).rowAlignment = .none; grid.row(at: 0).yPlacement = .center }
        return grid
    }

    /// 標題（conventional commit 前綴粗體）加內文（等寬字，可以選取拷貝）。
    private func messageView(_ detail: GitCommitDetail) -> NSView {
        let parts = detail.message.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false)
        let title = NSTextField(labelWithAttributedString: gitSubjectTitle(detail.commit.subject, color: .labelColor))
        title.attributedStringValue = {
            let text = NSMutableAttributedString(attributedString: gitSubjectTitle(detail.commit.subject, color: .labelColor))
            text.enumerateAttribute(.font, in: NSRange(location: 0, length: text.length)) { value, range, _ in
                let isBold = (value as? NSFont)?.fontDescriptor.symbolicTraits.contains(.bold) ?? false
                text.addAttribute(.font, value: NSFont.systemFont(ofSize: 15, weight: isBold ? .bold : .medium), range: range)
            }
            return text
        }()
        title.isSelectable = true
        var views: [NSView] = [title]
        let body = parts.count > 1 ? parts[1].trimmingCharacters(in: .whitespacesAndNewlines) : ""
        if !body.isEmpty {
            let bodyLabel = NSTextField(wrappingLabelWithString: body)
            bodyLabel.font = GitStyle.code
            bodyLabel.isSelectable = true
            views.append(bodyLabel)
        }
        let message = NSStackView(views: views)
        message.orientation = .vertical
        message.alignment = .leading
        message.spacing = Spacing.small
        return message
    }

    private func filesHeader(count: Int) -> NSView {
        let title = Self.caption("變更檔案（\(count)）")
        let row = NSStackView(views: [title, NSView(), expandAllButton])
        row.setHuggingPriority(.defaultLow, for: .horizontal)
        filesHeaderRow = row
        return row
    }

    @objc private func openParent(_ sender: NSButton) {
        guard let sha = sender.identifier?.rawValue else { return }
        onSelectParent?(sha)
    }

    // MARK: - 小元件

    private static func caption(_ text: String) -> NSTextField {
        let label = NSTextField(labelWithString: text)
        label.font = NSFont.systemFont(ofSize: 10, weight: .medium)
        label.textColor = .secondaryLabelColor
        return label
    }

    private static func secondaryLabel(_ text: String) -> NSTextField {
        let label = NSTextField(labelWithString: text)
        label.font = Typography.text
        label.textColor = .secondaryLabelColor
        return label
    }

    /// 撐滿寬度的分隔線；hugging 要調低，否則會把整個畫面縮成它的固有寬度。
    private static func separator() -> NSBox {
        let box = NSBox()
        box.boxType = .separator
        box.setContentHuggingPriority(.defaultLow, for: .horizontal)
        return box
    }
}

/// Commit 分頁的一個變更檔案：可點擊的標頭（▸／▾、狀態、圖示、路徑、在 Changes 開啟）與展開時嵌入的 diff。
@MainActor
final class GitCommitFileSection: NSObject {
    let view = NSStackView()
    var onToggle: (() -> Void)?
    var onOpenInChanges: ((GitFileChange) -> Void)?

    private(set) var isExpanded = false
    private(set) var isLoaded = false
    private(set) var isLoading = false

    private let change: GitFileChange
    private let commit: GitCommit
    private let disclosure = NSImageView()
    private let diffView = GitDiffView()
    private lazy var diffHeight = diffView.heightAnchor.constraint(equalToConstant: 32)
    private let request = LatestRequest()

    init(change: GitFileChange, commit: GitCommit) {
        self.change = change
        self.commit = commit
        super.init()
        view.orientation = .vertical
        view.alignment = .leading
        view.spacing = Spacing.tight
        let header = makeHeader()
        view.addArrangedSubview(header)
        view.addArrangedSubview(diffView)
        header.widthAnchor.constraint(equalTo: view.widthAnchor).isActive = true
        diffView.widthAnchor.constraint(equalTo: view.widthAnchor).isActive = true
        diffHeight.isActive = true
        diffView.isHidden = true
        diffView.wantsLayer = true
        diffView.layer?.borderWidth = 1
        diffView.layer?.borderColor = NSColor.separatorColor.cgColor
        diffView.layer?.cornerRadius = 4
        diffView.layer?.masksToBounds = true
        diffView.onContentChange = { [weak self] in self?.updateDiffHeight() }
        updateDisclosure()
    }

    func setExpanded(_ expanded: Bool) {
        isExpanded = expanded
        diffView.isHidden = !expanded
        updateDisclosure()
    }

    func load(from repository: GitRepository, completion: @escaping () -> Void) {
        isLoading = true
        diffView.showMessage("讀取中…")
        let change = change
        let commit = commit
        request.start({ try await repository.diff(of: change, in: commit) }) { [weak self] result in
            guard let self else { return }
            self.isLoading = false
            self.isLoaded = true
            switch result {
            case .success(let diff): self.diffView.show(diff, path: change.path)
            case .failure(let error): self.diffView.showMessage(GitStyle.message(for: error))
            }
            completion()
        }
    }

    private func updateDiffHeight() {
        diffHeight.constant = min(diffView.contentHeight, GitCommitDetailPane.maximumDiffHeight)
    }

    private func updateDisclosure() {
        disclosure.image = NSImage(
            systemSymbolName: isExpanded ? "chevron.down" : "chevron.right", accessibilityDescription: nil)
        view.setAccessibilityLabel("\(change.path)，\(isExpanded ? "已展開" : "已收合")")
    }

    private func makeHeader() -> NSView {
        disclosure.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 10, weight: .semibold)
        disclosure.contentTintColor = .secondaryLabelColor
        let icon = NSImageView(image: gitFileIcon(forPath: change.path, isFolder: false) ?? NSImage())
        icon.contentTintColor = .secondaryLabelColor
        let path = NSTextField(labelWithString: change.oldPath.map { "\($0) → \(change.path)" } ?? change.path)
        path.font = Typography.text
        path.lineBreakMode = .byTruncatingMiddle
        path.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let open = NSButton(
            image: NSImage(systemSymbolName: "arrow.up.right.square", accessibilityDescription: "在 Changes 開啟")!,
            target: self, action: #selector(openInChanges))
        open.isBordered = false
        open.toolTip = "在 Changes 開啟"
        let header = ClickableStack(views: [disclosure, GitStatusBadge(change.status), icon, path, NSView(), open])
        header.spacing = Spacing.small
        header.setHuggingPriority(.defaultLow, for: .horizontal)
        header.onClick = { [weak self] in
            guard let self else { return }
            self.setExpanded(!self.isExpanded)
            self.onToggle?()
        }
        header.setAccessibilityRole(.button)
        header.setAccessibilityLabel(change.path)
        return header
    }

    @objc private func openInChanges() {
        onOpenInChanges?(change)
    }
}

/// 點擊整列就觸發的 stack（檔名列用）。
@MainActor
private final class ClickableStack: NSStackView {
    var onClick: (() -> Void)?

    override func mouseDown(with event: NSEvent) {
        onClick?()
    }

    override func accessibilityPerformPress() -> Bool {
        onClick?()
        return true
    }
}

/// 由上往下排版的捲動內容。
private final class FlippedView: NSView {
    override var isFlipped: Bool { true }
}
