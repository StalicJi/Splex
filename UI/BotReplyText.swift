import AppKit

@MainActor
final class BotReplyText: NSView {
    let textView = GitLabTextView()
    private let codeBlocks: [NSRange]
    private var height: NSLayoutConstraint!
    private static let unresolved = URL(string: "splex-unresolved://bot")!

    static func webURL(_ value: Any?) -> URL? {
        let url = (value as? URL) ?? (value as? String).flatMap { URL(string: $0) }
        guard let scheme = url?.scheme?.lowercased(), ["http", "https"].contains(scheme) else { return nil }
        return url
    }

    init(markdown: String, delegate: NSTextViewDelegate) {
        let text = NSMutableAttributedString(attributedString: GitLabMarkdown.render(
            markdown, projectURL: nil, baseURL: Self.unresolved))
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
        text.enumerateAttribute(.font, in: whole) { value, range, _ in
            if let font = value as? NSFont, font.fontDescriptor.symbolicTraits.contains(.monoSpace),
               !blocks.contains(where: { NSLocationInRange(range.location, $0) }) {
                text.addAttribute(.backgroundColor, value: Chrome.selected, range: range)
            }
        }
        super.init(frame: .zero)
        textView.delegate = delegate
        textView.isAutomaticLinkDetectionEnabled = false
        let styled = NSMutableAttributedString(attributedString: GitLabDetailView.readingStyled(text))
        styled.enumerateAttribute(.foregroundColor, in: whole) { value, range, _ in
            if let color = value as? NSColor, color == .secondaryLabelColor {
                styled.addAttribute(.foregroundColor, value: BotChatColors.secondary, range: range)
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
            let rect = layout.boundingRect(forGlyphRange: glyphs, in: container)
            return NSRect(x: 0.5, y: max(0.5, rect.minY - 2), width: bounds.width - 1,
                          height: rect.maxY + 2 - max(0.5, rect.minY - 2))
        }
    }

    override func draw(_ dirtyRect: NSRect) {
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
