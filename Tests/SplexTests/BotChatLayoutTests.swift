import AppKit
import os
import XCTest
@testable import Splex

@MainActor
final class BotChatLayoutTests: XCTestCase {
    static let sample = """
    # 檢查結果
    ## API 行為
    ### 邊界條件
    - **邊界**與*錯誤處理*
      - `Swift` 與 AppKit

    > 核對縮排與選取。

    ```swift
    let value = 1

    print(value)
    ```

    | 項目 | 狀態 |
    | --- | --- |
    | 單元測試 | 通過 |
    """

    private static let timingSample = """
    # 檢查結果
    - **邊界**
    - `Swift`

    ```swift
    let value = 1

    print(value)
    ```

    | 項目 | 狀態 |
    | --- | --- |
    | 單元測試 | 通過 |
    """

    func testReplyRendersMarkdownWhilePromptStaysPlain() throws {
        let (host, _) = try openHistory(count: 1)
        let history = try XCTUnwrap(host.botChat?.history.documentView)
        XCTAssertTrue(botViews(NSTextField.self, in: history).contains { $0.stringValue == "**原文 1**" })
        let text = botViews(NSTextView.self, in: history).map(\.string).joined()
        XCTAssertTrue(text.contains("檢查結果"))
        XCTAssertTrue(text.contains("print(value)"))
        XCTAssertFalse(text.contains("**"))
        XCTAssertFalse(text.contains("```"))
        XCTAssertFalse(text.contains("| --- |"))
    }

    func testLongHistoryTiming() async throws {
        let clock = ContinuousClock()
        let start = clock.now
        let (host, fixture) = try openHistory(count: 300, reply: Self.timingSample)
        let opened = clock.now
        let chat = try XCTUnwrap(host.botChat)
        let bot = try XCTUnwrap(chat.botID)
        XCTAssertEqual(chat.markdownParseCount, 300)
        let beforeAppend = chat.heightMeasurementCount
        try fixture.center.send("新增一則", to: bot)
        let appended = clock.now
        XCTAssertLessThanOrEqual(chat.heightMeasurementCount - beforeAppend, 2)
        XCTAssertEqual(chat.markdownParseCount, 300)
        let beforeUpdate = chat.heightMeasurementCount
        let runner = try await fixture.runner(0)
        defer { runner.finish(.stopped) }
        try runner.reply(Self.timingSample)
        let updated = await botEventually { fixture.center.messages(in: BotSelection.bot(bot).conversation).last?.state == .completed }
        XCTAssertTrue(updated)
        XCTAssertGreaterThan(chat.heightMeasurementCount - beforeUpdate, 0)
        XCTAssertLessThanOrEqual(chat.heightMeasurementCount - beforeUpdate, 2)
        let row = try XCTUnwrap(botViews(BotChatHistoryRow.self, in: chat.history.documentView).last)
        XCTAssertGreaterThanOrEqual(row.bounds.height, ceil(row.stack.fittingSize.height))
        XCTAssertEqual(chat.markdownParseCount, 301)
        let beforeResize = clock.now
        host.window?.setContentSize(NSSize(width: 790, height: 480))
        host.window?.contentView?.layoutSubtreeIfNeeded()
        func milliseconds(_ duration: Duration) -> Double {
            Double(duration.components.seconds) * 1000 + Double(duration.components.attoseconds) / 1e15
        }
        let resized = clock.now
        XCTAssertEqual(chat.markdownParseCount, 301)
        let other = try fixture.createBot("另一位")
        host.showBot(other.id)
        host.showBot(bot)
        XCTAssertEqual(chat.markdownParseCount, 602)
        let base = try XCTUnwrap(URL(string: "splex-unresolved://bot"))
        let parseStart = clock.now
        for _ in 0..<300 { _ = GitLabMarkdown.render(Self.timingSample, projectURL: nil, baseURL: base) }
        print("BotChat 300：開啟 \(milliseconds(start.duration(to: opened))) ms，加一則 \(milliseconds(opened.duration(to: appended))) ms，改寬 \(milliseconds(beforeResize.duration(to: resized))) ms，Markdown 解析 \(milliseconds(parseStart.duration(to: clock.now))) ms")
    }

