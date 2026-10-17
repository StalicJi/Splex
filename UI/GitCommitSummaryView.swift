import AppKit

/// 審閱區頂部的 commit 摘要：標題、一行狀態列式的資訊（頭像、作者、email、時間、SHA、parent、refs）與內文。
///
/// 取代原本獨立的 Commit 分頁：資訊固定在變更檔案上方，不用切分頁。內文超過 `collapsedBodyLines` 行時先收合，
/// 可以展開看完整訊息。SHA 點一下複製完整 SHA；parent 是連結，點了交給 `onSelectParent`。
/// 有翻譯器時多一個「翻譯」按鈕，把標題與內文翻成系統語言，可以切回原文。
@MainActor
final class GitCommitSummaryView: NSObject {
    static let collapsedBodyLines = 6

    /// commit 訊息的標題與內文；原文與譯文各一份，一起切換。
    struct MessageText: Equatable {
        var subject: String
        var body: String
    }

    let view = NSStackView()
    var onSelectParent: ((String) -> Void)?
    /// 複製 SHA 寫入的剪貼簿；測試時換成獨立的剪貼簿，不影響使用者的系統剪貼簿。
    var pasteboard = NSPasteboard.general

    private let messageLabel = NSTextField(labelWithString: "")
    private let subjectLabel = NSTextField(labelWithString: "")
    private let metaRow = NSStackView()
    private let bodyLabel = NSTextField(wrappingLabelWithString: "")
    private lazy var bodyToggle = NSButton(title: "", target: self, action: #selector(toggleBody))
    private lazy var shaButton = NSButton(title: "", target: self, action: #selector(copySHA))
    private lazy var translateButton = NSButton(title: "翻譯", target: self, action: #selector(toggleTranslation))
    private let actionsRow = NSStackView()
    private let translationErrorLabel = NSTextField(wrappingLabelWithString: "")
    private let translator: GitTextTranslator?
    private var pendingTranslation: Task<Void, Never>?
    private var sha = ""
    private var original = MessageText(subject: "", body: "")
    private var translation: MessageText?
    private var isShowingTranslation = false
    private var isBodyExpanded = false

    private var displayed: MessageText {
        isShowingTranslation ? translation ?? original : original
    }

    private static let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return formatter
    }()

    /// `translator` 為 nil 時不顯示翻譯按鈕；預設在 macOS 15 以上用 Apple 的 Translation framework。
    init(translator: GitTextTranslator? = GitCommitSummaryView.makeDefaultTranslator()) {
        self.translator = translator
        super.init()
        view.orientation = .vertical
        view.alignment = .leading
        view.spacing = Spacing.small
        view.edgeInsets = NSEdgeInsets(
            top: Spacing.gutter + 2, left: Spacing.section, bottom: Spacing.gutter, right: Spacing.section)
        // 左右貼齊畫面時，hugging 要比視窗維持大小的 500 低，否則會把整個視窗縮成摘要的寬度。
        view.setHuggingPriority(.defaultLow, for: .horizontal)
        view.setAccessibilityElement(true)
        view.setAccessibilityRole(.group)
        view.setAccessibilityLabel("Commit 摘要")

        messageLabel.font = Typography.text
        messageLabel.textColor = .secondaryLabelColor

        subjectLabel.isSelectable = true
        subjectLabel.lineBreakMode = .byTruncatingTail
        subjectLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        metaRow.spacing = Spacing.small + 2
        metaRow.setHuggingPriority(.defaultLow, for: .horizontal)
        // NSStackView 預設的裁切阻力是 1000：審閱區變窄時會把整個視窗撐大，改成放不下就裁掉尾端。
        metaRow.setClippingResistancePriority(.defaultLow, for: .horizontal)

        bodyLabel.font = Typography.data
        bodyLabel.textColor = .secondaryLabelColor
        bodyLabel.isSelectable = true
        bodyLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        bodyToggle.isBordered = false
        // 外層直向 stack 會把列拉寬，按鈕要緊貼文字，否則標題會置中在一大塊空白裡。
        bodyToggle.setContentHuggingPriority(.required, for: .horizontal)
        bodyToggle.contentTintColor = .linkColor
        bodyToggle.font = Typography.text

        translateButton.isBordered = false
        translateButton.setContentHuggingPriority(.required, for: .horizontal)
        translateButton.contentTintColor = .linkColor
        translateButton.font = Typography.text
        translateButton.toolTip = "用系統的翻譯功能在本機翻成系統語言"
        actionsRow.spacing = Spacing.gutter
        translationErrorLabel.font = Typography.text
        translationErrorLabel.textColor = .secondaryLabelColor
        if let hostView = translator?.hostView {
            // 宿主 View 只是讓系統有地方顯示下載語言包的提示；1×1、不在 stack 排版裡。
            hostView.frame = NSRect(x: 0, y: 0, width: 1, height: 1)
            view.addSubview(hostView)
        }

        shaButton.isBordered = false
        shaButton.setContentHuggingPriority(.required, for: .horizontal)
        shaButton.imagePosition = .imageTrailing
        shaButton.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 10, weight: .regular)
        shaButton.contentTintColor = .secondaryLabelColor
        showMessage("")
    }

    /// 讀取中、沒有選取或錯誤時的說明文字。
    func showMessage(_ message: String) {
        pendingTranslation?.cancel()
        pendingTranslation = nil
        sha = ""
        messageLabel.stringValue = message
        setRows([messageLabel])
    }

    func show(_ detail: GitCommitDetail) {
        let commit = detail.commit
        sha = commit.sha
        reloadMetaRow(commit)

        let parts = detail.message.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false)
        let body = parts.count > 1 ? parts[1].trimmingCharacters(in: .whitespacesAndNewlines) : ""
        original = MessageText(subject: commit.subject, body: body)
        // 換 commit 時回到原文；翻到一半的結果回來也不套用。
        pendingTranslation?.cancel()
        pendingTranslation = nil
        translation = nil
        isShowingTranslation = false
        translationErrorLabel.stringValue = ""
        isBodyExpanded = false
        updateMessage()
        view.setAccessibilityLabel("Commit 摘要：\(commit.subject)")
    }

