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
        textView.textContainerInset.height = codeBlocks.isEmpty ? Spacing.hairline : Spacing.tight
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
        height.constant = textView.intrinsicContentSize.height + 2 * textView.textContainerInset.height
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
            let top = glyphBaseline(glyphs.location, layout) - font.ascender - Spacing.tight
            let bottom = glyphBaseline(NSMaxRange(glyphs) - 1, layout) - font.descender + Spacing.tight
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
    static func isHan(_ character: Character) -> Bool {
        character.unicodeScalars.contains { (0x3400...0x9FFF).contains($0.value) || (0x20000...0x323AF).contains($0.value) }
    }

    static func chineseEmphasis(_ source: String) -> (source: String, marker: String) {
        guard source.contains("**") else { return (source, "") }
        var scanner = BotBoldRepair(source)
        return scanner.repair(source)
    }
}

/// 依序掃出星號與反引號的位置，再配對語法記號。反引號按長度記住下一個配對位置，遇到未配對時不回頭掃全文。
private struct BotBoldRepair {
    typealias Scalar = Unicode.Scalar

    private struct Token {
        let index: Int
        let cjk: Int
        let ticks: Int
        var close: Int?
    }

    let source: [Scalar]
    private var tokens: [Token] = []
    private var lastTick: [Int: Int] = [:]
    private var reserved: Set<UInt32> = []
    private var cjk = 0
    private var fence: (marker: Scalar, count: Int)?
    private var listIndent: Int?
    private var afterBlank = true
    private var indented = false
    private var destination: Scalar?
    private var depth = 0
    private var title: Scalar?

    init(_ text: String) { source = Array(text.unicodeScalars) }

    mutating func repair(_ original: String) -> (source: String, marker: String) {
        for line in source.split(separator: "\n", omittingEmptySubsequences: false) {
            scan(line)
        }
        var inserts: [Int] = []
        var open: Token?
        var index = 0
        while index < tokens.count {
            let token = tokens[index]
            index += 1
            if token.index < 0 { open = nil; continue }
            if token.ticks != 0 {
                if token.ticks > 0, let close = token.close { index = close + 1 }
                continue
            }
            let (left, right, repairLeft, repairRight) = edges(at: token.index)
            if let start = open, right || repairRight {
                let (opening, _, repairOpening, _) = edges(at: start.index)
                let needsRepair = start.cjk != token.cjk && (opening || repairOpening)
                if (opening && right) || needsRepair {
                    if needsRepair, !opening { inserts.append(start.index + 2) }
                    if needsRepair, !right { inserts.append(token.index) }
                    open = nil
                    continue
                }
            }
            if left || repairLeft { open = token }
        }
        guard !inserts.isEmpty, let code = (0xF0000...0xFFFFD).first(where: { !reserved.contains($0) }),
              let marker = Scalar(code) else { return (original, "") }
        var output = String.UnicodeScalarView()
        var start = 0
        for index in inserts {
            output.append(contentsOf: source[start..<index])
            output.append(marker)
            start = index
        }
        output.append(contentsOf: source[start...])
        return (String(output), String(marker))
    }

    private func edges(at index: Int) -> (Bool, Bool, Bool, Bool) {
        let before = index > 0 ? source[index - 1] : "\n"
        let after = index + 2 < source.count ? source[index + 2] : "\n"
        let plainBefore = !before.properties.isWhitespace && !Self.punctuation.contains(before)
        let plainAfter = !after.properties.isWhitespace && !Self.punctuation.contains(after)
        let repairLeft = plainBefore && Self.punctuation.contains(after)
        let repairRight = plainAfter && Self.punctuation.contains(before)
        return (!after.properties.isWhitespace && !repairLeft, !before.properties.isWhitespace && !repairRight,
                repairLeft, repairRight)
    }

    private static let punctuation = CharacterSet.punctuationCharacters.union(.symbols)