    private func openHistory(count: Int, reply: String = sample, duplicate: Bool = false) throws -> (MainWindowController, BotCenterFixture) {
        let fixture = try BotCenterFixture()
        let bot = try fixture.createBot()
        var document = BotDocument()
        document.bots = [bot]
        document.conversations[bot.directConversationID] = (1...count).map {
            var turn = fixture.message(bot, content: "**原文 \($0)**")
            turn.reply = reply
            return turn
        }
        if duplicate { document.conversations[bot.directConversationID] = Array(repeating: fixture.message(bot), count: count) }
        try fixture.repository.save(document)
        fixture.center = fixture.makeCenter()
        let host = try botTestWindow(center: fixture.center)
        host.controller.showBot(bot.id)
        host.window.contentView?.layoutSubtreeIfNeeded()
        return (host.controller, fixture)
    }
}

extension BotChatLayoutTests {
    func testCodeFramesAndTablesFitAtBothWidths() throws {
        let fixture = try BotCenterFixture()
        let chat = BotChatView(center: fixture.center)
        let quote = "> 引用\n>\n> ```\n> code\n> ```"
        let drafts = [Self.sample, "```swift\nlet a = 1\n\nprint(a)\n```", "| 欄一 | 欄二 |\n| --- | --- |\n| 第一 | 第二 |",
                      "```\n第一\n```\n```\n第二\n```", "```swift\n最後一行", "一般文字", quote]
        for width: CGFloat in [680, 320] {
            for (markdown, codeCount) in zip(drafts, [1, 1, 0, 2, 1, 0, 1]) {
                let body = BotReplyText(markdown: markdown, delegate: chat)
                body.setFrameSize(NSSize(width: width, height: 300))
                body.measure(width: width)
                body.layoutSubtreeIfNeeded()
                let text = body.textView
                XCTAssertFalse(text.string.contains("```"))
                let layout = try XCTUnwrap(text.layoutManager)
                let container = try XCTUnwrap(text.textContainer)
                let last = layout.lineFragmentRect(forGlyphAt: layout.numberOfGlyphs - 1, effectiveRange: nil)
                XCTAssertLessThanOrEqual(last.maxY, text.bounds.height + 0.5, markdown)
                let frames = body.codeFrames()
                XCTAssertEqual(frames.count, codeCount, markdown)
                for frame in frames { XCTAssertLessThanOrEqual(frame.maxY, text.bounds.height) }
                if frames.count == 2 { XCTAssertLessThan(frames[0].maxY, frames[1].minY) }
                if markdown == quote {
                    let frame = try XCTUnwrap(frames.first)
                    let offset = (text.string as NSString).range(of: "code").location
                    let index = layout.glyphIndexForCharacter(at: offset)
                    let font = try XCTUnwrap(text.textStorage?.attribute(.font, at: offset, effectiveRange: nil) as? NSFont)
                    let baseline = last.minY + layout.location(forGlyphAt: index).y + text.textContainerOrigin.y
                    XCTAssertGreaterThan(frame.minX, Spacing.small)
                    XCTAssertEqual(baseline - font.ascender - frame.minY, frame.maxY - baseline + font.descender, accuracy: 1)
                }
                if markdown.contains("欄二") {
                    let index = (text.string as NSString).range(of: "欄二").location
                    let style = text.textStorage?.attribute(.paragraphStyle, at: index, effectiveRange: nil) as? NSParagraphStyle
                    XCTAssertEqual((style?.textBlocks.first as? NSTextTableBlock)?.startingColumn, 1)
                }
                if markdown == Self.sample {
                    let range = (text.string as NSString).range(of: "let value")
                    let font = text.textStorage?.attribute(.font, at: range.location, effectiveRange: nil) as? NSFont
                    XCTAssertTrue(font?.fontDescriptor.symbolicTraits.contains(.monoSpace) == true)
                    let inline = (text.string as NSString).range(of: "Swift").location
                    XCTAssertEqual(text.textStorage?.attribute(.backgroundColor, at: inline, effectiveRange: nil) as? NSColor, .clear)
                }
            }
        }
    }