    /// 依目前顯示的原文或譯文重排標題、內文與動作列。
    private func updateMessage() {
        let text = displayed
        subjectLabel.attributedStringValue = gitSubjectTitle(text.subject, color: .labelColor)
        subjectLabel.toolTip = text.subject
        updateBody()
        let isLong = text.body.components(separatedBy: "\n").count > Self.collapsedBodyLines
        actionsRow.arrangedSubviews.forEach { $0.removeFromSuperview() }
        if translator != nil { actionsRow.addArrangedSubview(translateButton) }
        if isLong { actionsRow.addArrangedSubview(bodyToggle) }
        updateTranslateButton()

        var rows: [NSView] = [subjectLabel, metaRow]
        if !text.body.isEmpty { rows.append(bodyLabel) }
        if !actionsRow.arrangedSubviews.isEmpty { rows.append(actionsRow) }
        if !translationErrorLabel.stringValue.isEmpty { rows.append(translationErrorLabel) }
        setRows(rows)
    }

    private func setRows(_ rows: [NSView]) {
        view.arrangedSubviews.forEach { $0.removeFromSuperview() }
        for row in rows {
            view.addArrangedSubview(row)
            // 標題與內文撐滿寬度才會截斷或換行；資訊列依內容寬度，太長時 email 先被壓縮。
            if row === subjectLabel || row === bodyLabel || row === metaRow || row === translationErrorLabel {
                row.widthAnchor.constraint(lessThanOrEqualTo: view.widthAnchor, constant: -Spacing.section * 2).isActive = true
            }
        }
    }

    // MARK: - 資訊列

    /// 狀態列式的一行：區段之間用 12pt 高的細分隔線隔開，和底部狀態列同一個語法。
    private func reloadMetaRow(_ commit: GitCommit) {
        metaRow.arrangedSubviews.forEach { $0.removeFromSuperview() }
        let name = NSTextField(labelWithString: commit.authorName)
        name.font = Typography.text
        let email = NSTextField(labelWithString: commit.authorEmail)
        email.font = Typography.text
        email.textColor = .secondaryLabelColor
        email.isSelectable = true
        email.lineBreakMode = .byTruncatingTail
        email.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let date = Typography.dataLabel(Self.dateFormatter.string(from: commit.authorDate))

        shaButton.attributedTitle = NSAttributedString(string: String(commit.sha.prefix(12)), attributes: [
            .font: Typography.data, .foregroundColor: NSColor.labelColor,
        ])
        shaButton.image = NSImage(systemSymbolName: "doc.on.doc", accessibilityDescription: nil)
        shaButton.toolTip = "複製完整 SHA（\(commit.sha)）"
        shaButton.setAccessibilityLabel("複製完整 SHA")

        var views: [NSView] = [GitAvatarView(name: commit.authorName, diameter: 18), name, email,
                               GitInlineSeparator(), date, GitInlineSeparator(), shaButton]
        if !commit.parents.isEmpty {
            let caption = NSTextField(labelWithString: commit.parents.count > 1 ? "parents" : "parent")
            caption.font = Typography.text
            caption.textColor = .secondaryLabelColor
            views.append(caption)
            views += commit.parents.map(parentLink)
        }
        views += commit.decorations.map { GitBadgeView($0) as NSView }
        // 列被外層拉寬時，多出的空間由尾端的空白吸收，不會塞進中間的按鈕把複製圖示推遠。
        let spacer = NSView()
        spacer.setContentHuggingPriority(.init(1), for: .horizontal)
        for view in views + [spacer] { metaRow.addArrangedSubview(view) }
        metaRow.setCustomSpacing(Spacing.tight + 2, after: views[0])
        if let caption = views.first(where: { ($0 as? NSTextField)?.stringValue.hasPrefix("parent") == true }) {
            metaRow.setCustomSpacing(Spacing.tight, after: caption)
        }
    }

