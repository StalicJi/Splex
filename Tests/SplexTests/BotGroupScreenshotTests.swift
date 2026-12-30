import AppKit
import XCTest
@testable import Splex

@MainActor
final class BotGroupScreenshotTests: XCTestCase {
    func testSimulatedGroupAtBothInspectorWidthsAndAppearances() async throws {
        let f = try await BotWorkFixture()
        try f.coordinator.send("請新增延遲欄位，單位毫秒。", in: f.group.id)
        try await f.runner(0).finish(reply: BotLeadReply(reply: "我會請主程開發，並核對測試。",
                                                        remember: "", work: nil, plans: []))
        try await f.wait { f.center.messages(in: f.group.conversationID).last?.state == .completed }
        let work = addSimulatedHistory(to: f)
        f.center.updateWorks({ _ in },
                             notice: (f.group, work.id, .init(kind: .returned, text: "模擬退回：補上零值測試")))
        f.center.updateWorks({ _ in },
                             notice: (f.group, work.id, .init(kind: .approved, text: "模擬審查已通過")))
        let controller = try groupWindow(f)
        let window = try XCTUnwrap(controller.window)
        controller.showBotGroup(f.group.id)
        let chat = try XCTUnwrap(controller.botChat)
        for (appearance, style) in [(NSAppearance.Name.aqua, "light"), (.darkAqua, "dark")] {
            window.appearance = NSAppearance(named: appearance)
            try captureGroupUI(try XCTUnwrap(window.contentView), as: "simulated-group-chat-\(style)")
            for width: CGFloat in [320, 200] {
                let frame = NSRect(x: 0, y: 0, width: width, height: 680)
                let offscreen = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: true)
                offscreen.appearance = NSAppearance(named: appearance)
                let inspector = InspectorViewController(manager: f.workspaces)
                offscreen.contentViewController = inspector
                offscreen.setContentSize(frame.size)
                inspector.view.layoutSubtreeIfNeeded()
                XCTAssertEqual(inspector.view.bounds.width, width, accuracy: 0.5)
                let panel = BotWorkPanel(coordinator: try XCTUnwrap(controller.botWork))
                inspector.showBotWork(panel)
                panel.show(f.group, canEditChecks: true)
                XCTAssertEqual(botViews(StatusBadge.self, in: panel).compactMap(\.symbolName),
                               ["circle.fill", "circle.fill", "circle", "stop.circle", "checkmark.circle"])
                try captureGroupUI(inspector.view, as: "simulated-group-list-\(Int(width))-\(style)")
                let timelineShot = width == 320 ? style == "dark" : style == "light"
                if timelineShot {
                    try captureGroupUI(inspector.view, as: "timeline-list-\(Int(width))-\(style)")
                }
                if width == 320 && style == "light" {
                    try captureGroupUI(inspector.view, as: "timeline-list-ended-320-light")
                }
                panel.show(f.group, workID: work.id, canEditChecks: true)
                try captureGroupUI(inspector.view, as: "simulated-group-detail-\(Int(width))-\(style)")
                let document = try XCTUnwrap(panel.scroll.documentView)
                let clip = panel.scroll.contentView
                if timelineShot {
                    try botButton("展開輸出", in: panel).performClick(nil)
                    offscreen.setContentSize(.init(width: width, height: ceil(document.bounds.height + 24)))
                    try captureGroupUI(inspector.view, as: "timeline-history-\(Int(width))-\(style)")
                    offscreen.setContentSize(frame.size)
                    inspector.view.layoutSubtreeIfNeeded()
                }
                let reason = try XCTUnwrap(botViews(NSTextField.self, in: document).first {
                    $0.stringValue.hasPrefix("這是模擬退回理由")
                })
                XCTAssertGreaterThan(reason.bounds.height, 40)
                clip.scroll(to: NSPoint(x: 0, y: reason.convert(reason.bounds, to: document).minY - 30))
                panel.scroll.reflectScrolledClipView(clip)
                try captureGroupUI(inspector.view, as: "simulated-group-detail-return-\(Int(width))-\(style)")
                clip.scroll(to: NSPoint(x: 0, y: document.bounds.height - clip.bounds.height))
                panel.scroll.reflectScrolledClipView(clip)
                try captureGroupUI(inspector.view, as: "simulated-group-detail-end-\(Int(width))-\(style)")

                for label in botViews(NSTextField.self, in: document) where !label.isHidden {
                    let parent = try XCTUnwrap(label.superview)
                    let bounds = parent.convert(label.alignmentRect(forFrame: label.frame), to: document)
                    XCTAssertGreaterThan(label.bounds.height, 0, label.stringValue)
                    XCTAssertGreaterThanOrEqual(bounds.minX, -0.5, label.stringValue)
                    XCTAssertLessThanOrEqual(bounds.maxX, document.bounds.width + 0.5, label.stringValue)
                    label.effectiveAppearance.performAsCurrentDrawingAppearance {
                        guard !label.stringValue.isEmpty, let color = label.textColor?.usingColorSpace(.sRGB) else { return }
                        let background = Chrome.panel.resolvedSRGB
                        let foreground = background.blended(withFraction: color.alphaComponent, of: color.resolvedSRGB) ?? color
                        XCTAssertGreaterThanOrEqual(foreground.contrastRatio(with: background), 4.5, label.stringValue)
                    }
                }
                XCTAssertTrue(botViews(NSButton.self, in: chat.history.documentView).contains { $0.title == "看工作" })
            }
        }
    }

    func testSimulatedAwaitingDecisionActionsAreVisibleAtBothWidths() async throws {
        let f = try await BotWorkFixture()
        let task = try await f.tasks.createBotTask(repository: f.repository.path, name: "模擬工作",
                                                     prompt: "模擬派工", botName: "主程")
        let id = BotWorkID()
        f.center.updateWorks({ _ in }, notice: (f.group, id, .init(kind: .dispatch, text: "模擬派工至 main")))
        let dispatchDate = try XCTUnwrap(f.center.messages(in: f.group.conversationID).last?.time)
        let finishedAt = Date()
        var round = BotWorkRound(startedAt: dispatchDate, finishedAt: finishedAt, developerReply: "完成開發",
                                 check: .unconfigured, reviewReply: "已核對", verdict: .pass, developedAt: finishedAt)
        round.changes = (1...30).map { .init(path: "Sources/File\($0).swift", insertions: 4, deletions: 2) }
        var work = BotWork(id: id, groupID: f.group.id, brief: BotWorkTestSupport.brief, createdAt: dispatchDate,
                           taskID: task, state: .awaitingDecision, rounds: [round])
        work.base = .init(branch: "main", commit: "0123456789abcdef", hasUncommittedChanges: false)
        f.center.updateWorks { $0.append(work) }
        let controller = try groupWindow(f)
        for (appearance, style) in [(NSAppearance.Name.aqua, "light"), (.darkAqua, "dark")] {
            for width: CGFloat in [320, 200] {
                let frame = NSRect(x: 0, y: 0, width: width, height: 680)
                let offscreen = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: true)
                offscreen.appearance = NSAppearance(named: appearance)
                let inspector = InspectorViewController(manager: f.workspaces)
                offscreen.contentViewController = inspector
                offscreen.setContentSize(frame.size)
                let panel = BotWorkPanel(coordinator: try XCTUnwrap(controller.botWork))
                inspector.showBotWork(panel)
                panel.show(f.group, workID: work.id, canEditChecks: true)
                inspector.view.layoutSubtreeIfNeeded()
                let clip = panel.scroll.contentView
                XCTAssertEqual(clip.bounds.minY, 0, accuracy: 1)
                let dispatch = try XCTUnwrap(botViews(NSTextField.self, in: panel).first { $0.stringValue == "總監派工" })
                XCTAssertEqual(botViews(NSTextField.self, in: dispatch.superview).last?.toolTip,
                               dispatchDate.formatted(date: .complete, time: .standard), "派工有時間")
                let heading = try XCTUnwrap(botViews(NSTextField.self, in: panel).first { $0.stringValue == "經過" })
                let edit = try botButton("編輯檢查…", in: panel)
                XCTAssertTrue(heading.superview === edit.superview)
                XCTAssertEqual(heading.alignmentRect(forFrame: heading.frame).midY,
                               edit.alignmentRect(forFrame: edit.frame).midY, accuracy: 0.5, "經過標題與按鈕置中")
                for title in ["開啟審閱", "前往終端機", "繼續…"] {
                    let button = try botButton(title, in: panel)
                    let rect = button.convert(button.bounds, to: clip)
                    XCTAssertTrue(clip.bounds.insetBy(dx: -1, dy: -1).contains(rect), title)
                    XCTAssertTrue(button.isEnabled, title)
                }
                let review = try botButton("開啟審閱", in: panel)
                let resume = try botButton("繼續…", in: panel)
                let reviewFrame = review.convert(review.bounds, to: clip)
                let resumeFrame = resume.convert(resume.bounds, to: clip)
                XCTAssertEqual(reviewFrame.minY == resumeFrame.minY, width == 320)
                XCTAssertFalse(reviewFrame.intersects(resumeFrame))
                try captureGroupUI(inspector.view, as: "simulated-group-actions-\(Int(width))-\(style)")
                if style == "dark" { try captureGroupUI(inspector.view, as: "timeline-ask-\(Int(width))-dark") }
            }
        }
    }

    func testDevelopmentAndRepairTimelineSnapshots() async throws {
        let f = try await BotWorkFixture()
        let offscreen = NSWindow(contentRect: .init(x: 0, y: 0, width: 320, height: 680),
                                 styleMask: [.borderless], backing: .buffered, defer: true)
        let inspector = InspectorViewController(manager: f.workspaces)
        offscreen.contentViewController = inspector
        let panel = BotWorkPanel(coordinator: f.coordinator)
        inspector.showBotWork(panel)
        offscreen.setContentSize(.init(width: 320, height: 680))
        let work = try f.plan()
        defer { f.coordinator.stop(work); f.runners.last?.finish(.stopped) }
        let dev = try await f.runner(0)
        panel.show(f.group, workID: work, canEditChecks: true)
        offscreen.appearance = NSAppearance(named: .darkAqua)
        try captureGroupUI(inspector.view, as: "timeline-dev-320-dark")
        try f.write("sample.txt", "模擬修改\n", in: dev.request?.directory)
        try dev.develop()
        try await f.runner(1).review(.returnForChanges, reason: "補上空白輸入的測試。")
        _ = try await f.runner(2)
        panel.show(f.group, workID: work, canEditChecks: true)
        offscreen.appearance = NSAppearance(named: .aqua)
        try captureGroupUI(inspector.view, as: "timeline-back-320-light")
    }
}