    private mutating func scan(_ rawLine: ArraySlice<Scalar>) {
        let line = rawLine.last == "\r" ? rawLine.dropLast() : rawLine
        let end = line.endIndex
        var i = line.startIndex
        while i < end, [" ", "\t", ">"].contains(source[i]) { i += 1 }
        let indent = source[line.startIndex..<i].reduce(0) { $1 == ">" ? 0 : $0 + ($1 == "\t" ? 4 : 1) }
        let numberEnd = source[i..<end].prefix { (48...57).contains($0.value) }.endIndex
        if i < end, numberEnd + 1 < end, source[numberEnd + 1].properties.isWhitespace,
           (numberEnd == i ? ["-", "+", "*"] : [".", ")"]).contains(source[numberEnd]) {
            i = source[(numberEnd + 2)..<end].prefix { $0 == " " || $0 == "\t" }.endIndex
            listIndent = i - line.startIndex
        } else if i < end, indent == 0 {
            listIndent = nil
        }
        let blank = i == end
        let codeIndent = !blank && indent >= (listIndent ?? 0) + 4 && (afterBlank || indented)
        afterBlank = blank
        indented = codeIndent
        let marker = i < end ? source[i] : "\n"
        let fenceEnd = marker == "`" || marker == "~" ? source[i..<end].prefix { $0 == marker }.endIndex : i
        let fenceLine = fenceEnd - i >= 3
            && (fence != nil || marker == "~" || !source[fenceEnd..<end].contains("`"))
        let reference = marker == "[" && (source[i..<end].firstIndex(of: "]").map {
            $0 + 1 < end && source[$0 + 1] == ":"
        } ?? false)
        let opaque = fence != nil || codeIndent || fenceLine || reference
        if let opened = fence {
            if fenceLine, marker == opened.marker, fenceEnd - i >= opened.count,
               source[fenceEnd..<end].allSatisfy(\.properties.isWhitespace) { fence = nil }
        } else if !codeIndent, fenceLine {
            fence = (marker, fenceEnd - i)
        }
        if blank || opaque {
            if tokens.last?.index != -1 { tokens.append(Token(index: -1, cjk: 0, ticks: 0)) }
            lastTick.removeAll(keepingCapacity: true)
            destination = nil
            depth = 0
            title = nil
        }
        var escaped = false
        var url = false
        while i < end {
            let scalar = source[i]
            let next = i + 1 < end ? source[i + 1] : "\n"
            var stop = i + 1
            if !opaque {
                if scalar == "`" {
                    stop = source[i..<end].prefix { $0 == "`" }.endIndex
                    let count = stop - i
                    let opens = !escaped && !url && destination == nil
                    if let previous = lastTick.removeValue(forKey: count) { tokens[previous].close = tokens.count }
                    if opens { lastTick[count] = tokens.count }
                    tokens.append(Token(index: i, cjk: cjk, ticks: opens ? count : -count))
                    url = false
                } else if let target = destination {
                    if !escaped {
                        if let quote = title {
                            if scalar == quote { title = nil }
                        } else if target == ")", (scalar == "\"" || scalar == "'"), i > 0,
                                  source[i - 1].properties.isWhitespace {
                            title = scalar
                        } else if scalar == target {
                            if depth == 0 { destination = nil } else { depth -= 1 }
                        } else if target == ")", scalar == "(" { depth += 1 }
                    }
                } else if url, scalar.properties.isWhitespace {
                    url = false
                } else if !url {
                    if !escaped, scalar == "]", next == "(" || next == "[" {
                        destination = next == "(" ? ")" : "]"
                        stop += 1
                    } else if !escaped, scalar == "<", next.isASCII,
                              CharacterSet.letters.contains(next) || "/!?".unicodeScalars.contains(next) {
                        destination = ">"
                    } else if (scalar == ":" && next == "/") ||
                                (scalar == "w" && source[i..<end].starts(with: "www.".unicodeScalars)) ||
                                (scalar == "m" && source[i..<end].starts(with: "mailto:".unicodeScalars)) {
                        url = true
                    } else if !escaped, scalar == "*" {
                        stop = source[i..<end].prefix { $0 == "*" }.endIndex
                        if stop - i == 2 { tokens.append(Token(index: i, cjk: cjk, ticks: 0)) }
                    }
                }
            }
            reserve(at: i)
            let value = scalar.value
            if (0x3400...0x9FFF).contains(value) || (0xF900...0xFAFF).contains(value) || (0x20000...0x323AF).contains(value)
                || ((0x3000...0x303F).contains(value) || (0xFF01...0xFF65).contains(value)) && Self.punctuation.contains(scalar) {
                cjk += 1
            }
            escaped = scalar == "\\" && !escaped
            i = stop
        }
    }

    private mutating func reserve(at index: Int) {
        let scalar = source[index]
        if (0xF0000...0xFFFFD).contains(scalar.value) { reserved.insert(scalar.value) }
        // 數字實體也可能解碼成暫用字元。Markdown 的數字實體最多七位。
        guard scalar == "&", index + 2 < source.count, source[index + 1] == "#" else { return }
        let hex = source[index + 2] == "x" || source[index + 2] == "X"
        let start = index + (hex ? 3 : 2)
        let digits = source[start...].prefix(8).prefix { $0 != ";" }
        guard digits.endIndex < source.count, source[digits.endIndex] == ";",
              let value = UInt32(String(String.UnicodeScalarView(digits)), radix: hex ? 16 : 10) else { return }
        reserved.insert(value)
    }
}