    private func parentLink(_ parent: String) -> NSView {
        let button = NSButton(title: String(parent.prefix(7)), target: self, action: #selector(openParent(_:)))
        button.isBordered = false
        button.attributedTitle = NSAttributedString(string: String(parent.prefix(7)), attributes: [
            .font: Typography.data, .foregroundColor: NSColor.linkColor,
        ])
        button.identifier = NSUserInterfaceItemIdentifier(parent)
        button.toolTip = "跳到 \(parent.prefix(7))"
        return button
    }

    @objc private func openParent(_ sender: NSButton) {
        guard let sha = sender.identifier?.rawValue else { return }
        onSelectParent?(sha)
    }

    /// 複製後圖示短暫換成勾勾，確認有複製到。
    @objc private func copySHA() {
        pasteboard.clearContents()
        pasteboard.setString(sha, forType: .string)
        shaButton.image = NSImage(systemSymbolName: "checkmark", accessibilityDescription: nil)
        let copied = sha
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
            guard let self, self.sha == copied else { return }
            self.shaButton.image = NSImage(systemSymbolName: "doc.on.doc", accessibilityDescription: nil)
        }
    }

    // MARK: - 內文

    @objc private func toggleBody() {
        isBodyExpanded.toggle()
        updateBody()
    }

    /// 收合時自己截取前幾行：換行 label 的 `maximumNumberOfLines` 在 stack 裡不會生效（實測 7 行全部顯示）。
    private func updateBody() {
        let body = displayed.body
        let lines = body.components(separatedBy: "\n")
        let isCollapsed = !isBodyExpanded && lines.count > Self.collapsedBodyLines
        bodyLabel.stringValue = isCollapsed
            ? lines.prefix(Self.collapsedBodyLines).joined(separator: "\n") + " …"
            : body
        bodyToggle.title = isBodyExpanded ? "收合訊息" : "顯示完整訊息"
    }

    // MARK: - 翻譯

    static func makeDefaultTranslator() -> GitTextTranslator? {
        if #available(macOS 15.0, *) { return AppleGitTextTranslator() }
        return nil
    }

    /// 第一次按下時翻譯，之後在原文與譯文之間切換，不重複翻譯。
    @objc private func toggleTranslation() {
        if translation != nil {
            isShowingTranslation.toggle()
            updateMessage()
            return
        }
        guard let translator, pendingTranslation == nil else { return }
        let source = original
        let sourceSHA = sha
        let segments = Self.translatableSegments(of: source)
        translationErrorLabel.stringValue = ""
        pendingTranslation = Task { [weak self] in
            let result: Result<[String], Error>
            do {
                result = .success(try await translator.translate(segments.map(\.text)))
            } catch {
                result = .failure(error)
            }
            // 換 commit 或取消後才回來的結果直接丟掉。
            guard let self, !Task.isCancelled, self.sha == sourceSHA else { return }
            switch result {
            case .success(let translated):
                self.translation = Self.merge(translated, into: segments, of: source)
                self.isShowingTranslation = true
            case .failure(let error):
                if !(error is CancellationError) {
                    self.translationErrorLabel.stringValue = "無法翻譯：\(error.localizedDescription)"
                }
            }
            self.pendingTranslation = nil
            self.updateMessage()
        }
        updateTranslateButton()
    }

    private func updateTranslateButton() {
        let isTranslating = pendingTranslation != nil
        translateButton.isEnabled = !isTranslating
        translateButton.title = isTranslating ? "翻譯中…" : isShowingTranslation ? "顯示原文" : "翻譯"
    }

    /// 要翻譯的一段：標題（`line` 為 nil）或內文的某一行。
    struct Segment: Equatable {
        let line: Int?
        let text: String
    }

    /// 標題加上內文的每一行分開翻譯，譯文才能照原本的行排回去；空行與 git trailer
    /// （`Co-Authored-By: 名字 <email>` 這類）不翻。
    static func translatableSegments(of text: MessageText) -> [Segment] {
        var segments = [Segment(line: nil, text: text.subject)]
        for (index, line) in text.body.components(separatedBy: "\n").enumerated() {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty, trimmed.range(of: #"^[A-Za-z-]+: .*<[^>]+>$"#, options: .regularExpression) == nil
            else { continue }
            segments.append(Segment(line: index, text: line))
        }
        return segments
    }

    static func merge(_ translated: [String], into segments: [Segment], of source: MessageText) -> MessageText {
        var result = source
        var lines = source.body.components(separatedBy: "\n")
        for (segment, text) in zip(segments, translated) {
            if let line = segment.line { lines[line] = text } else { result.subject = text }
        }
        result.body = lines.joined(separator: "\n")
        return result
    }
}
