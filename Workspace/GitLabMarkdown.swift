import AppKit

/// 把 GitLab 的 Markdown 轉成詳細內容用的 `NSAttributedString`。
///
/// 解析結果的區塊之間沒有換行、softBreak 會變空格、表格被拆成儲存格，所以這裡自己補換行、
/// 把換行照原文保留，並用來源位置把表格切回原文。網址一律自己補全，不交給解析器。
@MainActor
enum GitLabMarkdown {
    private static let listIndent: CGFloat = 16
    private static let quoteIndent: CGFloat = 12

    static func render(
        _ markdown: String, projectURL: URL?, baseURL: URL, source: IssueSource = .gitLab
    ) -> NSAttributedString {
        let text = removingImageAttributes(from: markdown.replacingOccurrences(of: "\r\n", with: "\n"))
        var options = AttributedString.MarkdownParsingOptions(
            allowsExtendedAttributes: false,
            interpretedSyntax: .full,
            failurePolicy: .returnPartiallyParsedIfPossible
        )
        options.appliesSourcePositionAttributes = true
        guard let parsed = try? AttributedString(markdown: text, options: options) else {
            return NSAttributedString(string: text, attributes: [.font: Typography.text])
        }
        let context = RenderContext(
            sourceLines: text.components(separatedBy: "\n"),
            projectURL: projectURL,
            baseURL: baseURL,
            source: source
        )
        let output = NSMutableAttributedString()
        var markedListItems = Set<Int>()
        for block in blocks(of: parsed) {
            if output.length > 0 {
                output.append(NSAttributedString(string: "\n", attributes: [.font: Typography.text]))
            }
            output.append(rendered(block, context: context, markedListItems: &markedListItems))
        }
        return output
    }

    /// GitLab 的圖片可以在 `)` 後面接 `{width=900 height=474}`；解析器不認得，會原樣顯示，所以先拿掉。
    /// 只處理 key=value 組成的清單，其他大括號維持原樣。值不含 `=`、組間至少一個空白，避免沒有收尾的 `{` 造成回溯爆炸。
    private static func removingImageAttributes(from source: String) -> String {
        source.replacingOccurrences(
            of: #"(!\[[^\]\n]*\]\([^)\n]*\))\{\s*[A-Za-z_-]+=[^\s}=]+(?:\s+[A-Za-z_-]+=[^\s}=]+)*\s*\}"#,
            with: "$1", options: .regularExpression)
    }

    /// 根相對連結以網頁根網址為基準，其他相對連結以專案網址為基準。
    /// `/uploads/` 是 GitLab 專案附件的寫法（掛在專案底下），GitHub 沒有這條規則。
    /// GitLab 19 已移除舊路由 `<專案>/uploads/...`（404），改走 `<專案>/-/uploads/...`。
    static func resolve(_ reference: String, projectURL: URL?, baseURL: URL, source: IssueSource = .gitLab) -> URL? {
        guard !reference.isEmpty else { return nil }
        if let absolute = url(from: reference), absolute.scheme != nil { return absolute }
        let isUpload = source == .gitLab && reference.hasPrefix("/uploads/")
        let isRootRelative = reference.hasPrefix("/")
        let anchor = (isRootRelative && !isUpload) ? baseURL : (projectURL ?? baseURL)
        var prefix = anchor.absoluteString
        while prefix.hasSuffix("/") { prefix.removeLast() }
        if isUpload { return url(from: prefix + "/-" + reference) }
        return url(from: isRootRelative ? prefix + reference : prefix + "/" + reference)
    }

    private static func url(from text: String) -> URL? {
        if let url = URL(string: text) { return url }
        var allowed = CharacterSet.urlPathAllowed
        allowed.formUnion(.urlQueryAllowed)
        allowed.formUnion(.urlFragmentAllowed)
        allowed.insert(charactersIn: "%")
        return text.addingPercentEncoding(withAllowedCharacters: allowed).flatMap { URL(string: $0) }
    }

    // MARK: - 切區塊

    private struct RenderContext {
        let sourceLines: [String]
        let projectURL: URL?
        let baseURL: URL
        let source: IssueSource
    }

