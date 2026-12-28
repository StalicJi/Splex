import AppKit

/// 把 GitLab 的 Markdown 轉成詳細內容用的 `NSAttributedString`。
///
/// 解析結果的區塊之間沒有換行、softBreak 會變空格，所以這裡自己補換行、把換行照原文保留。
/// 表格用 `NSTextTable` 排成真的表格；解析不出儲存格位置時，才用來源位置把原文切回來照原樣顯示。
/// 網址一律自己補全，不交給解析器。
@MainActor
enum GitLabMarkdown {
    private static let listIndent: CGFloat = 20
    /// 引用左邊那條直線的寬度與直線到文字的距離。
    private static let quoteBarWidth: CGFloat = 3
    private static let quotePadding: CGFloat = 10
    /// `#`、`##` 標題下方的底線（比照 GitLab）與底線上方的留白。
    private static let headingRuleWidth: CGFloat = 1
    private static let headingRulePadding: CGFloat = 4

    /// 標題的層級（1～6），閱讀區依層級換字級（`ReadingType.headingSize`）。
    static let headingLevelKey = NSAttributedString.Key("SplexMarkdownHeadingLevel")

    static func render(
        _ markdown: String, projectURL: URL?, baseURL: URL, projectID: Int? = nil, source: IssueSource = .gitLab
    ) -> NSAttributedString {
        render(prepare(markdown)) {
            resolve($0, projectURL: projectURL, baseURL: baseURL, projectID: projectID, source: source)
        }
    }

    struct Prepared: Sendable {
        fileprivate let text: String
        fileprivate let sourceLines: [String]
        fileprivate let blocks: [Block]?
    }

    static func changedFinalParagraph(from previous: Prepared, to next: Prepared) -> (old: String, new: String)? {
        // Markdown 的文件內參照可能改變前段的連結，因此來源和解析結果都要一致。
        guard let previousBlocks = previous.blocks, let nextBlocks = next.blocks,
              let old = plainFinalParagraph(previousBlocks.last), let new = plainFinalParagraph(nextBlocks.last),
              let before = sourceBeforeFinalParagraph(old, in: previous.text),
              let after = sourceBeforeFinalParagraph(new, in: next.text), before.elementsEqual(after),
              previousBlocks.dropLast() == nextBlocks.dropLast() else { return nil }
        return (old, new)
    }

    private static func plainFinalParagraph(_ block: Block?) -> String? {
        guard let block, block.components == [.paragraph], block.runs.count == 1, let run = block.runs.first,
              run.intent.isEmpty, run.link == nil, run.imageReference == nil,
              run.text.utf16.count <= 4_096 else { return nil }
        return run.text
    }

    private static func sourceBeforeFinalParagraph(_ paragraph: String, in text: String) -> String.UTF8View.SubSequence? {
        let bytes = text.utf8
        guard let end = bytes.lastIndex(where: { $0 != 0x0A && $0 != 0x0D }) else { return nil }
        let body = bytes[...end]
        guard body.suffix(paragraph.utf8.count).elementsEqual(paragraph.utf8) else { return nil }
        return body.dropLast(paragraph.utf8.count)
    }

    nonisolated static func prepare(_ markdown: String, trimOnlyBareWebLinks: Bool = false) -> Prepared {
        let text = removingImageAttributes(from: convertingHTMLImages(in: markdown.replacingOccurrences(of: "\r\n", with: "\n")))
        var options = AttributedString.MarkdownParsingOptions(
            allowsExtendedAttributes: false,
            interpretedSyntax: .full,
            failurePolicy: .returnPartiallyParsedIfPossible
        )
        options.appliesSourcePositionAttributes = true
        let parsed = try? AttributedString(markdown: text, options: options)
        let sourceLines = text.components(separatedBy: "\n")
        let bareLinks = trimOnlyBareWebLinks
            ? BareWebLinkSource(lines: sourceLines, mayContainExplicitLinks: text.contains("[") || text.contains("<"))
            : nil
        let parsedBlocks = parsed.map { blocks(of: $0, bareLinks: bareLinks) }
        return Prepared(text: text, sourceLines: sourceLines, blocks: parsedBlocks)
    }