@MainActor
extension XCTestCase {
    func captureGroupUI(_ view: NSView, as name: String) throws {
        try attachGroupUI(groupSnapshot(view), as: name)
    }

    fileprivate func groupBitmap(size: NSSize) throws -> NSBitmapImageRep {
        let bitmap = try XCTUnwrap(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: Int(ceil(size.width * 2)), pixelsHigh: Int(ceil(size.height * 2)),
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        bitmap.size = size
        return bitmap
    }

    func groupSnapshot(_ view: NSView) throws -> NSBitmapImageRep {
        view.layoutSubtreeIfNeeded()
        let bitmap = try groupBitmap(size: view.bounds.size)
        view.effectiveAppearance.performAsCurrentDrawingAppearance { view.cacheDisplay(in: view.bounds, to: bitmap) }
        return bitmap
    }

    fileprivate func attachGroupUI(_ bitmap: NSBitmapImageRep, as name: String) throws {
        let data = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
        if ["chat-", "thread-", "timeline-"].contains(where: name.hasPrefix),
           let directory = ProcessInfo.processInfo.environment["SPLEX_UI_SHOTS"] {
            try data.write(to: URL(fileURLWithPath: directory, isDirectory: true).appendingPathComponent(name + ".png"))
        }
        let picture = XCTAttachment(data: data, uniformTypeIdentifier: "public.png")
        picture.name = name
        picture.lifetime = .keepAlways
        add(picture)
    }
}

extension BotGroupScreenshotTests {
    func testThreadMembersUseTheirOwnRoleAndAvatarAtBothWidths() throws {
        let frame = NSRect(x: 0, y: 0, width: 960, height: 560)
        let window = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: true)
        window.appearance = NSAppearance(named: .darkAqua)
        let root = try XCTUnwrap(window.contentView)
        let fixture = try BotCenterFixture()
        let styles: [BotAvatarStyle] = [.visor, .testing, .review, .document, .development]
        let names = ["禾", "小組裡名字特別長的成員", "宋", "文件整理夥伴", "王"]
        var bots: [Bot] = []
        for (name, style) in zip(names, styles) {
            var configuration = fixture.configuration(name)
            configuration.avatar = style
            bots.append(try fixture.center.create(configuration))
        }
        let members = zip(bots, ["開發者", "負責人", "測試", "文件", "審查"]).map {
            BotGroupMemberPresentation(bot: $0, roleName: $1)
        }
        guard case .loaded(var document) = fixture.repository.load() else { return XCTFail("缺少成員存檔") }
        let groups = [1, 3, 5].map { count -> BotGroup in
            let group = BotGroup(id: BotGroupID(), name: "\(count) 位成員", leadID: bots[0].id,
                                 developerID: bots[1].id, projectID: fixture.projectID)
            let work = threadWork("成員測試", in: group.id, state: .planned)
            document.groups.append(group)
            document.works.append(work)
            document.conversations[group.conversationID] = members.prefix(count).map {
                threadMessage("開發", bot: $0.id, work: work.id, reply: "回覆")
            }
            return group
        }
        try fixture.repository.save(document)
        let center = fixture.makeCenter()
        let strip = try groupBitmap(size: frame.size)
        let context = try XCTUnwrap(NSGraphicsContext(bitmapImageRep: strip)).cgContext
        for (column, count) in [1, 3, 5].enumerated() {
            let shown = Array(members.prefix(count))
            let chat = BotChatView(center: center)
            root.addSubview(chat)
            for width: CGFloat in [712, 320] {
                chat.frame = NSRect(x: 0, y: 0, width: width, height: frame.height)
                chat.show(groups[column], members: shown)
                chat.layoutSubtreeIfNeeded()
                let rows = botViews(BotChatHistoryRow.self, in: chat.history.documentView)
                XCTAssertEqual(rows.count, count)
                for (row, member) in zip(rows, shown) {
                    let avatar = try XCTUnwrap(botViews(BotAvatar.self, in: row).first)
                    let header = try XCTUnwrap(avatar.superview as? NSStackView)
                    let author = try XCTUnwrap(botViews(NSTextField.self, in: header).first { $0.stringValue == member.name })
                    let role = try XCTUnwrap(botViews(NSTextField.self, in: header).first { $0.stringValue == member.roleName })
                    let reply = try botButton("回覆", in: header)
                    XCTAssertEqual(avatar.style, member.avatar)
                    XCTAssertEqual(author.lineBreakMode, .byTruncatingTail)
                    XCTAssertLessThanOrEqual(header.convert(author.bounds, from: author).maxX,
                                             header.convert(role.bounds, from: role).minX + 0.5)
                    XCTAssertGreaterThanOrEqual(role.frame.width + 0.5, role.intrinsicContentSize.width)
                    XCTAssertGreaterThanOrEqual(reply.frame.width, 32)
                    XCTAssertLessThanOrEqual(row.convert(reply.bounds, from: reply).maxX, row.bounds.width + 1)
                }
            }
            let snapshot = try groupSnapshot(chat)
            let image = try XCTUnwrap(snapshot.cgImage)
            context.draw(image, in: CGRect(x: CGFloat(column) * snapshot.size.width, y: 0,
                                           width: snapshot.size.width, height: snapshot.size.height))
            chat.removeFromSuperview()
        }
        try attachGroupUI(strip, as: "thread-members-1-3-5")
    }
}

