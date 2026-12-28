import AppKit

struct FilePaneSourceLayout: Sendable {
    static let highlightedLineLimit = 4_096
    static let characterWrappingLimit = 32_768
    let starts: [Int]
    let tokens: [GitSyntaxToken]
    let longLines: [Range<Int>]

    init(_ text: String, path: String) {
        let source = text as NSString
        let language = GitSyntaxLanguage.forPath(path)
        var lines = [0]
        var tokens: [GitSyntaxToken] = []
        var longLines: [Range<Int>] = []
        var start = 0
        while start < source.length && !Task.isCancelled {
            var end = 0
            var contentEnd = 0
            source.getLineStart(nil, end: &end, contentsEnd: &contentEnd, for: NSRange(location: start, length: 0))
            let length = contentEnd - start
            if length > Self.characterWrappingLimit { longLines.append(start..<end) }
            if let language, length > 0, length <= Self.highlightedLineLimit {
                let line = source.substring(with: NSRange(location: start, length: length))
                tokens.append(contentsOf: GitSyntaxHighlighter.tokens(in: line, language: language).map {
                    GitSyntaxToken(kind: $0.kind, range: (start + $0.range.lowerBound)..<(start + $0.range.upperBound))
                })
            }
            if end < source.length || end > contentEnd { lines.append(end) }
            start = end
        }
        self.starts = lines
        self.tokens = tokens
        self.longLines = longLines
    }
}

@MainActor
final class FilePaneTextView: NSTextView {
    var onActivate: (() -> Void)?
    private var lineStarts: [Int] = []
    var showsLineNumbers: Bool { !lineStarts.isEmpty }
    var gutterWidth: CGFloat { gutterWidth(for: lineStarts.count) }

    private func gutterWidth(for lineCount: Int) -> CGFloat {
        lineCount == 0 ? 0 : max(36, Spacing.small * 2 + CGFloat(String(lineCount).count) * 7)
    }

    func containerWidth(for lineCount: Int) -> CGFloat {
        max(1, bounds.width - textContainerInset.width * 2 - gutterWidth(for: lineCount))
    }

    override var textContainerOrigin: NSPoint {
        let origin = super.textContainerOrigin
        return NSPoint(x: origin.x + gutterWidth, y: origin.y)
    }

    func setLineNumbers(_ starts: [Int], sparseLayout: Bool = false) {
        lineStarts = starts
        if let layout = layoutManager, layout.allowsNonContiguousLayout != sparseLayout {
            layout.allowsNonContiguousLayout = sparseLayout
        }
        syncContainerWidth()
        needsDisplay = true
    }

    func attachPreparedContainer(_ container: NSTextContainer, lineStarts: [Int]) {
        textContainer?.textView = nil
        self.lineStarts = lineStarts
        container.textView = self
        syncContainerWidth()
        needsDisplay = true
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        syncContainerWidth()
    }

    private func syncContainerWidth() {
        guard let container = textContainer else { return }
        let width = containerWidth(for: lineStarts.count)
        if container.containerSize.width != width {
            container.containerSize = CGSize(width: width, height: CGFloat.greatestFiniteMagnitude)
        }
    }

    var laidOutHeight: CGFloat {
        guard let container = textContainer else { return 0 }
        return Self.laidOutHeight(in: container, inset: textContainerInset.height)
    }

    static func laidOutHeight(in container: NSTextContainer, inset: CGFloat) -> CGFloat {
        guard let layout = container.layoutManager, let storage = layout.textStorage else { return 0 }
        let bottom: CGFloat
        if layout.firstUnlaidCharacterIndex() >= storage.length {
            bottom = max(layout.usedRect(for: container).maxY, layout.extraLineFragmentRect.maxY)
        } else {
            // 零散排版的 usedRect 可能含舊估算。只採用從文件開頭連續排完的最後一行。
            let firstUnlaid = layout.firstUnlaidGlyphIndex()
            bottom = firstUnlaid > 0
                ? layout.lineFragmentRect(forGlyphAt: firstUnlaid - 1, effectiveRange: nil, withoutAdditionalLayout: true).maxY
                : 0
        }
        return bottom + inset * 2
    }