    static func render(
        _ prepared: Prepared, resolveLink: @escaping (String) -> URL?
    ) -> NSMutableAttributedString {
        guard let blocks = prepared.blocks else {
            return NSMutableAttributedString(string: prepared.text, attributes: [.font: Typography.text])
        }
        let context = RenderContext(
            sourceLines: prepared.sourceLines, resolveLink: resolveLink
        )
        let output = NSMutableAttributedString()
        var markedListItems = Set<Int>()
        var endsWithTable = false
        var previousIsListItem = false
        for block in blocks {
            let structure = Structure(components: block.components)
            let isListItem = structure.listDepth > 0 && !structure.isTable
            // 區塊之間留距離（比照 GitLab），同一份清單的項目之間只留一點，標題前面多留，看得出分段。
            let spacing = structure.isHeading ? headingSpacingBefore
                : (previousIsListItem && isListItem) ? listItemSpacing : blockSpacing
            let isFirst = output.length == 0
            // 表格每一格都自帶段落結尾的換行，接在表格後面的區塊不用再補。
            if !isFirst, !endsWithTable {
                output.append(NSAttributedString(string: "\n", attributes: [.font: Typography.text]))
                setBlockSpacing(spacing, in: output, at: output.length - 1, before: false)
            }
            let start = output.length
            let table = structure.isTable ? self.table(of: block, context: context) : nil
            output.append(table ?? rendered(block, context: context, markedListItems: &markedListItems))
            // 表格後面的區塊：表格最後一格不能加段落間距（會撐高那一格），改在下一段前面加。
            if !isFirst, endsWithTable, output.length > start {
                setBlockSpacing(spacing, in: output, at: start, before: true)
            }
            endsWithTable = table != nil
            previousIsListItem = isListItem
        }
        if endsWithTable {
            output.deleteCharacters(in: NSRange(location: output.length - 1, length: 1))
        }
        fitTableWidths(in: output)
        return output
    }

    /// 區塊之間的距離（段落、清單、表格、分隔線）。
    static let blockSpacing: CGFloat = 10
    /// 同一份清單的項目之間。
    static let listItemSpacing: CGFloat = 2
    /// 標題上方：比一般區塊多，標題才看得出是新的一段的開頭。
    static let headingSpacingBefore: CGFloat = 16

    /// 在 `location` 所在的段落加段落間距（`before` 為 true 時加在前面）。
    /// 表格的格子不動，以免撐高格子；標題底線、分隔線、引用這類掛著 `NSTextBlock` 的段落，
    /// 段落間距會畫在框裡面，改設在 block 的外距。
    private static func setBlockSpacing(_ spacing: CGFloat, in text: NSMutableAttributedString, at location: Int, before: Bool) {
        let paragraph = text.mutableString.paragraphRange(for: NSRange(location: location, length: 0))
        text.enumerateAttribute(.paragraphStyle, in: paragraph) { value, range, _ in
            let base = (value as? NSParagraphStyle) ?? .default
            if let block = base.textBlocks.first {
                guard !(block is NSTextTableBlock) else { return }
                block.setWidth(spacing, type: .absoluteValueType, for: .margin, edge: before ? .minY : .maxY)
                return
            }
            guard let style = base.mutableCopy() as? NSMutableParagraphStyle else { return }
            if before { style.paragraphSpacingBefore = spacing } else { style.paragraphSpacing = spacing }
            text.addAttribute(.paragraphStyle, value: style, range: range)
        }
    }