    func testOnlyWebLinksReachOpenerInMainWindow() throws {
        ChatNetworkTrap.requests.withLock { $0 = 0 }
        XCTAssertTrue(URLProtocol.registerClass(ChatNetworkTrap.self))
        defer { URLProtocol.unregisterClass(ChatNetworkTrap.self) }
        let markdown = """
        [網頁](http://example.invalid/) [安全](https://example.invalid/) https://example.invalid/bare。後文
        [相對](README.md) [絕對](/etc/passwd) [主機](//example.invalid/x) [定位](#top)
        [檔案](file:///tmp/test) [腳本](javascript:run) [編輯器](vscode:open) [郵件](mailto:test@example.invalid)
        [大寫](HTTPS://example.invalid/upper)
        ![遠端](https://example.invalid/image.png) ![本機](image.png)
        <img src="https://example.invalid/html.png" alt="圖示">
        """
        let (host, _) = try openHistory(count: 1, reply: markdown)
        let chat = try XCTUnwrap(host.botChat)
        let view = try XCTUnwrap(botViews(GitLabTextView.self, in: chat.history.documentView).first)
        let storage = try XCTUnwrap(view.textStorage)
        let range = NSRange(location: 0, length: storage.length)
        var opened: [String] = []
        var links: [String] = []
        chat.openURL = { opened.append($0.absoluteString) }
        storage.enumerateAttribute(.attachment, in: range) { value, _, _ in XCTAssertNil(value) }
        storage.enumerateAttribute(.link, in: range) { value, range, _ in
            if let url = value as? URL {
                links.append((storage.string as NSString).substring(with: range))
                view.clicked(onLink: url, at: range.location)
            }
        }
        XCTAssertEqual(links, ["網頁", "安全", "https://example.invalid/bare", "大寫", "[圖片] 遠端", "[圖片] 圖示"])
        XCTAssertEqual(opened.map { URL(string: $0)?.scheme?.lowercased() }, ["http", "https", "https", "https", "https", "https"])
        XCTAssertTrue(storage.string.contains("[圖片] 本機"))
        view.clicked(onLink: URL(fileURLWithPath: "/tmp/test"), at: 0)
        XCTAssertEqual(opened.count, 6)
        XCTAssertEqual(ChatNetworkTrap.requests.withLock { $0 }, 0)
    }
}

private final class ChatNetworkTrap: URLProtocol, @unchecked Sendable {
    static let requests = OSAllocatedUnfairLock(initialState: 0)
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        Self.requests.withLock { $0 += 1 }
        client?.urlProtocol(self, didFailWithError: URLError(.resourceUnavailable))
    }
    override func stopLoading() {}
}