    private struct InlineRun {
        let text: String
        let intent: InlinePresentationIntent
        let link: String?
        let imageReference: String?
        let sourcePosition: AttributedString.MarkdownSourcePosition?
    }

    private struct Block {
        let key: Int
        let components: [PresentationIntent.Kind]
        let listItemIdentities: [Int]
        var runs: [InlineRun] = []
    }

    private static func blocks(of text: AttributedString) -> [Block] {
        var blocks: [Block] = []
        for run in text.runs {
            let components = run.presentationIntent?.components ?? []
            let tableIdentity = components.first { component in
                if case .table = component.kind { return true }
                return false
            }?.identity
            let key = tableIdentity ?? components.first?.identity ?? -1
            if blocks.last?.key != key {
                let listItems = components.compactMap { component -> Int? in
                    if case .listItem = component.kind { return component.identity }
                    return nil
                }
                blocks.append(Block(key: key, components: components.map(\.kind), listItemIdentities: listItems))
            }
            blocks[blocks.count - 1].runs.append(InlineRun(
                text: String(text[run.range].characters),
                intent: run.inlinePresentationIntent ?? [],
                link: run.link?.absoluteString,
                imageReference: run.imageURL?.absoluteString,
                sourcePosition: run.markdownSourcePosition
            ))
        }
        return blocks
    }

    // MARK: - 輸出區塊

    private static func rendered(
        _ block: Block,
        context: RenderContext,
        markedListItems: inout Set<Int>
    ) -> NSAttributedString {
        let structure = Structure(components: block.components)
        let output = NSMutableAttributedString()

        if structure.isTable {
            output.append(NSAttributedString(
                string: tableSource(of: block, context: context),
                attributes: [.font: Typography.data, .foregroundColor: NSColor.labelColor]
            ))
            return output
        }

        var hasMarker = false
        if let itemIdentity = block.listItemIdentities.first, !markedListItems.contains(itemIdentity) {
            markedListItems.insert(itemIdentity)
            hasMarker = true
            output.append(NSAttributedString(
                string: structure.listMarker + " ",
                attributes: [.font: Typography.text, .foregroundColor: NSColor.labelColor]
            ))
        }

        let baseFont = structure.isHeading ? Typography.textEmphasized
            : structure.isCodeBlock ? Typography.data : Typography.text
        let color = structure.quoteDepth > 0 ? NSColor.secondaryLabelColor : NSColor.labelColor
        var index = 0
        while index < block.runs.count {
            let run = block.runs[index]
            if let imageReference = run.imageReference {
                var altText = run.text
                while index + 1 < block.runs.count, block.runs[index + 1].imageReference == imageReference {
                    index += 1
                    altText += block.runs[index].text
                }
                output.append(imageLink(altText: altText, reference: imageReference, font: baseFont, color: color, context: context))
            } else {
                output.append(inline(run, baseFont: baseFont, color: color, structure: structure, context: context))
            }
            index += 1
        }

        // 程式碼區塊與原始 HTML 區塊的文字自帶結尾換行，區塊分隔已經會補，這裡去掉避免多一個空行。
        if output.string.hasSuffix("\n") {
            output.deleteCharacters(in: NSRange(location: output.length - 1, length: 1))
        }
        applyParagraphStyles(to: output, structure: structure, hasMarker: hasMarker)
        return output
    }

    private static func inline(
        _ run: InlineRun,
        baseFont: NSFont,
        color: NSColor,
        structure: Structure,
        context: RenderContext
    ) -> NSAttributedString {
        let isBreak = !run.intent.isDisjoint(with: [.softBreak, .lineBreak])
        var attributes: [NSAttributedString.Key: Any] = [
            .font: font(for: run.intent, base: baseFont),
            .foregroundColor: color,
        ]
        if run.intent.contains(.strikethrough) {
            attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue
        }
        if structure.isCodeBlock {
            attributes[.backgroundColor] = NSColor.quaternaryLabelColor.withAlphaComponent(
                NSColor.quaternaryLabelColor.alphaComponent / 2
            )
        }
        if let link = run.link, let url = resolve(link, projectURL: context.projectURL, baseURL: context.baseURL, source: context.source) {
            attributes[.link] = url
        }
        return NSAttributedString(string: isBreak ? "\n" : run.text, attributes: attributes)
    }