    /// 把整段掛上 `block`（保留原本的縮排等段落樣式）。
    private static func attach(_ block: NSTextBlock, to text: NSMutableAttributedString) {
        var styled: [(NSRange, NSParagraphStyle)] = []
        text.enumerateAttribute(.paragraphStyle, in: NSRange(location: 0, length: text.length)) { value, range, _ in
            let style = ((value as? NSParagraphStyle) ?? .default).mutableCopy() as? NSMutableParagraphStyle
                ?? NSMutableParagraphStyle()
            style.textBlocks = [block]
            styled.append((range, style))
        }
        for (range, style) in styled { text.addAttribute(.paragraphStyle, value: style, range: range) }
    }

    /// 只有一邊畫線的框：標題與分隔線是下緣，引用是左緣。
    private static func ruleBlock(edge: NSRectEdge, width: CGFloat, color: NSColor, padding: CGFloat) -> NSTextBlock {
        let block = NSTextBlock()
        // 沒設寬度的 NSTextBlock 不畫邊框、外距也不生效（實測），所以撐滿容器。
        block.setValue(100, type: .percentageValueType, for: .width)
        block.setWidth(width, type: .absoluteValueType, for: .border, edge: edge)
        // 只設單邊的顏色不會畫出來；另外三邊寬度是 0，四邊同色也只畫這一邊。
        block.setBorderColor(color)
        block.setWidth(padding, type: .absoluteValueType, for: .padding, edge: edge)
        return block
    }

    /// GitLab 的圖片可以在 `)` 後面接 `{width=900 height=474}`；解析器不認得，會原樣顯示，所以先拿掉。
    /// 只處理 key=value 組成的清單，其他大括號維持原樣。值不含 `=`、組間至少一個空白，避免沒有收尾的 `{` 造成回溯爆炸。
    nonisolated private static func removingImageAttributes(from source: String) -> String {
        source.replacingOccurrences(
            of: #"(!\[[^\]\n]*\]\([^)\n]*\))\{\s*[A-Za-z_-]+=[^\s}=]+(?:\s+[A-Za-z_-]+=[^\s}=]+)*\s*\}"#,
            with: "$1", options: .regularExpression)
    }

    // MARK: - HTML 的 <img>

    /// GitHub 拖圖進 issue 會寫成 `<img width="900" alt="說明" src="網址" />`，解析器把它當文字原樣顯示。
    /// 先改寫成 Markdown 圖片，跟 `![說明](網址)` 一樣變成「[圖片] 說明」連結。
    /// 程式碼區塊與行內程式碼裡的原樣保留；只處理寫在同一行的標籤，沒有 `src` 的不動。
    nonisolated private static func convertingHTMLImages(in source: String) -> String {
        guard source.range(of: "<img", options: .caseInsensitive) != nil else { return source }
        var openFence: CodeFence?
        return source.components(separatedBy: "\n").map { line in
            let fence = CodeFence(line: line)
            if let opened = openFence {
                if let fence, fence.closes(opened) { openFence = nil }
                return line
            }
            if let fence {
                openFence = fence
                return line
            }
            return convertingHTMLImagesOutsideCodeSpans(in: line)
        }.joined(separator: "\n")
    }

    /// ``` 或 ~~~ 開頭的程式碼區塊圍欄（最多縮排 3 格）。
    private struct CodeFence {
        let marker: Character
        let length: Int
        let isBare: Bool

        init?(line: String) {
            let indent = line.prefix { $0 == " " }
            guard indent.count <= 3, let marker = line.dropFirst(indent.count).first, marker == "`" || marker == "~" else { return nil }
            let rest = line.dropFirst(indent.count)
            let length = rest.prefix { $0 == marker }.count
            guard length >= 3 else { return nil }
            self.marker = marker
            self.length = length
            isBare = rest.dropFirst(length).allSatisfy(\.isWhitespace)
        }

        func closes(_ opened: CodeFence) -> Bool {
            marker == opened.marker && length >= opened.length && isBare
        }
    }