extension BotChatLayoutTests {
    func testGroupChatSnapshotsAndAlignment() async throws {
        let fixture = try await BotWorkFixture()
        try fixture.coordinator.send("@總監 請在 README 新增安裝說明，並檢查 Markdown。", in: fixture.group.id)
        try await fixture.runner(0).finish(reply: BotLeadReply(
            reply: "我會請主程補上 `README.md` 的安裝說明，完成後再核對差異。", remember: "", work: nil, plans: []))
        try await fixture.wait { fixture.center.messages(in: fixture.group.conversationID).last?.state == .completed }
        try fixture.coordinator.send("@主程 請摘要已完成的變更。", in: fixture.group.id)
        try await fixture.runner(1).reply("""
        已補上安裝說明。

        ```text
        + 依快速開始的步驟安裝
        ```

        - 文件連結已核對
        - 只有 `README.md` 變更
        """)
        try await fixture.wait { fixture.center.messages(in: fixture.group.conversationID).last?.state == .completed }
        let brief = BotWorkBrief(title: "在 README.md 補上安裝說明", items: ["新增一行安裝說明", "核對文件連結"])
        let work = BotWork(id: BotWorkID(), groupID: fixture.group.id, brief: brief, createdAt: Date(),
                           state: .awaitingDecision, nextStep: .develop, rounds: [BotWorkTestSupport.round()])
        fixture.center.updateWorks({ $0.append(work) },
                                   notice: (fixture.group, work.id, .init(kind: .approved, text: "審查已通過")))
        let host = try groupWindow(fixture)
        let window = try XCTUnwrap(host.window)
        let groupButton = try XCTUnwrap(botViews(NSButton.self, in: window.contentView).first {
            $0.accessibilityLabel()?.hasPrefix(fixture.group.name + "，") == true
        })
        groupButton.performClick(nil)
        let chat = try XCTUnwrap(host.botChat)
        try botButton("看工作", in: chat.history.documentView).performClick(nil)
        let root = try XCTUnwrap(window.contentView)
        for (appearance, style) in [(NSAppearance.Name.darkAqua, "dark"), (.aqua, "light")] {
            window.appearance = NSAppearance(named: appearance)
            window.effectiveAppearance.performAsCurrentDrawingAppearance {
                for foreground in [NSColor.labelColor, BotChatColors.secondary, TechAccent.text] {
                    XCTAssertGreaterThanOrEqual(foreground.composited(over: Chrome.panel).contrastRatio(with: Chrome.panel), 4.5)
                }
            }
            for (width, key) in [(CGFloat(1180), "1180"), (window.minSize.width, "min")] {
                window.setContentSize(NSSize(width: width, height: 720))
                root.layoutSubtreeIfNeeded()
                let rows = botViews(BotChatHistoryRow.self, in: chat.history.documentView)
                let row = try XCTUnwrap(rows.first)
                let avatar = try XCTUnwrap(botViews(BotGroupAvatar.self, in: chat).first)
                let header = try XCTUnwrap(avatar.superview?.superview)
                let icon = header.convert(avatar.bounds, from: avatar)
                XCTAssertEqual(icon.midY, header.bounds.midY, accuracy: 0.5)
                XCTAssertGreaterThanOrEqual(icon.minY, Spacing.tight - 0.5)
                let body = try XCTUnwrap(botViews(GitLabTextView.self, in: row).first)
                let bubble = try XCTUnwrap(botViews(NSBox.self, in: row).first)
                let reply = try botButton("回覆", in: row)
                XCTAssertEqual(row.convert(body.bounds, from: body).minX, 0, accuracy: 1)
                XCTAssertEqual(row.convert(bubble.bounds, from: bubble).maxX, row.bounds.width, accuracy: 1)
                XCTAssertLessThanOrEqual(bubble.bounds.width, row.bounds.width * 0.78 + 1)
                XCTAssertEqual(row.frame.midX, try XCTUnwrap(row.superview).bounds.midX, accuracy: 1)
                XCTAssertLessThanOrEqual(row.bounds.width, 680)
                XCTAssertLessThanOrEqual(row.convert(reply.bounds, from: reply).maxX, row.bounds.width + 1)
                XCTAssertTrue(botViews(NSTextField.self, in: row).contains { $0.stringValue == "負責人" })
                XCTAssertEqual(botViews(BotAvatar.self, in: row).map { $0.bounds.width }, [24])
                XCTAssertEqual(root.bounds.width, width, accuracy: 1)
                try captureGroupUI(root, as: "chat-\(key)-\(style)")
            }
        }
    }

    func testDirectAndMarkdownSnapshots() throws {
        let (host, _) = try openHistory(count: 1)
        let window = try XCTUnwrap(host.window)
        let chat = try XCTUnwrap(host.botChat)
        let row = try XCTUnwrap(botViews(BotChatHistoryRow.self, in: chat.history.documentView).first)
        XCTAssertTrue(botViews(NSButton.self, in: row).allSatisfy { $0.title != "回覆" })
        XCTAssertTrue(botViews(NSTextField.self, in: row).allSatisfy { $0.stringValue != "負責人" && $0.stringValue != "開發者" })
        window.appearance = NSAppearance(named: .darkAqua)
        try captureGroupUI(try XCTUnwrap(window.contentView), as: "chat-direct-dark")
        let offscreen = NSWindow(contentRect: .zero, styleMask: [.borderless], backing: .buffered, defer: true)
        let body = try XCTUnwrap(botViews(BotReplyText.self, in: row).first)
        let component = BotReplyText(markdown: Self.sample, delegate: chat)
        XCTAssertEqual(component.textView.string, body.textView.string)
        let canvas = NSView()
        canvas.wantsLayer = true
        offscreen.contentView = canvas
        canvas.addSubview(component)
        for (width, appearance, key) in [(CGFloat(680), NSAppearance.Name.darkAqua, "dark"),
                                         (680, .aqua, "light"), (320, .darkAqua, "320")] {
            offscreen.appearance = NSAppearance(named: appearance)
            offscreen.effectiveAppearance.performAsCurrentDrawingAppearance {
                canvas.layer?.backgroundColor = Chrome.panel.cgColor
            }
            offscreen.setContentSize(NSSize(width: width + 32, height: 420))
            component.frame = NSRect(x: 16, y: 16, width: width, height: 388)
            component.measure(width: width)
            component.frame.size.height = component.textView.intrinsicContentSize.height + 4
            try captureGroupUI(canvas, as: "chat-markdown-\(key)")
        }
    }
}

