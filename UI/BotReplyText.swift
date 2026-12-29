import AppKit

@MainActor
final class BotReplyText: NSView {
    let textView = GitLabTextView()
    private let codeBlocks: [NSRange]
    private let inlineCode: [NSRange]
    private var height: NSLayoutConstraint!
    private static let unresolved = URL(string: "splex-unresolved://bot")!

    static func webURL(_ value: Any?) -> URL? {
        let url = (value as? URL) ?? (value as? String).flatMap { URL(string: $0) }
        guard let scheme = url?.scheme?.lowercased(), ["http", "https"].contains(scheme) else { return nil }
        return url
    }

    init(markdown: String, delegate: NSTextViewDelegate) {
        let repaired = Self.chineseEmphasis(markdown)
        let text = NSMutableAttributedString(attributedString: GitLabMarkdown.render(
            repaired.source, projectURL: nil, baseURL: Self.unresolved))
        if !repaired.marker.isEmpty {
            text.mutableString.replaceOccurrences(of: repaired.marker, with: "", options: .literal,
                                                  range: NSRange(location: 0, length: text.length))
        }
        let whole = NSRange(location: 0, length: text.length)
        text.enumerateAttribute(.link, in: whole) { value, range, _ in
            if value != nil, Self.webURL(value) == nil { text.removeAttribute(.link, range: range) }
        }
        var blocks: [NSRange] = []
        text.enumerateAttribute(.backgroundColor, in: whole) { value, range, _ in
            if value != nil { blocks.append(range) }
        }
        codeBlocks = blocks
        for block in blocks {
            text.removeAttribute(.backgroundColor, range: block)
            text.enumerateAttribute(.paragraphStyle, in: block) { value, range, _ in
                let style = (value as? NSParagraphStyle)?.mutableCopy() as? NSMutableParagraphStyle ?? .init()
                style.firstLineHeadIndent += Spacing.gutter
                style.headIndent += Spacing.gutter
                style.tailIndent -= Spacing.gutter
                text.addAttribute(.paragraphStyle, value: style, range: range)
            }
        }
        var inline: [NSRange] = []
        text.enumerateAttribute(.font, in: whole) { value, range, _ in
            if let font = value as? NSFont, font.fontDescriptor.symbolicTraits.contains(.monoSpace),
               !blocks.contains(where: { NSLocationInRange(range.location, $0) }) {
                inline.append(range)
                text.addAttribute(.backgroundColor, value: NSColor.clear, range: range)
            }
        }
        inlineCode = inline
        super.init(frame: .zero)
        textView.delegate = delegate
        textView.textContainerInset.height = Spacing.hairline
        textView.isAutomaticLinkDetectionEnabled = false
        let styled = NSMutableAttributedString(attributedString: GitLabDetailView.readingStyled(text))
        styled.enumerateAttribute(.foregroundColor, in: whole) { value, range, _ in
            if let color = value as? NSColor, color == .secondaryLabelColor {
                styled.addAttribute(.foregroundColor, value: BotChatColors.secondary, range: range)
            }
        }
        styled.enumerateAttribute(.font, in: whole) { value, range, _ in
            if let font = value as? NSFont, NSFontManager.shared.traits(of: font).contains(.italicFontMask),
               (styled.string as NSString).substring(with: range).contains(where: Self.isHan) {
                // 有些中文字型沒有斜體，補上傾斜角讓替代字型也能顯示強調。
                styled.addAttribute(.obliqueness, value: 0.15, range: range)
            }
        }
        styled.enumerateAttribute(.link, in: whole) { value, range, _ in
            if value != nil { styled.addAttribute(.foregroundColor, value: TechAccent.text, range: range) }
        }
        textView.linkTextAttributes?[.foregroundColor] = TechAccent.text
        textView.textStorage?.setAttributedString(styled)
        BotUI.embed(textView, in: self)
        height = heightAnchor.constraint(equalToConstant: 0)
        height.isActive = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    func measure(width: CGFloat) {
        textView.setFrameSize(NSSize(width: width, height: height.constant))
        height.constant = textView.intrinsicContentSize.height + Spacing.tight
        needsDisplay = true
    }

    func codeFrames() -> [NSRect] {
        guard let layout = textView.layoutManager, let container = textView.textContainer else { return [] }
        layout.ensureLayout(for: container)
        return codeBlocks.map { range in
            let glyphs = layout.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
            let style = textView.textStorage?.attribute(.paragraphStyle, at: range.location, effectiveRange: nil) as? NSParagraphStyle
            let font = textView.textStorage?.attribute(.font, at: range.location, effectiveRange: nil) as? NSFont ?? Typography.data
            let first = layout.lineFragmentRect(forGlyphAt: glyphs.location, effectiveRange: nil)
            let gutter = style?.textBlocks.isEmpty == false ? 0 : Spacing.gutter
            let left = max(0.5, first.minX - gutter + 0.5)
            let top = glyphBaseline(glyphs.location, layout) - font.ascender - Spacing.hairline
            let bottom = glyphBaseline(NSMaxRange(glyphs) - 1, layout) - font.descender + Spacing.hairline
            return NSRect(x: left, y: top, width: bounds.width - left - 0.5, height: bottom - top)
        }
    }

    private func glyphBaseline(_ index: Int, _ layout: NSLayoutManager) -> CGFloat {
        layout.lineFragmentRect(forGlyphAt: index, effectiveRange: nil).minY
            + layout.location(forGlyphAt: index).y + textView.textContainerOrigin.y
    }

    private func drawInlineCode() {
        guard let layout = textView.layoutManager, let container = textView.textContainer else { return }
        Chrome.selected.setFill()
        for range in inlineCode {
            guard let font = textView.textStorage?.attribute(.font, at: range.location, effectiveRange: nil) as? NSFont else { continue }
            let glyphs = layout.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
            layout.enumerateLineFragments(forGlyphRange: glyphs) { _, _, _, fragment, _ in
                let span = NSIntersectionRange(glyphs, fragment)
                let rect = layout.boundingRect(forGlyphRange: span, in: container)
                let baseline = self.glyphBaseline(span.location, layout)
                NSRect(x: rect.minX, y: baseline - font.ascender, width: rect.width,
                       height: font.ascender - font.descender).fill()
            }
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        drawInlineCode()
        for frame in codeFrames() where frame.intersects(dirtyRect) {
            let shape = NSBezierPath(roundedRect: frame, xRadius: 8, yRadius: 8)
            let fill = Chrome.isDark(effectiveAppearance) ? Chrome.titlebar : NSColor.black.withAlphaComponent(0.04)
            fill.setFill()
            shape.fill()
            Chrome.hairline(increasesContrast: Chrome.increasesContrast).setStroke()
            shape.stroke()
        }
    }
}

private extension BotReplyText {
    // 先跳過程式碼、跳脫字元和網址，只修正中文相鄰的星號。暫用的字元會在顯示前移除。
    static let emphasis = try! NSRegularExpression(pattern: [
        #"(?m)^[ ]{0,3}(?:> *)*(?:[-+*] +|\d+\. +)?(?<fence>`{3,}|~{3,})[^\n]*\n[\s\S]*?(?:^[ ]*(?:> *)*\k<fence>[`~]*[ \t]*$|\z)"#,
        #"^(?: {4}|\t| {0,3}\[[^\n]+\]:)[^\n]*|(?<ticks>`+)[\s\S]*?(?<!`)\k<ticks>(?!`)|\\[^\n]"#,
        #"<[^>\n]*>|\]\([^\n]*\)|(?:[A-Za-z][A-Za-z0-9+.-]*:|www\.)[^\s<>\[\]]+"#,
        #"(?<!\*)(?<mark>\*{1,2})(?!\*)(?<body>[^*\n`\\<>\[\]]+)\k<mark>(?!\*)"#,
    ].joined(separator: "|"))

    static func isHan(_ character: Character) -> Bool {
        character.unicodeScalars.contains { (0x3400...0x9FFF).contains($0.value) || (0x20000...0x323AF).contains($0.value) }
    }

    static func chineseEmphasis(_ source: String) -> (source: String, marker: String) {
        guard source.contains("*") else { return (source, "") }
        var marker = "\u{200B}"
        while source.contains(marker) { marker += "\u{200B}" }
        let result = NSMutableString(string: source)
        for match in emphasis.matches(in: source, range: NSRange(source.startIndex..., in: source)).reversed() {
            guard let range = Range(match.range(withName: "body"), in: source),
                  let span = Range(match.range, in: source), let first = source[range].first,
                  let last = source[range].last, !first.isWhitespace, !last.isWhitespace else { continue }
            if span.upperBound < source.endIndex, last.isPunctuation, isHan(source[span.upperBound]) {
                result.insert(marker, at: NSMaxRange(match.range(withName: "body")))
            }
            if span.lowerBound > source.startIndex, first.isPunctuation, isHan(source[source.index(before: span.lowerBound)]) {
                result.insert(marker, at: match.range(withName: "body").location)
            }
        }
        return (result as String, marker)
    }
}
