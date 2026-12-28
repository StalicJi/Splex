import AppKit

/// 顯示唯讀檔案內容。檔案換名後以路徑重新查詢，沒有開著的描述子需要保留。
@MainActor
final class FilePaneView: NSView, NSTextViewDelegate {
    let header = FilePaneHeaderView()
    let scroll = NSScrollView()
    let text = FilePaneTextView(frame: .zero)
    let gutter = FilePaneGutter()
    private let notice = NSTextField(labelWithString: "")
    private let openButton = NSButton(title: "用預設 App 開啟", target: nil, action: nil)
    private let noteArea = NSView()
    private var state: FilePaneState?
    private var tabID: TabID?
    private var active = false
    private var contents = FilePaneContents()
    private var observing: Task<Void, Never>?
    private var rendering: Task<Void, Never>?
    private var renderRequest: UUID?
    private var rendered: RenderInput?
    private var requested: RenderInput?
    private static let viewportLayoutThreshold = 64 * 1024

    var onActivate: (() -> Void)?
    var onFollowLink: ((URL) -> Void)?
    var onSnapshot: ((FilePaneSnapshot, TabID, String) -> Void)?
    var openExternally: (() -> Void)?
    var reader = FilePaneReader()

    var background: NSColor { MainWindowSurface.windowPanel }
    override var isFlipped: Bool { true }

    private struct RenderInput: Equatable, Sendable {
        let path: String
        let text: String
        let mode: FilePaneState.Mode
    }

    private enum Prepared: Sendable {
        case preview(GitLabMarkdown.Prepared)
        case source(FilePaneSourceLayout)
    }

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        clipsToBounds = true
        applyAppearance()

        text.isEditable = false
        text.isSelectable = true
        text.isRichText = true
        text.importsGraphics = false
        text.drawsBackground = false
        text.isHorizontallyResizable = false
        text.isVerticallyResizable = true
        text.autoresizingMask = [.width]
        text.maxSize = CGSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        text.textContainer?.containerSize = CGSize(width: 0, height: CGFloat.greatestFiniteMagnitude)
        text.textContainer?.widthTracksTextView = false
        text.textContainer?.lineFragmentPadding = 0
        text.textContainerInset = NSSize(width: Spacing.gutter, height: Spacing.gutter)
        text.usesFindBar = true
        text.isIncrementalSearchingEnabled = true
        text.delegate = self
        text.onActivate = { [weak self] in self?.onActivate?() }
        text.setAccessibilityLabel("檔案內容")

        scroll.documentView = text
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.clipsToBounds = true
        scroll.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(
            self, selector: #selector(scrollBoundsDidChange), name: NSView.boundsDidChangeNotification,
            object: scroll.contentView)