extension BotChatLayoutTests {
    func testPromptFitsAcrossWidthsAndWrapsBetweenEnglishWords() throws {
        let prompt = "Please update the README installation section and double check every link before you finish the review, then report back END"
        let fixture = try BotCenterFixture()
        let bot = try fixture.createBot()
        let turn = BotChatTurn(fixture.message(bot, content: prompt),
                               identity: .init(name: bot.name, avatar: bot.avatar, member: nil), mention: nil, onReply: nil)
        let label = try XCTUnwrap(botViews(NSTextField.self, in: botViews(NSBox.self, in: turn.row).first).first)
        XCTAssertEqual(label.lineBreakMode, .byWordWrapping)
        let cell = try XCTUnwrap(label.cell)
        var clipped: [Int] = []
        for width in 250...640 {
            _ = turn.row.measure(width: CGFloat(width))
            let needed = cell.cellSize(forBounds: NSRect(x: 0, y: 0, width: label.bounds.width, height: 1e6)).height
            if needed > label.bounds.height + 1 { clipped.append(width) }
        }
        XCTAssertEqual(clipped, [])
    }

    func testChineseEmphasisPreservesLiteralStars() throws {
        let chat = BotChatView(center: try BotCenterFixture().center)
        let text = try XCTUnwrap(BotReplyText(markdown: #"""
        **通過。**只有、**結論：**先做、說明**「重點」**後面，說明*「重點」*後面。
        `**程式。**碼` \*\*
        ```
        **區塊。**原文
        ```
        """#, delegate: chat).textView.textStorage)
        XCTAssertEqual(text.string, "通過。只有、結論：先做、說明「重點」後面，說明「重點」後面。\n**程式。**碼 **\n**區塊。**原文")
        for (word, trait) in [("通過。", NSFontTraitMask.boldFontMask), ("結論：", .boldFontMask), ("重點」後面。", .italicFontMask)] {
            let range = (text.string as NSString).range(of: word)
            XCTAssertNotEqual(range.location, NSNotFound)
            if range.location != NSNotFound, let font = text.attribute(.font, at: range.location, effectiveRange: nil) as? NSFont {
                let slant = text.attribute(.obliqueness, at: range.location, effectiveRange: nil) as? Double
                XCTAssertTrue(NSFontManager.shared.traits(of: font).contains(trait) || (trait == .italicFontMask && slant == 0.15), word)
            }
        }
    }

    func testDuplicateMessageIDsKeepDistinctRows() throws {
        let (host, _) = try openHistory(count: 2, duplicate: true)
        XCTAssertEqual(botViews(BotChatHistoryRow.self, in: host.botChat?.history.documentView).count, 2)
    }

    func testSameLeadAndDeveloperCanDisplayHistory() async throws {
        let fixture = try await BotWorkFixture()
        guard case .loaded(var document) = fixture.botStore.load() else { return XCTFail("缺少小組") }
        let group = fixture.group!
        document.groups = [BotGroup(id: group.id, name: group.name, leadID: group.leadID, developerID: group.leadID, projectID: group.projectID)]
        try fixture.botStore.save(document)
        fixture.reload()
        let host = try groupWindow(fixture)
        host.showBotGroup(group.id)
        XCTAssertEqual(host.botChat?.groupID, group.id)
    }

    func testMentionUsesSourceRangeAndActualRecipient() async throws {
        let fixture = try await BotWorkFixture(leadName: "Rene\u{301}", developerName: "René 修正")
        let host = try groupWindow(fixture)
        host.showBotGroup(fixture.group.id)
        let chat = try XCTUnwrap(host.botChat)
        let prompt = "@René 修正"
        try XCTUnwrap(host.botWork).send(prompt, in: fixture.group.id, preferred: fixture.group.leadID)
        let label = try XCTUnwrap(botViews(NSTextField.self, in: chat.history.documentView).first { $0.stringValue == prompt })
        var range = NSRange()
        XCTAssertNotNil(label.attributedStringValue.attribute(.backgroundColor, at: 0, effectiveRange: &range))
        XCTAssertEqual(range.length, "@René".utf16.count)
    }
}