    func visibleLineNumbers(in clip: CGRect) -> [FilePaneGutter.Label] {
        guard showsLineNumbers, let layout = layoutManager, let container = textContainer else { return [] }
        let origin = textContainerOrigin
        let visible = clip.offsetBy(dx: -origin.x, dy: -origin.y)
        let glyphs = layout.glyphRange(forBoundingRectWithoutAdditionalLayout: visible, in: container)
        guard glyphs.location != NSNotFound, glyphs.length > 0 else { return [] }
        let characters = layout.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
        let textLength = (string as NSString).length

        // 只畫每個實際行的第一個片段。長行的後續片段沒有新的行號。
        var low = 0
        var high = lineStarts.count
        while low < high {
            let middle = (low + high) / 2
            if lineStarts[middle] < characters.location { low = middle + 1 } else { high = middle }
        }
        var labels: [FilePaneGutter.Label] = []
        for index in low..<lineStarts.count {
            let offset = lineStarts[index]
            guard offset < NSMaxRange(characters) || offset == textLength else { break }
            let y: CGFloat
            if offset == textLength {
                y = layout.extraLineFragmentRect.minY
            } else {
                let glyph = layout.glyphIndexForCharacter(at: offset)
                y = layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil, withoutAdditionalLayout: true).minY
            }
            labels.append(FilePaneGutter.Label(number: index + 1, y: origin.y + y - clip.minY))
        }
        return labels
    }

    override func mouseDown(with event: NSEvent) {
        onActivate?()
        super.mouseDown(with: event)
    }

    override func becomeFirstResponder() -> Bool {
        guard super.becomeFirstResponder() else { return false }
        // AppKit 更新 firstResponder 後再同步窗格選取，避免在換焦點的途中重入。
        DispatchQueue.main.async { [weak self] in
            guard let self, self.window?.firstResponder === self else { return }
            self.onActivate?()
        }
        return true
    }

    func replaceDocument(preservingSelection: Bool, length: Int, apply: () -> Void) {
        let maximum = min(textStorage?.length ?? 0, length)
        let selection = preservingSelection ? selections(clampedTo: maximum) : [NSValue(range: NSRange(location: 0, length: 0))]
        if selectedRanges != selection { selectedRanges = selection }
        apply()
        if selectedRanges != selection { selectedRanges = selection }
    }

    private func selections(clampedTo length: Int) -> [NSValue] {
        let ranges = selectedRanges.map { value in
            let range = value.rangeValue
            let start = min(max(0, range.location), length)
            return NSRange(location: start, length: min(max(0, range.length), length - start))
        }
        let selected = ranges.filter { $0.length > 0 }
        return (selected.isEmpty ? [ranges.first ?? NSRange(location: 0, length: 0)] : selected).map { NSValue(range: $0) }
    }

    private var hasValidSelections: Bool {
        guard let length = textStorage?.length, !selectedRanges.isEmpty else { return false }
        return selectedRanges.allSatisfy {
            let range = $0.rangeValue
            return range.location >= 0 && range.location <= length && range.length >= 0
                && range.length <= length - range.location
        }
    }

    override var writablePasteboardTypes: [NSPasteboard.PasteboardType] {
        hasValidSelections ? super.writablePasteboardTypes : []
    }

    override func copy(_ sender: Any?) {
        if hasValidSelections { super.copy(sender) }
    }

    override func writeSelection(to pasteboard: NSPasteboard, type: NSPasteboard.PasteboardType) -> Bool {
        guard hasValidSelections else { return false }
        guard type == .string else { return super.writeSelection(to: pasteboard, type: type) }
        let selection = selectedRange()
        guard selection.length > 0, let storage = textStorage else { return false }
        return pasteboard.setString(storage.mutableString.substring(with: selection), forType: .string)
    }

    override func performTextFinderAction(_ sender: Any?) {
        guard let length = textStorage?.length else { return }
        if !hasValidSelections { selectedRanges = selections(clampedTo: length) }
        super.performTextFinderAction(sender)
    }

    func find(_ action: NSTextFinder.Action) {
        let item = NSMenuItem()
        item.tag = action.rawValue
        performTextFinderAction(item)
    }

    @objc func startSearch(_ sender: Any?) { find(.showFindInterface) }
    @objc func findNext(_ sender: Any?) { find(.nextMatch) }
    @objc func findPrevious(_ sender: Any?) { find(.previousMatch) }
    @objc func searchSelection(_ sender: Any?) { find(.setSearchString) }
}

/// 行號覆蓋在可見區的留白上，拷貝檔案內容時不會混入行號。
@MainActor
final class FilePaneGutter: NSView {
    struct Label {
        let number: Int
        let y: CGFloat
    }

    var labels: [Label] = [] { didSet { needsDisplay = true } }
    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        clipsToBounds = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("不支援從 Interface Builder 建立") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        let separator = CGRect(x: bounds.maxX - 1, y: bounds.minY, width: 1, height: bounds.height)
        let visibleSeparator = separator.intersection(dirtyRect)
        if !visibleSeparator.isEmpty {
            NSColor.separatorColor.setFill()
            visibleSeparator.fill()
        }
        let attributes: [NSAttributedString.Key: Any] = [
            .font: Typography.data, .foregroundColor: NSColor.secondaryLabelColor,
        ]
        for label in labels {
            let number = String(label.number) as NSString
            let size = number.size(withAttributes: attributes)
            number.draw(at: CGPoint(x: bounds.maxX - Spacing.small - size.width, y: label.y),
                        withAttributes: attributes)
        }
    }
}