    /// 行內程式碼是一串反引號到下一串一樣長的反引號為止；找不到收尾的反引號當一般文字。
    nonisolated private static func convertingHTMLImagesOutsideCodeSpans(in line: String) -> String {
        var output = ""
        var plain = ""
        var index = line.startIndex
        while index < line.endIndex {
            guard line[index] == "`" else {
                plain.append(line[index])
                index = line.index(after: index)
                continue
            }
            let openingEnd = line[index...].firstIndex { $0 != "`" } ?? line.endIndex
            let openingLength = line.distance(from: index, to: openingEnd)
            var search = openingEnd
            var closingEnd: String.Index?
            while let start = line[search...].firstIndex(of: "`") {
                let end = line[start...].firstIndex { $0 != "`" } ?? line.endIndex
                if line.distance(from: start, to: end) == openingLength {
                    closingEnd = end
                    break
                }
                search = end
            }
            if let closingEnd {
                output += replacingHTMLImages(in: plain) + line[index..<closingEnd]
                plain = ""
                index = closingEnd
            } else {
                plain += line[index..<openingEnd]
                index = openingEnd
            }
        }
        return output + replacingHTMLImages(in: plain)
    }

    nonisolated private static let htmlImageTag = try! NSRegularExpression(pattern: #"<img\b[^<>]*>"#, options: .caseInsensitive)
    nonisolated private static let htmlAttribute = try! NSRegularExpression(
        pattern: #"([A-Za-z_:][-A-Za-z0-9_:.]*)\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s"'=<>`]+))"#)

    nonisolated private static func replacingHTMLImages(in text: String) -> String {
        let source = text as NSString
        let output = NSMutableString(string: text)
        // 從後面往前換，前面標籤的位置才不會跑掉。
        for match in htmlImageTag.matches(in: text, range: NSRange(location: 0, length: source.length)).reversed() {
            let attributes = htmlAttributes(in: source.substring(with: match.range))
            guard let src = attributes["src"]?.trimmingCharacters(in: .whitespaces), !src.isEmpty else { continue }
            output.replaceCharacters(in: match.range, with: "![\(markdownEscaped(attributes["alt"] ?? ""))](<\(src)>)")
        }
        return output as String
    }

    nonisolated private static func htmlAttributes(in tag: String) -> [String: String] {
        let source = tag as NSString
        var attributes: [String: String] = [:]
        for match in htmlAttribute.matches(in: tag, range: NSRange(location: 0, length: source.length)) {
            let name = source.substring(with: match.range(at: 1)).lowercased()
            let value = (2...4).lazy.map { match.range(at: $0) }.first { $0.location != NSNotFound }.map(source.substring) ?? ""
            if attributes[name] == nil { attributes[name] = value }
        }
        return attributes
    }

    /// 說明文字裡的標點加反斜線，避免 `]`、`*` 之類被當成語法；`&`、`#`、`;` 不動，`&amp;` 這類實體交給解析器還原。
    nonisolated private static func markdownEscaped(_ text: String) -> String {
        var output = ""
        for character in text {
            if character.isASCII, character.isPunctuation || character.isSymbol, !"&#;".contains(character) {
                output.append("\\")
            }
            output.append(character)
        }
        return output
    }

    /// 根相對連結以網頁根網址為基準，其他相對連結以專案網址為基準。
    /// `/uploads/` 是 GitLab 專案附件的寫法，GitHub 沒有這條規則。知道專案 id 時照 GitLab 自己渲染的網址
    /// `<網站>/-/project/<id>/uploads/...`（GitLab 19.5 的 `/api/v4/markdown` 實測；`<專案>/-/uploads/...` 在網頁上是錯誤連結）；
    /// 不知道時退回 `<專案>/-/uploads/...`（舊路由 `<專案>/uploads/...` 在 GitLab 19 已移除）。
    static func resolve(
        _ reference: String, projectURL: URL?, baseURL: URL, projectID: Int? = nil, source: IssueSource = .gitLab
    ) -> URL? {
        guard !reference.isEmpty else { return nil }
        if let absolute = url(from: reference), absolute.scheme != nil { return absolute }
        let isUpload = source == .gitLab && reference.hasPrefix("/uploads/")
        let isRootRelative = reference.hasPrefix("/")
        if isUpload, let projectID {
            return url(from: trimmingTrailingSlashes(baseURL) + "/-/project/\(projectID)" + reference)
        }
        let anchor = (isRootRelative && !isUpload) ? baseURL : (projectURL ?? baseURL)
        let prefix = trimmingTrailingSlashes(anchor)
        if isUpload { return url(from: prefix + "/-" + reference) }
        return url(from: isRootRelative ? prefix + reference : prefix + "/" + reference)
    }

    private static func trimmingTrailingSlashes(_ url: URL) -> String {
        var text = url.absoluteString
        while text.hasSuffix("/") { text.removeLast() }
        return text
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
        let resolveLink: (String) -> URL?
    }

    fileprivate struct InlineRun: Equatable, Sendable {
        let text: String
        let intent: InlinePresentationIntent
        let link: String?
        let imageReference: String?
        let sourcePosition: AttributedString.MarkdownSourcePosition?
        let tableCell: TableCellPosition?
    }

    /// 儲存格所在的列（以列的 identity 區分，標題列另外標記）與欄。
    fileprivate struct TableCellPosition: Equatable, Sendable {
        let rowIdentity: Int
        let isHeader: Bool
        let column: Int
    }

    fileprivate struct Block: Equatable, Sendable {
        let key: Int
        let components: [PresentationIntent.Kind]
        let listItemIdentities: [Int]
        var runs: [InlineRun] = []
    }

    nonisolated private static func blocks(of text: AttributedString, bareLinks: BareWebLinkSource?) -> [Block] {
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
            let whole = InlineRun(
                text: String(text[run.range].characters),
                intent: run.inlinePresentationIntent ?? [],
                link: run.link?.absoluteString,
                imageReference: run.imageURL?.absoluteString,
                sourcePosition: run.markdownSourcePosition,
                tableCell: tableCellPosition(in: components)
            )
            blocks[blocks.count - 1].runs.append(
                contentsOf: splittingAutolink(whole, bareLinks: bareLinks))
        }
        return blocks
    }

    /// 中文裡直接貼的網址，解析器會把後面緊接的「。合併等使用者確認。」一起算進連結（GFM 只在空白處斷開）。
    /// 比照 GitLab，自動連結（顯示的字就是網址本身）停在第一個全形標點或中日韓文字之前，後面當一般文字。
    /// 自己寫的 `[文字](網址)` 顯示的字跟網址不同，不受影響。
    nonisolated private static func splittingAutolink(_ run: InlineRun, bareLinks: BareWebLinkSource?) -> [InlineRun] {
        guard let link = run.link, run.imageReference == nil,
              (link.removingPercentEncoding ?? link) == run.text,
              let cut = run.text.firstIndex(where: endsAutolink), cut > run.text.startIndex
        else { return [run] }
        if let bareLinks {
            let scheme = URL(string: link)?.scheme?.lowercased()
            guard (scheme == "http" || scheme == "https"), bareLinks.contains(run) else { return [run] }
        }
        let url = String(run.text[..<cut])
        let rest = String(run.text[cut...])
        return [
            InlineRun(text: url, intent: run.intent, link: url, imageReference: nil,
                      sourcePosition: run.sourcePosition, tableCell: run.tableCell),
            InlineRun(text: rest, intent: run.intent, link: nil, imageReference: nil,
                      sourcePosition: run.sourcePosition, tableCell: run.tableCell),
        ]
    }

    private struct BareWebLinkSource {
        let lines: [String]
        let mayContainExplicitLinks: Bool

        nonisolated func contains(_ run: InlineRun) -> Bool {
            // 表格裡的裸網址和跨行的手寫連結可能沒有來源位置，有歧義時保留完整目標。
            guard let position = run.sourcePosition else { return !mayContainExplicitLinks }
            guard lines.indices.contains(position.startLine - 1), position.startColumn > 0 else { return false }
            let bytes = lines[position.startLine - 1].utf8
            // GFM 補的裸網址把來源位置標在網址前一個位元組。手寫連結的標記也可能在此。
            let prefix = bytes.prefix(position.startColumn - 1)
            return prefix.last != UInt8(ascii: "[") && prefix.last != UInt8(ascii: "<")
                && bytes.dropFirst(position.startColumn).starts(with: run.text.utf8)
        }
    }

    /// 全形標點與符號（U+3000–303F、U+FF00–FFEF）、中日韓文字（漢字、假名、諺文）。
    nonisolated private static func endsAutolink(_ character: Character) -> Bool {
        character.unicodeScalars.contains { scalar in
            let value = scalar.value
            return scalar.properties.isIdeographic
                || (0x3000...0x303F).contains(value) || (0xFF00...0xFFEF).contains(value)
                || (0x3040...0x30FF).contains(value) || (0xAC00...0xD7AF).contains(value)
        }
    }

    /// `components` 由內往外排：先遇到儲存格，再遇到它所在的列。
    nonisolated private static func tableCellPosition(in components: [PresentationIntent.IntentType]) -> TableCellPosition? {
        var column: Int?
        for component in components {
            switch component.kind {
            case .tableCell(let columnIndex):
                column = columnIndex
            case .tableHeaderRow:
                return column.map { TableCellPosition(rowIdentity: component.identity, isHeader: true, column: $0) }
            case .tableRow:
                return column.map { TableCellPosition(rowIdentity: component.identity, isHeader: false, column: $0) }
            default:
                break
            }
        }
        return nil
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

        if structure.isThematicBreak {
            // 解析器把 `---` 變成一個「⸻」字元；改成一段空白，畫在框的下緣，就是一條橫線。
            output.append(NSAttributedString(string: " ", attributes: [.font: Typography.text]))
            attach(ruleBlock(edge: .maxY, width: headingRuleWidth, color: .separatorColor, padding: 0), to: output)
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
        output.append(inlineContent(of: block.runs, baseFont: baseFont, color: color, structure: structure, context: context))

        // 程式碼區塊與原始 HTML 區塊的文字自帶結尾換行，區塊分隔已經會補，這裡去掉避免多一個空行。
        if output.string.hasSuffix("\n") {
            output.deleteCharacters(in: NSRange(location: output.length - 1, length: 1))
        }
        applyParagraphStyles(to: output, structure: structure, hasMarker: hasMarker)
        if structure.isHeading {
            output.addAttribute(headingLevelKey, value: structure.headingLevel, range: NSRange(location: 0, length: output.length))
            if structure.headingLevel <= 2 {
                attach(ruleBlock(edge: .maxY, width: headingRuleWidth, color: .separatorColor, padding: headingRulePadding), to: output)
            }
        } else if structure.quoteDepth > 0 {
            attach(ruleBlock(edge: .minX, width: quoteBarWidth, color: .tertiaryLabelColor, padding: quotePadding), to: output)
        }
        return output
    }

    private static func inlineContent(
        of runs: [InlineRun],
        baseFont: NSFont,
        color: NSColor,
        structure: Structure,
        context: RenderContext
    ) -> NSMutableAttributedString {
        let output = NSMutableAttributedString()
        var index = 0
        while index < runs.count {
            let run = runs[index]
            if let imageReference = run.imageReference {
                var altText = run.text
                while index + 1 < runs.count, runs[index + 1].imageReference == imageReference {
                    index += 1
                    altText += runs[index].text
                }
                output.append(imageLink(altText: altText, reference: imageReference, font: baseFont, color: color, context: context))
            } else {
                output.append(inline(run, baseFont: baseFont, color: color, structure: structure, context: context))
            }
            index += 1
        }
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
            attributes[.backgroundColor] = subtleBackground
        }
        if let link = run.link, let url = context.resolveLink(link) {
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
        let url = context.resolveLink(reference)
        let trimmedAlt = altText.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasAlt = !trimmedAlt.isEmpty && trimmedAlt != "\u{FFFC}"
        let name = hasAlt ? trimmedAlt : (url?.lastPathComponent ?? reference)
        var attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
        if let url { attributes[.link] = url }
        return NSAttributedString(string: "[圖片] " + name, attributes: attributes)
    }

    // MARK: - 表格

    // 比照 GitLab 的表格：格內留白大一點，讀起來不擠。
    static let cellHorizontalPadding: CGFloat = 12
    static let cellVerticalPadding: CGFloat = 8
    private static let cellBorderWidth: CGFloat = 0.5

    private static var subtleBackground: NSColor {
        NSColor.quaternaryLabelColor.withAlphaComponent(NSColor.quaternaryLabelColor.alphaComponent / 2)
    }

    /// 表格撐滿容器寬度（比照 GitLab）；各欄寬度依該欄最寬的儲存格分配，內容多的欄分到的多。
    /// `NSTextTable` 沒設欄寬時各欄平分，短欄被拉開、長內容反而被擠到換行；給每格一個百分比，
    /// 自動排版會照比例把多出來的寬度分給各欄，容器變窄時各欄等比例縮小、在格內換行。
    /// 寬度跟著字型走，所以換字級後（閱讀區）要再呼叫一次。
    static func fitTableWidths(in text: NSAttributedString) {
        var columnWidths: [ObjectIdentifier: (table: NSTextTable, widths: [CGFloat])] = [:]
        var cells: [NSTextTableBlock] = []
        let string = text.string as NSString
        text.enumerateAttribute(.paragraphStyle, in: NSRange(location: 0, length: text.length)) { value, range, _ in
            guard let cell = (value as? NSParagraphStyle)?.textBlocks.first as? NSTextTableBlock else { return }
            cells.append(cell)
            var contentRange = range
            while contentRange.length > 0, string.character(at: NSMaxRange(contentRange) - 1) == 0x0A {
                contentRange.length -= 1
            }
            let width = ceil(text.attributedSubstring(from: contentRange).size().width)
            let key = ObjectIdentifier(cell.table)
            var entry = columnWidths[key] ?? (cell.table, Array(repeating: 0, count: cell.table.numberOfColumns))
            if cell.startingColumn < entry.widths.count {
                entry.widths[cell.startingColumn] = max(entry.widths[cell.startingColumn], width)
            }
            columnWidths[key] = entry
        }
        var shares: [ObjectIdentifier: [CGFloat]] = [:]
        for (key, entry) in columnWidths {
            // 各欄依內容比例分到 100%：加總不到 100% 時，自動排版不會把多出來的寬度分出去，表格就撐不滿。
            // 內容各加 2pt 餘裕，避免四捨五入後剛好被擠到換行。
            let contents = entry.widths.map { $0 + 2 }
            let total = max(contents.reduce(0, +), 1)
            entry.table.setValue(100, type: .percentageValueType, for: .width)
            shares[key] = contents.map { $0 / total * 100 }
        }
        for cell in cells {
            guard let share = shares[ObjectIdentifier(cell.table)], cell.startingColumn < share.count else { continue }
            cell.setValue(share[cell.startingColumn], type: .percentageValueType, for: .width)
        }
    }

    private struct TableRow {
        let identity: Int
        let isHeader: Bool
        var cells: [Int: [InlineRun]] = [:]
    }

    /// 每一格是一個以換行結尾的段落，段落樣式掛著指向同一個 `NSTextTable` 的 `NSTextTableBlock`。
    /// 空白格放一個空格，讓每一格都有自己的段落，欄位才不會錯位。
    /// 任何一段解析不出儲存格位置就回傳 nil，交給 `rendered` 照原文顯示。
    private static func table(of block: Block, context: RenderContext) -> NSAttributedString? {
        var rows: [TableRow] = []
        for run in block.runs {
            guard let cell = run.tableCell else { return nil }
            if rows.last?.identity != cell.rowIdentity {
                rows.append(TableRow(identity: cell.rowIdentity, isHeader: cell.isHeader))
            }
            rows[rows.count - 1].cells[cell.column, default: []].append(run)
        }
        let alignments = columnAlignments(of: block)
        let widestRow = rows.compactMap { $0.cells.keys.max() }.max().map { $0 + 1 } ?? 0
        let columnCount = max(alignments.count, widestRow)
        guard !rows.isEmpty, columnCount > 0 else { return nil }

        let table = NSTextTable()
        table.numberOfColumns = columnCount
        table.layoutAlgorithm = .automaticLayoutAlgorithm
        table.collapsesBorders = true
        table.hidesEmptyCells = false

        let output = NSMutableAttributedString()
        for (rowIndex, row) in rows.enumerated() {
            let baseFont = row.isHeader ? Typography.textEmphasized : Typography.text
            for column in 0..<columnCount {
                let content = inlineContent(
                    of: row.cells[column] ?? [], baseFont: baseFont, color: .labelColor,
                    structure: Structure(components: []), context: context)
                // 格內的換行會被當成下一格的開頭，一律換成空格。
                content.mutableString.replaceOccurrences(
                    of: "\n", with: " ", options: [], range: NSRange(location: 0, length: content.length))
                if content.length == 0 {
                    content.append(NSAttributedString(string: " ", attributes: [.font: baseFont]))
                }
                content.append(NSAttributedString(string: "\n", attributes: [.font: baseFont]))
                let style = NSMutableParagraphStyle()
                style.textBlocks = [cellBlock(table: table, row: rowIndex, column: column, isHeader: row.isHeader)]
                style.alignment = column < alignments.count ? alignments[column] : .left
                content.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: content.length))
                output.append(content)
            }
        }
        return output
    }

