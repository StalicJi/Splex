import AppKit

/// 把 GitLab 的 Markdown 轉成詳細內容用的 `NSAttributedString`。
///
/// 解析結果的區塊之間沒有換行、softBreak 會變空格，所以這裡自己補換行、把換行照原文保留。
/// 表格用 `NSTextTable` 排成真的表格；解析不出儲存格位置時，才用來源位置把原文切回來照原樣顯示。
/// 網址一律自己補全，不交給解析器。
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
        var endsWithTable = false
        var previousIsListItem = false
        for block in blocks(of: parsed) {
            let structure = Structure(components: block.components)
            let isListItem = structure.listDepth > 0 && !structure.isTable
            // 同一份清單的項目之間不加，其他區塊（段落、標題、清單、表格）之間留一點距離，不然會黏在一起。
            let separatesBlocks = output.length > 0 && !(previousIsListItem && isListItem)
            // 表格每一格都自帶段落結尾的換行，接在表格後面的區塊不用再補。
            if output.length > 0, !endsWithTable {
                output.append(NSAttributedString(string: "\n", attributes: [.font: Typography.text]))
                if separatesBlocks { setBlockSpacing(in: output, at: output.length - 1, before: false) }
            }
            let start = output.length
            let table = structure.isTable ? self.table(of: block, context: context) : nil
            output.append(table ?? rendered(block, context: context, markedListItems: &markedListItems))
            // 表格後面的區塊：表格最後一格不能加段落間距（會撐高那一格），改在下一段前面加。
            if separatesBlocks, endsWithTable, output.length > start {
                setBlockSpacing(in: output, at: start, before: true)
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

    /// 區塊之間的距離。
    static let blockSpacing: CGFloat = 6

    /// 在 `location` 所在的段落加段落間距（`before` 為 true 時加在前面）；表格的格子不動，以免撐高格子。
    private static func setBlockSpacing(in text: NSMutableAttributedString, at location: Int, before: Bool) {
        let paragraph = (text.string as NSString).paragraphRange(for: NSRange(location: location, length: 0))
        text.enumerateAttribute(.paragraphStyle, in: paragraph) { value, range, _ in
            let base = (value as? NSParagraphStyle) ?? .default
            guard base.textBlocks.isEmpty, let style = base.mutableCopy() as? NSMutableParagraphStyle else { return }
            if before { style.paragraphSpacingBefore = blockSpacing } else { style.paragraphSpacing = blockSpacing }
            text.addAttribute(.paragraphStyle, value: style, range: range)
        }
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
        let tableCell: TableCellPosition?
    }

    /// 儲存格所在的列（以列的 identity 區分，標題列另外標記）與欄。
    private struct TableCellPosition {
        let rowIdentity: Int
        let isHeader: Bool
        let column: Int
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
                sourcePosition: run.markdownSourcePosition,
                tableCell: tableCellPosition(in: components)
            ))
        }
        return blocks
    }

    /// `components` 由內往外排：先遇到儲存格，再遇到它所在的列。
    private static func tableCellPosition(in components: [PresentationIntent.IntentType]) -> TableCellPosition? {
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

    private static let cellHorizontalPadding: CGFloat = 8
    private static let cellVerticalPadding: CGFloat = 4
    private static let cellBorderWidth: CGFloat = 0.5

    private static var subtleBackground: NSColor {
        NSColor.quaternaryLabelColor.withAlphaComponent(NSColor.quaternaryLabelColor.alphaComponent / 2)
    }

    /// 依每欄最寬的儲存格設定表格寬度，最寬到容器的 100%；各格寬度是所在欄佔整張表的百分比。
    /// `NSTextTable` 沒設寬度時會撐滿容器、各欄平分，短表格被拉開、長內容反而被擠到換行；
    /// 用百分比，容器夠寬時每欄剛好放得下，容器變窄時各欄等比例縮小、在格內換行。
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
            // 格寬的百分比只算內容，留白與框線另外加在外面，所以表格總寬＝各欄內容＋每欄的留白與框線。
            // 內容各加 2pt 餘裕，避免四捨五入後剛好被擠到換行。
            let contents = entry.widths.map { $0 + 2 }
            let chrome = (cellHorizontalPadding * 2 + cellBorderWidth) * CGFloat(contents.count) + cellBorderWidth
            let total = contents.reduce(0, +) + chrome
            entry.table.setValue(total, type: .absoluteValueType, for: .width)
            entry.table.setValue(100, type: .percentageValueType, for: .maximumWidth)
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