        notice.font = Typography.text
        notice.textColor = .secondaryLabelColor
        notice.lineBreakMode = .byTruncatingTail
        noteArea.addSubview(notice)
        openButton.font = Typography.text
        openButton.bezelStyle = .rounded
        openButton.target = self
        openButton.action = #selector(openFileExternally)
        noteArea.addSubview(openButton)
        addSubview(scroll)
        addSubview(gutter)
        addSubview(noteArea)
        addSubview(header)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("不支援從 Interface Builder 建立") }

    deinit {
        observing?.cancel()
        rendering?.cancel()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyAppearance()
    }

    override func mouseDown(with event: NSEvent) {
        onActivate?()
        window?.makeFirstResponder(text)
    }

    private func applyAppearance() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = background.cgColor
        }
    }

    func configure(
        _ state: FilePaneState, tabID: TabID, focused: Bool, contents: FilePaneContents, visible: Bool
    ) {
        let changedFile = self.tabID != tabID || self.state?.path != state.path
        if changedFile {
            stop()
            requested = nil
            rendered = nil
            text.string = ""
            scroll.contentView.scroll(to: .zero)
            scroll.isFindBarVisible = false
        }
        self.tabID = tabID
        self.state = state
        self.contents = contents
        active = focused
        if visible {
            updateContents()
            start()
        } else {
            stop()
        }
    }

    func stop() {
        observing?.cancel()
        observing = nil
        rendering?.cancel()
        rendering = nil
        renderRequest = nil
        requested = nil
    }

    private func start() {
        guard observing == nil, let state, let tabID else { return }
        let path = state.path
        let url = state.url
        observing = Task { [weak self, reader] in
            var latest = self?.contents.latest
            while !Task.isCancelled {
                let snapshot = await reader.read(url, latest)
                guard !Task.isCancelled, self != nil else { return }
                if let snapshot {
                    latest = snapshot
                    self?.receive(snapshot, tabID: tabID, path: path)
                }
                do {
                    try await Task.sleep(for: .milliseconds(400))
                } catch {
                    return
                }
            }
        }
    }

    private func receive(_ snapshot: FilePaneSnapshot, tabID: TabID, path: String) {
        contents.update(with: snapshot)
        onSnapshot?(snapshot, tabID, path)
        updateContents()
    }

    override func layout() {
        super.layout()
        let width = bounds.width
        let height = header.height(for: width)
        header.frame = CGRect(x: 0, y: 0, width: width, height: height)
        let actionSize = openButton.fittingSize
        let actionOnSecondRow = !openButton.isHidden && width < 305
        let noteHeight: CGFloat = noteArea.isHidden ? 0 : (actionOnSecondRow ? 54 : 28)
        noteArea.frame = CGRect(x: 0, y: height, width: width, height: noteHeight)
        let available = max(0, width - Spacing.gutter * 2)
        let labelWidth = openButton.isHidden || actionOnSecondRow
            ? available : max(0, available - actionSize.width - Spacing.small)
        notice.frame = CGRect(x: Spacing.gutter, y: noteHeight - 26, width: labelWidth, height: 20)
        let actionX = actionOnSecondRow ? Spacing.gutter : width - Spacing.gutter - actionSize.width
        openButton.frame = CGRect(x: actionX, y: 2, width: min(actionSize.width, available), height: actionSize.height)
        scroll.frame = CGRect(x: 0, y: height + noteHeight, width: width, height: max(0, bounds.height - height - noteHeight))
        updateGutter()
    }

    func textView(_ textView: NSTextView, clickedOnLink link: Any, at charIndex: Int) -> Bool {
        if let url = link as? URL { onFollowLink?(url) }
        return true
    }

    private func updateContents() {
        guard let state else { return }
        let latest = contents.latest?.content
        let availableText: FilePaneSnapshot.Content? = switch latest {
        case .missing, .unreadable, .unsupported: contents.lastText
        default: latest
        }
        var canPreview = state.isMarkdown
        var mode: FilePaneState.Mode = canPreview ? state.mode : .source
        var input: RenderInput?
        var encodingLabel = ""
        var sourceOnly = false
        if case .text(let string, let encoding, let bytes) = availableText {
            sourceOnly = state.isMarkdown && bytes > FilePaneReader.previewByteLimit
            if sourceOnly {
                canPreview = false
                mode = .source
            }
            if encoding != .utf8 { encodingLabel = encoding.rawValue }
            input = RenderInput(path: state.path, text: string, mode: mode)
        } else if case .tooLarge = latest {
            canPreview = false
        }
        header.update(state, focused: active, canPreview: canPreview, mode: mode)
        let message: String
        switch latest {
        case nil: message = "正在讀取檔案…"
        case .missing: message = "找不到檔案"
        case .unreadable: message = "無法讀取檔案，請檢查權限"
        case .unsupported: message = "檔案已變更為無法顯示的格式"
        case .tooLarge(let size):
            let format = ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .binary)
            message = "檔案太大（\(format)）"
        case .text: message = sourceOnly ? "Markdown 超過 512 KB，僅顯示原始碼" : ""
        }
        let annotation = [message, encodingLabel].filter { !$0.isEmpty }.joined(separator: " · ")
        notice.stringValue = annotation
        notice.toolTip = annotation
        noteArea.isHidden = annotation.isEmpty
        if case .tooLarge = latest { openButton.isHidden = false } else { openButton.isHidden = true }
        needsLayout = true
        render(input)
    }

    private func render(_ input: RenderInput?) {
        guard requested != input || (input == nil && rendered != nil) else { return }
        rendering?.cancel()
        requested = input
        guard let input else {
            renderRequest = nil
            rendered = nil
            text.string = ""
            text.setLineNumbers([])
            updateGutter()
            return
        }
        guard input != rendered else { return }
        let request = UUID()
        renderRequest = request
        let preparation = Task.detached(priority: .userInitiated) { () -> Prepared in
            switch input.mode {
            case .preview: .preview(GitLabMarkdown.prepare(input.text))
            case .source: .source(FilePaneSourceLayout(input.text, path: input.path))
            }
        }
        rendering = Task { [weak self] in
            let prepared = await withTaskCancellationHandler {
                await preparation.value
            } onCancel: {
                preparation.cancel()
            }
            guard !Task.isCancelled, let self, renderRequest == request else { return }
            let attributed: NSAttributedString
            let sparseLayout = input.text.utf8.count > Self.viewportLayoutThreshold
            switch prepared {
            case .preview(let markdown):
                let content = GitLabMarkdown.render(markdown) { URL(string: $0) }
                attributed = GitLabDetailView.readingStyled(content)
                text.setLineNumbers([], sparseLayout: sparseLayout)
            case .source(let source):
                let result = NSMutableAttributedString(string: input.text, attributes: [
                    .font: GitStyle.code, .foregroundColor: NSColor.labelColor,
                ])
                result.beginEditing()
                for token in source.tokens {
                    let range = NSRange(location: token.range.lowerBound, length: token.range.count)
                    result.addAttribute(.foregroundColor, value: GitStyle.syntaxColor(token.kind), range: range)
                }
                result.endEditing()
                attributed = result
                text.setLineNumbers(source.starts, sparseLayout: sparseLayout)
            }
            replaceText(with: attributed)
            rendered = input
        }
    }

    private func replaceText(with attributed: NSAttributedString) {
        let origin = scroll.contentView.bounds.origin
        let selection = text.selectedRange()
        text.textStorage?.setAttributedString(attributed)
        if NSMaxRange(selection) <= attributed.length { text.setSelectedRange(selection) }
        if let layout = text.layoutManager, let container = text.textContainer {
            let rect = text.convert(scroll.contentView.bounds, from: scroll.contentView)
                .offsetBy(dx: -text.textContainerOrigin.x, dy: -text.textContainerOrigin.y)
            layout.ensureLayout(forBoundingRect: rect, in: container)
        }
        scroll.contentView.scroll(to: origin)
        scroll.reflectScrolledClipView(scroll.contentView)
        text.needsDisplay = true
        updateGutter()
    }

    private func updateGutter() {
        gutter.isHidden = !text.showsLineNumbers
        guard text.showsLineNumbers else { return }
        let clip = scroll.contentView
        var rect = convert(clip.bounds, from: clip)
        rect.size.width = text.gutterWidth
        gutter.frame = rect
        gutter.labels = text.visibleLineNumbers(in: text.convert(clip.bounds, from: clip))
    }

    @objc private func scrollBoundsDidChange() {
        // 讓 AppKit 先完成捲動與文字排版，再取這一輪的可見行號。
        needsLayout = true
    }

    @objc private func openFileExternally() { openExternally?() }
}