    private static func cellBlock(table: NSTextTable, row: Int, column: Int, isHeader: Bool) -> NSTextTableBlock {
        let cell = NSTextTableBlock(table: table, startingRow: row, rowSpan: 1, startingColumn: column, columnSpan: 1)
        cell.setBorderColor(.separatorColor)
        cell.setWidth(cellBorderWidth, type: .absoluteValueType, for: .border)
        for edge in [NSRectEdge.minY, .maxY] {
            cell.setWidth(cellVerticalPadding, type: .absoluteValueType, for: .padding, edge: edge)
        }
        for edge in [NSRectEdge.minX, .maxX] {
            cell.setWidth(cellHorizontalPadding, type: .absoluteValueType, for: .padding, edge: edge)
        }
        if isHeader { cell.backgroundColor = .quaternaryLabelColor }
        return cell
    }

    private static func columnAlignments(of block: Block) -> [NSTextAlignment] {
        for kind in block.components {
            guard case .table(let columns) = kind else { continue }
            return columns.map { column in
                switch column.alignment {
                case .center: return .center
                case .right: return .right
                default: return .left
                }
            }
        }
        return []
    }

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
        var headingLevel = 0
        var isThematicBreak = false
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
                case .header(let level):
                    isHeading = true
                    headingLevel = level
                case .thematicBreak: isThematicBreak = true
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
            // 巢狀的無序清單換成空心圓，一眼看得出是第二層。
            if listMarker == "•", listDepth >= 2 { listMarker = "◦" }
        }
    }

    /// 換行會讓 NSTextView 當成新段落，所以逐行設定：只有帶項目符號的那一行用懸掛縮排，
    /// 其餘行（項目內的換行、第二個段落）都對齊項目文字。
    private static func applyParagraphStyles(to text: NSMutableAttributedString, structure: Structure, hasMarker: Bool) {
        guard structure.listDepth > 0 || structure.quoteDepth > 0 else { return }
        // 引用的縮排由左邊直線的框（`quotePadding`）負責，這裡只算清單的縮排。
        let quoteOffset: CGFloat = 0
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