extension BotGroupScreenshotTests {
    func testFirstApprovalThreadSnapshots() async throws {
        let f = try await BotWorkFixture(leadName: "Splex總監", developerName: "Splex 技術主管")
        let host = try groupWindow(f)
        let jobID = try await f.approve(in: host)
        guard case .loaded(var saved) = f.botStore.load(),
              let index = saved.works.firstIndex(where: { $0.id == jobID }) else { return XCTFail("缺少審查存檔") }
        let old = saved.works[index]
        let title = "在 README.md 最後加一行"
        saved.works[index] = BotWork(id: jobID, groupID: f.group.id,
            brief: .init(title: title, items: ["新增一行「Bot 測試」", "不改其他檔案"]), createdAt: old.createdAt,
            taskID: old.taskID, base: .init(branch: "main", commit: "479e0eb12345", hasUncommittedChanges: false),
            state: old.state, rounds: old.rounds)
        let lead = f.group.leadID
        let dev = f.group.developerID
        saved.conversations[f.group.conversationID] = [
            threadMessage("@Splex總監 請技術主管在 README.md 最後加一行「Bot 測試」，不要改其他檔案", bot: lead,
                          user: true, reply: "已交給技術主管：在 `README.md` 最後加一行「Bot 測試」，不改其他檔案。完成後我會看差異。"),
            threadMessage("已派工至 main 的 479e0eb12345。", bot: lead, work: jobID, kind: .dispatch),
            threadMessage("開發", bot: dev, work: jobID, reply: """
                已完成，檔尾新增一個空行與「Bot 測試」。

                ```text
                +
                +Bot 測試
                ```

                - `git diff --check` 通過
                - 只有 README.md 變更
                """),
            threadMessage("沒有設定檢查", bot: lead, work: jobID, kind: .check),
            threadMessage("審查", bot: lead, work: jobID, reply: "**通過。** 只有 README.md 多兩行，沒有動到其他內容。"),
            threadMessage("審查已通過，等你決定是否合併。", bot: lead, work: jobID, kind: .approved),
        ]
        try f.botStore.save(saved)
        f.reload()
        let snapshot = try groupWindow(f)
        let window = try XCTUnwrap(snapshot.window)
        snapshot.showBotGroup(f.group.id)
        try botButton(title, in: snapshot.botChat?.history.documentView).performClick(nil)
        let root = try XCTUnwrap(window.contentView)
        for (appearance, name) in [(NSAppearance.Name.darkAqua, "ask-dark"), (.aqua, "ask-light"), (.darkAqua, "min-dark")] {
            window.appearance = NSAppearance(named: appearance)
            if name == "min-dark" { window.setContentSize(NSSize(width: window.minSize.width, height: 720)) }
            try captureGroupUI(root, as: "thread-\(name)")
        }
    }
}