    private static func font(for intent: InlinePresentationIntent, base: NSFont) -> NSFont {
        if intent.contains(.code) { return Typography.data }
        var font = base
        if intent.contains(.stronglyEmphasized) { font = Typography.textEmphasized }
        if intent.contains(.emphasized) {
            font = NSFontManager.shared.convert(font, toHaveTrait: .italicFontMask)
        }
        return font
    }

    private static func imageLink(
        altText: String,
        reference: String,
        font: NSFont,
        color: NSColor,
        context: RenderContext
    ) -> NSAttributedString {
        let url = resolve(reference, projectURL: context.projectURL, baseURL: context.baseURL, source: context.source)
        let trimmedAlt = altText.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasAlt = !trimmedAlt.isEmpty && trimmedAlt != "\u{FFFC}"
        let name = hasAlt ? trimmedAlt : (url?.lastPathComponent ?? reference)
        var attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
        if let url { attributes[.link] = url }
        return NSAttributedString(string: "[圖片] " + name, attributes: attributes)
    }

    // MARK: - 表格

    /// 儲存格被拆開後原文就沒了，所以用各儲存格的來源行號，把表格涵蓋的整行從原文切回來。
    private static func tableSource(of block: Block, context: RenderContext) -> String {
        let positions = block.runs.compactMap(\.sourcePosition)
        guard let first = positions.map(\.startLine).min(), let last = positions.map(\.endLine).max(),
              first >= 1, last <= context.sourceLines.count, first <= last else {
            return block.runs.map(\.text).joined(separator: " ")
        }
        return context.sourceLines[(first - 1)...(last - 1)].joined(separator: "\n")
    }

    // MARK: - 區塊結構

    private struct Structure {
        var isTable = false
        var isHeading = false
        var isCodeBlock = false
        var quoteDepth = 0
        var listDepth = 0
        var listMarker = "•"

        init(components: [PresentationIntent.Kind]) {
            var foundInnermostItem: Int?
            var isMarkerResolved = false
            for component in components {
                switch component {
                case .table: isTable = true
                case .header: isHeading = true
                case .codeBlock: isCodeBlock = true
                case .blockQuote: quoteDepth += 1
                case .listItem(let ordinal):
                    if foundInnermostItem == nil { foundInnermostItem = ordinal }
                case .orderedList:
                    listDepth += 1
                    if !isMarkerResolved, let ordinal = foundInnermostItem {
                        listMarker = "\(ordinal)."
                        isMarkerResolved = true
                    }
                case .unorderedList:
                    listDepth += 1
                    if foundInnermostItem != nil { isMarkerResolved = true }
                default: break
                }
            }
        }
    }

    /// 換行會讓 NSTextView 當成新段落，所以逐行設定：只有帶項目符號的那一行用懸掛縮排，
    /// 其餘行（項目內的換行、第二個段落）都對齊項目文字。
    private static func applyParagraphStyles(to text: NSMutableAttributedString, structure: Structure, hasMarker: Bool) {
        guard structure.listDepth > 0 || structure.quoteDepth > 0 else { return }
        let quoteOffset = CGFloat(structure.quoteDepth) * quoteIndent
        let textIndent = quoteOffset + CGFloat(structure.listDepth) * listIndent
        let markerIndent = quoteOffset + CGFloat(max(structure.listDepth - 1, 0)) * listIndent
        var isFirstLine = true
        var lineStart = 0
        let nsString = text.string as NSString
        while lineStart <= nsString.length {
            let newline = nsString.range(of: "\n", range: NSRange(location: lineStart, length: nsString.length - lineStart))
            let lineEnd = newline.location == NSNotFound ? nsString.length : newline.location + 1
            let style = NSMutableParagraphStyle()
            style.headIndent = textIndent
            style.firstLineHeadIndent = (isFirstLine && hasMarker) ? markerIndent : textIndent
            if lineEnd > lineStart {
                text.addAttribute(.paragraphStyle, value: style, range: NSRange(location: lineStart, length: lineEnd - lineStart))
            }
            isFirstLine = false
            if newline.location == NSNotFound { break }
            lineStart = lineEnd
        }
    }
}
