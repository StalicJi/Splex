import AppKit
import XCTest
@testable import Splex

@MainActor
final class BotSidebarOrderTests: XCTestCase {
    func testBotMenuOffersBothMovesWithoutShortcuts() throws {
        let menu = try XCTUnwrap(MainMenu.make().items.first { $0.submenu?.title == "Bot" }?.submenu)
        let moves = menu.items.filter { ["上移", "下移"].contains($0.title) }
        XCTAssertEqual(moves.map(\.title), ["上移", "下移"])
        XCTAssertTrue(moves.allSatisfy { $0.keyEquivalent.isEmpty })
    }


    func testDropsUseBlockMidpointAndPersistThroughWindowRefresh() async throws {
        let f = try await BotWorkFixture()
        let lead = try f.makeBot("乙負責人")
        let developer = try f.makeBot("乙開發者")
        let second = try await f.coordinator.createGroup(name: "乙", leadID: lead.id, developerID: developer.id)
        f.center.toggleGroup(second.id)
        let c = BotSelection.bot(try f.makeBot("丙").id)
        let d = BotSelection.bot(try f.makeBot("丁").id)
        let a = BotSelection.group(f.group.id), b = BotSelection.group(second.id)
        let host = try groupWindow(f)
        let sidebar = try sidebar(in: host)
        let leadItem = BotSelection.bot(f.group.leadID), developerItem = BotSelection.bot(f.group.developerID)
        try row(leadItem, in: sidebar).button.performClick(nil)
        let chat = try XCTUnwrap(host.botChat)
        chat.composer.string = "未送出的草稿"
        chat.textDidChange(Notification(name: NSText.didChangeNotification))
        let cases: [(BotSelection, BotSelection, Bool, BotSelection?, [BotSelection])] = [
            (d, a, false, a, [d, a, b, c]), (a, c, true, nil, [d, b, c, a]),
            (d, a, false, a, [b, c, d, a]), (d, a, true, nil, [b, c, a, d]),
            (a, c, false, c, [b, a, c, d]), (b, b, false, a, [b, a, c, d]),
        ]
        for (index, step) in cases.enumerated() {
            let (from, to, below, before, expected) = step
            let location = try midpoint(to, sidebar, below: below)
            let source = try XCTUnwrap(sidebar.makeDrag(from))
            let info = try BotDropInfo(source, at: location)
            XCTAssertEqual(sidebar.registeredDraggedTypes, source.pasteboardItem.types)
            XCTAssertEqual(source.operationMask(for: .withinApplication), .move)
            XCTAssertEqual(source.operationMask(for: .outsideApplication), [])
            let marker = Date(timeIntervalSince1970: 500)
            if index == 5 { try FileManager.default.setAttributes([.modificationDate: marker], ofItemAtPath: f.botStore.fileURL.path) }
            XCTAssertEqual(sidebar.draggingEntered(info), .move)
            XCTAssertEqual(sidebar.draggingUpdated(info), .move)
            try assertGap(in: sidebar, before: before, height: source.frame.height)
            XCTAssertTrue(sidebar.performDragOperation(info))
            XCTAssertNil(sidebar.dropGap.superview)
            let visual = expected.flatMap { $0 == a ? [a, leadItem, developerItem] : [$0] }
            XCTAssertEqual(visibleRows(sidebar).map(\.entry.selection), visual)
            XCTAssertEqual(try document(f.botStore).sidebarOrder, expected.map(\.uuid))
            XCTAssertEqual(chat.selection, leadItem)
            XCTAssertEqual(chat.composer.string, "未送出的草稿")
            XCTAssertTrue(f.center.isGroupCollapsed(second.id))
            XCTAssertFalse(f.center.isGroupCollapsed(f.group.id))
            if index == 5 {
                let modified = try f.botStore.fileURL.resourceValues(forKeys: [.contentModificationDateKey])
                XCTAssertEqual(modified.contentModificationDate, marker)
            }
        }
        let location = try midpoint(a, sidebar)
        let drag = try XCTUnwrap(sidebar.makeDrag(d))
        let info = try BotDropInfo(drag, at: location)
        for type in [NSPasteboard.PasteboardType("dev.splex.workspace-row"), .string] {
            let foreign = try BotDropInfo(nil, at: location, type: type)
            XCTAssertEqual(sidebar.draggingEntered(foreign), [])
            XCTAssertFalse(sidebar.performDragOperation(foreign))
        }
        XCTAssertEqual(sidebar.draggingEntered(info), .move)
        sidebar.draggingExited(info)
        XCTAssertNil(sidebar.dropGap.superview)
        info.draggingLocation = .init(x: -20, y: -20)
        XCTAssertFalse(sidebar.performDragOperation(info))
        sidebar.finishDrag(drag)
        XCTAssertEqual(visibleRows(sidebar).filter { $0.entry.parent == nil }.map(\.entry.selection), [b, a, c, d])
    }

    func testWindowMouseTrackingKeepsClicksAndDisclosureSeparateFromDrag() async throws {
        let f = try await BotWorkFixture()
        let solo = BotSelection.bot(try f.makeBot("單獨 Bot").id)
        let group = BotSelection.group(f.group.id)
        let host = try groupWindow(f)
        let sidebar = try sidebar(in: host)
        let window = try XCTUnwrap(host.window)
        window.makeKeyAndOrderFront(nil)
        var opened: [BotSelection] = []
        let selectBot = sidebar.onSelect
        let selectGroup = sidebar.onSelectGroup
        sidebar.onSelect = { opened.append(.bot($0)); selectBot?($0) }
        sidebar.onSelectGroup = { opened.append(.group($0)); selectGroup?($0) }
        var started: [BotSelection] = []
        sidebar.beginDragSession = { [weak sidebar] source, image, event in
            started.append(source.item)
            XCTAssertEqual(event.type, .leftMouseDragged)
            XCTAssertEqual(image.draggingFrame.height, source.frame.height)
            sidebar?.finishDrag(source)
        }
        for item in [group, solo] {
            let button = try row(item, in: sidebar).button
            for distance: CGFloat in [0, 3, 6] {
                opened.removeAll()
                started.removeAll()
                try mouse(button, distance: distance, in: window)
                XCTAssertEqual(opened, distance == 6 ? [] : [item])
                XCTAssertEqual(started, distance == 6 ? [item] : [])
            }
        }
        started.removeAll()
        opened.removeAll()
        let member = try row(.bot(f.group.leadID), in: sidebar)
        try mouse(member.button, distance: 6, in: window)
        XCTAssertTrue(started.isEmpty)
        opened.removeAll()
        let disclosure = try XCTUnwrap(botViews(NSButton.self, in: try row(group, in: sidebar)).first {
            $0.accessibilityLabel()?.hasPrefix("收合 ") == true
        })
        try mouse(disclosure, distance: 0, in: window)
        XCTAssertTrue(f.center.isGroupCollapsed(f.group.id))
        XCTAssertTrue(opened.isEmpty)
        XCTAssertTrue(started.isEmpty)
    }

    func testMainMenuContextMenuAndVoiceOverUseTheSameMove() async throws {
        let f = try await BotWorkFixture()
        let group = BotSelection.group(f.group.id)
        let member = BotSelection.bot(f.group.leadID)
        let firstSolo = BotSelection.bot(try f.makeBot("丙").id)
        let lastSolo = BotSelection.bot(try f.makeBot("丁").id)
        let host = try groupWindow(f)
        let sidebar = try sidebar(in: host)
        let window = try XCTUnwrap(host.window)
        let up = try groupAction(.moveUp), down = try groupAction(.moveDown)
        for (item, enabled) in [(group, [false, true]), (firstSolo, [true, true]),
                                (lastSolo, [true, false]), (member, [false, false])] {
            let row = try row(item, in: sidebar)
            row.button.performClick(nil)
            XCTAssertEqual([up, down].map(host.validateMenuItem), enabled)
            XCTAssertEqual((row.button.accessibilityCustomActions() ?? []).map(\.name),
                           zip(enabled, ["上移", "下移"]).compactMap { $0 ? $1 : nil })
            if item != member {
                let items = try XCTUnwrap(row.button.menu?.items.suffix(2))
                XCTAssertEqual(items.map(row.validateMenuItem), enabled)
            }
        }

        let moved = try row(firstSolo, in: sidebar)
        moved.button.performClick(nil)
        XCTAssertTrue(window.makeFirstResponder(moved.button))
        host.groupBotAction(up)
        XCTAssertEqual(visibleRows(sidebar).first?.entry.selection, firstSolo)
        XCTAssertTrue(window.firstResponder === moved.button)
        XCTAssertEqual(host.botChat?.selection, firstSolo)
        try assertVisible(moved, in: sidebar)

        let other = try row(group, in: sidebar)
        let contextUp = try XCTUnwrap(other.button.menu?.items.first { $0.title == "上移" })
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(contextUp.action), to: contextUp.target, from: contextUp))
        XCTAssertEqual(visibleRows(sidebar).first?.entry.selection, group)
        XCTAssertTrue(window.firstResponder === moved.button)
        XCTAssertEqual(host.botChat?.selection, firstSolo)
        try assertVisible(other, in: sidebar)

        let spoken = try XCTUnwrap(moved.button.accessibilityCustomActions()?.first { $0.name == "上移" })
        XCTAssertEqual(spoken.handler?(), true)
        XCTAssertEqual(visibleRows(sidebar).first?.entry.selection, firstSolo)
        XCTAssertTrue(window.firstResponder === moved.button)
        XCTAssertEqual(host.botChat?.selection, firstSolo)
        try assertVisible(moved, in: sidebar)
    }

    func testDragRestoresFocusAfterDropCancelAndExitUnlessFocusMoved() async throws {
        let f = try await BotWorkFixture()
        let group = BotSelection.group(f.group.id)
        let first = BotSelection.bot(try f.makeBot("丙").id)
        let second = BotSelection.bot(try f.makeBot("丁").id)
        let host = try groupWindow(f)
        let sidebar = try sidebar(in: host)
        let window = try XCTUnwrap(host.window)
        let groupRow = try row(group, in: sidebar)
        let member = try row(.bot(f.group.leadID), in: sidebar).button
        let disclosure = try XCTUnwrap(botViews(NSButton.self, in: groupRow).first {
            $0.accessibilityLabel()?.hasPrefix("收合 ") == true
        })
        let solo = try row(first, in: sidebar).button
        let other = try row(second, in: sidebar).button
        func begin(_ item: BotSelection, focused button: NSButton, near target: BotSelection,
                   below: Bool = false) throws -> (BotSidebarDrag, BotDropInfo) {
            XCTAssertTrue(window.makeFirstResponder(button))
            let point = try midpoint(target, sidebar, below: below)
            let source = try XCTUnwrap(sidebar.makeDrag(item))
            let info = try BotDropInfo(source, at: point)
            XCTAssertEqual(sidebar.draggingEntered(info), .move)
            return (source, info)
        }

        let (_, drop) = try begin(group, focused: groupRow.button, near: second, below: true)
        XCTAssertTrue(sidebar.performDragOperation(drop))
        XCTAssertTrue(window.firstResponder === groupRow.button, "放下後回到小組按鈕")

        let (cancel, _) = try begin(group, focused: member, near: first)
        sidebar.finishDrag(cancel)
        XCTAssertTrue(window.firstResponder === member, "取消後回到成員按鈕")

        let (exit, info) = try begin(group, focused: disclosure, near: first)
        sidebar.draggingExited(info)
        XCTAssertTrue(window.firstResponder === disclosure, "拖出清單後回到收合按鈕")
        sidebar.finishDrag(exit)

        let (changed, _) = try begin(first, focused: solo, near: second, below: true)
        XCTAssertTrue(window.makeFirstResponder(other))
        sidebar.finishDrag(changed)
        XCTAssertTrue(window.firstResponder === other, "保留使用者移過去的焦點")

        let (soloCancel, _) = try begin(first, focused: solo, near: second, below: true)
        sidebar.finishDrag(soloCancel)
        XCTAssertTrue(window.firstResponder === solo, "取消後回到單獨 Bot 按鈕")

        let (removedFocus, _) = try begin(first, focused: solo, near: second, below: true)
        XCTAssertTrue(window.makeFirstResponder(other))
        try f.center.delete(BotID(second.uuid))
        sidebar.finishDrag(removedFocus)
        XCTAssertFalse(window.firstResponder === solo, "焦點移到另一列後，即使該列被刪除也不搶回")

        let (deleted, _) = try begin(first, focused: solo, near: group, below: true)
        try f.center.delete(BotID(first.uuid))
        sidebar.finishDrag(deleted)
        XCTAssertNil(solo.window)
        XCTAssertFalse(window.firstResponder === solo)
    }

    func testMoveMenuScrollsFocusedConversationRowIntoViewInLongList() throws {
        let f = try BotCenterFixture()
        let bots = try (1...9).map { try f.createBot("助理 \($0)") }
        let host = try botTestWindow(center: f.center, workspaceCount: 5)
        let sidebar = try sidebar(in: host.controller)
        let moved = try row(.bot(bots[0].id), in: sidebar)
        moved.button.performClick(nil)
        let clip = sidebar.scroll.contentView
        XCTAssertGreaterThan(clip.documentRect.height, clip.bounds.height)
        XCTAssertEqual(clip.bounds.minY, 0, accuracy: 0.5)
        let down = try groupAction(.moveDown)
        for _ in bots.dropFirst() {
            XCTAssertTrue(host.controller.validateMenuItem(down))
            host.controller.groupBotAction(down)
            try assertVisible(moved, in: sidebar)
        }
        XCTAssertGreaterThan(clip.bounds.minY, 0)
        XCTAssertEqual(visibleRows(sidebar).last?.entry.selection, .bot(bots[0].id))
    }

    func testDropRejectedByAttachedSheetCleansUpAndPreservesOrder() async throws {
        let f = try await BotWorkFixture()
        let solo = BotSelection.bot(try f.makeBot("單獨 Bot").id)
        let host = try groupWindow(f)
        let sidebar = try sidebar(in: host)
        let point = try midpoint(.group(f.group.id), sidebar)
        let source = try XCTUnwrap(sidebar.makeDrag(solo))
        let info = try BotDropInfo(source, at: point)
        XCTAssertEqual(sidebar.draggingEntered(info), .move)
        XCTAssertTrue(source.block.allSatisfy(\.isHidden))
        let saved = try Data(contentsOf: f.botStore.fileURL)
        let before = f.center.sidebarSelections
        host.newBot(nil)
        try await f.wait { host.window?.attachedSheet != nil }
        XCTAssertFalse(sidebar.performDragOperation(info))
        XCTAssertNil(sidebar.drag)
        XCTAssertNil(sidebar.dropGap.superview)
        XCTAssertFalse(source.block.contains(where: \.isHidden))
        XCTAssertEqual(f.center.sidebarSelections, before)
        XCTAssertEqual(try Data(contentsOf: f.botStore.fileURL), saved)
    }

    func testDuringDragRefreshesTextAndDefersStructureUntilDropOrCancel() async throws {
        for scenario in 0..<4 {
            let f = try await BotWorkFixture()
            let group = BotSelection.group(f.group.id)
            let target = BotSelection.bot(try f.makeBot("戊").id)
            let middle = try f.makeBot("丙")
            let dragged = BotSelection.bot(try f.makeBot("丁").id)
            let mid = BotSelection.bot(middle.id)
            let host = try groupWindow(f)
            let sidebar = try sidebar(in: host)
            let location = try midpoint(target, sidebar)
            let source = try XCTUnwrap(sidebar.makeDrag(dragged))
            let info = try BotDropInfo(source, at: location)
            XCTAssertEqual(sidebar.draggingEntered(info), .move)
            let frozen = visibleRows(sidebar)
            let frames = frozen.map(\.frame)
            let gap = sidebar.dropGap.frame
            var expected: [BotSelection]
            switch scenario {
            case 0, 3:
                try f.center.send("模擬輸入", to: middle.id)
                try await f.runner(0).reply("模擬背景回覆")
                try await f.wait { self.botViews(NSTextField.self, in: sidebar).contains { $0.stringValue == "模擬背景回覆" } }
                let added = BotSelection.bot(try f.makeBot("己").id)
                expected = scenario == 0 ? [group, dragged, target, mid, added] : [group, target, mid, dragged, added]
            case 1:
                try f.center.delete(.init(target.uuid))
                let added = BotSelection.bot(try f.makeBot("己").id)
                expected = [group, dragged, mid, added]
            default:
                try f.center.delete(.init(dragged.uuid))
                expected = [group, target, mid]
            }
            XCTAssertEqual(visibleRows(sidebar), frozen)
            XCTAssertEqual(frozen.map(\.frame), frames)
            XCTAssertEqual(sidebar.dropGap.frame, gap)
            if scenario == 3 {
                let bytes = try Data(contentsOf: f.botStore.fileURL)
                sidebar.finishDrag(source)
                XCTAssertEqual(try Data(contentsOf: f.botStore.fileURL), bytes)
                let next = try XCTUnwrap(sidebar.makeDrag(dragged))
                sidebar.finishDrag(next)
            } else {
                XCTAssertEqual(sidebar.performDragOperation(info), scenario != 2)
            }
            XCTAssertNil(sidebar.dropGap.superview)
            XCTAssertEqual(visibleRows(sidebar).filter { $0.entry.parent == nil }.map(\.entry.selection), expected)
        }
    }

    func testDragNearBottomScrollsAndRecomputesTheDestination() async throws {
        let f = try BotCenterFixture()
        let bots = try (1...9).map { BotSelection.bot(try f.createBot("助理 \($0)").id) }
        let host = try botTestWindow(center: f.center, workspaceCount: 5)
        let sidebar = try sidebar(in: host.controller)
        let clip = sidebar.scroll.contentView
        let source = try XCTUnwrap(sidebar.makeDrag(bots[0]))
        defer { sidebar.finishDrag(source) }
        let location = clip.convert(NSPoint(x: clip.bounds.midX, y: clip.bounds.maxY - 2), to: nil)
        let info = try BotDropInfo(source, at: location)
        XCTAssertEqual(sidebar.draggingEntered(info), .move)
        XCTAssertNotNil(source.before)
        let scrolled = await botEventually { clip.bounds.minY > 0 && source.before == nil }
        XCTAssertTrue(scrolled)
        XCTAssertTrue(sidebar.performDragOperation(info))
        XCTAssertEqual(visibleRows(sidebar).map(\.entry.selection), Array(bots.dropFirst()) + [bots[0]])
    }

    func testCreateGroupAndDeleteInPlaceWithAndWithoutCustomOrder() async throws {
        for custom in [false, true] {
            let f = try await BotWorkFixture()
            let a = BotSelection.group(f.group.id)
            let c = BotSelection.bot(try f.makeBot("丙").id)
            let d = BotSelection.bot(try f.makeBot("丁").id)
            let host = try groupWindow(f)
            let sidebar = try sidebar(in: host)
            if custom {
                try row(d, in: sidebar).button.performClick(nil)
                host.groupBotAction(try groupAction(.moveUp))
                host.groupBotAction(try groupAction(.moveUp))
            }
            let e = BotSelection.bot(try f.makeBot("戊").id)
            XCTAssertEqual(f.center.sidebarSelections, custom ? [d, a, c, e] : [a, c, d, e])
            let group = try await XCTUnwrap(host.botWork).createGroup(name: "乙", leadID: BotID(c.uuid), developerID: BotID(e.uuid))
            let b = BotSelection.group(group.id)
            let grouped: [BotSelection] = custom ? [d, a, b] : [a, b, d]
            XCTAssertEqual(f.center.sidebarSelections, grouped)
            XCTAssertEqual(visibleRows(sidebar).filter { $0.entry.parent == nil }.map(\.entry.selection), grouped)

            let delete = try XCTUnwrap(try row(a, in: sidebar).button.menu?.items.first)
            XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(delete.action), to: delete.target, from: delete))
            try await f.wait { host.window?.attachedSheet != nil }
            try botButton("刪除", in: host.window?.attachedSheet?.contentView).performClick(nil)
            try await f.wait { f.center.groups.count == 1 }
            let members: [BotSelection] = [.bot(f.group.leadID), .bot(f.group.developerID)]
            let expected = grouped.flatMap { $0 == a ? members : [$0] }
            XCTAssertEqual(try document(f.botStore).sidebarOrder, expected.map(\.uuid))
            XCTAssertEqual(visibleRows(sidebar).filter { $0.entry.parent == nil }.map(\.entry.selection), expected)
            XCTAssertEqual(f.center.sidebarSelections, expected)
        }
    }

    func testMembershipChangesRefreshMoveAvailabilityAndMouseDrag() async throws {
        let f = try await BotWorkFixture()
        let lead = try f.makeBot("新增負責人")
        let developer = try f.makeBot("新增開發者")
        let host = try groupWindow(f)
        let sidebar = try sidebar(in: host)
        let window = try XCTUnwrap(host.window)
        window.makeKeyAndOrderFront(nil)
        let moves = try [groupAction(.moveUp), groupAction(.moveDown)]
        var started: BotSelection?
        sidebar.beginDragSession = { [weak sidebar] source, _, _ in
            started = source.item
            sidebar?.finishDrag(source)
        }
        func check(_ bot: Bot, canDrag: Bool, enabled: [Bool]) throws {
            let item = BotSelection.bot(bot.id)
            let row = try row(item, in: sidebar)
            row.button.performClick(nil)
            XCTAssertEqual(moves.map(host.validateMenuItem), enabled)
            let context = try XCTUnwrap(row.button.menu).items.filter { $0.representedObject is BotAction }
            XCTAssertEqual(context.map(row.validateMenuItem), canDrag ? enabled : [])
            let available = zip(enabled, ["上移", "下移"]).compactMap { $0 ? $1 : nil }
            XCTAssertEqual((row.button.accessibilityCustomActions() ?? []).map(\.name), available)
            row.scrollToVisible(row.bounds)
            started = nil
            try mouse(row.button, distance: 6, in: window)
            XCTAssertEqual(started, canDrag ? item : nil)
        }

        try check(lead, canDrag: true, enabled: [true, true])
        try check(developer, canDrag: true, enabled: [true, false])
        let work = try XCTUnwrap(host.botWork)
        let group = try await work.createGroup(name: "新增小組", leadID: lead.id, developerID: developer.id)
        for member in [lead, developer] { try check(member, canDrag: false, enabled: [false, false]) }
        try work.deleteGroup(group.id)
        try check(lead, canDrag: true, enabled: [true, true])
        try check(developer, canDrag: true, enabled: [true, false])
    }

    func testOrderModelAppendsNewItemsAndReplacesRemovedGroupWithItsMembers() throws {
        let f = try BotCenterFixture()
        let lead = try f.createBot("負責人"), dev = try f.createBot("開發者"), solo = try f.createBot("單獨 Bot")
        let survivor = BotSelection.bot(solo.id)
        XCTAssertTrue(f.center.moveSidebarItem(survivor, before: [.bot(lead.id)]))
        let later = BotSelection.bot(try f.createBot("後加入").id)
        let group = BotGroup(id: .init(), name: "組隊", leadID: lead.id, developerID: dev.id, projectID: f.projectID)
        try f.center.insertGroup(group)
        XCTAssertEqual(f.center.sidebarSelections, [survivor, later, .group(group.id)])
        XCTAssertTrue(f.center.moveSidebarItem(.group(group.id), before: [later]))
        try f.center.removeGroup(group)
        XCTAssertEqual(f.center.sidebarSelections, [survivor, .bot(lead.id), .bot(dev.id), later])
        try f.center.delete(solo.id)
        XCTAssertEqual(f.makeCenter().sidebarSelections, [.bot(lead.id), .bot(dev.id), later])
    }

    func testMalformedOrderAndFrozenDocumentRoundTrip() throws {
        let f = try BotCenterFixture()
        let lead = Bot(id: .init(try XCTUnwrap(UUID(uuidString: "00000000-0000-4000-8000-000000000004"))),
                       configuration: f.configuration("負責人"))
        let dev = Bot(id: .init(try XCTUnwrap(UUID(uuidString: "00000000-0000-4000-8000-000000000003"))),
                      configuration: f.configuration("開發者"))
        let solo = Bot(id: .init(), configuration: f.configuration("單獨 Bot"))
        let group = BotGroup(id: .init(), name: "小組", leadID: lead.id, developerID: dev.id, projectID: f.projectID)
        let message = f.message(lead)
        let work = BotWork(id: .init(), groupID: group.id, brief: BotWorkTestSupport.brief,
                           createdAt: Date(timeIntervalSince1970: 200))
        let baseline = BotDocument(bots: [lead, dev, solo], conversations: [group.conversationID: [message]],
                                   groups: [group], works: [work])
        let defaultOrder: [BotSelection] = [.group(group.id), .bot(solo.id)]
        let reordered = Array(defaultOrder.reversed())
        let cases: [(Any, [BotSelection])] = [
            (["不支援的型別": 1], defaultOrder),
            ([solo.id.description, UUID().uuidString, solo.id.description, "無效", lead.id.description], reordered),
            ([solo.id.description, 7, group.id.description] as [Any], reordered),
        ]
        let raw = try BotRepository.encode(baseline)
        for (field, expected) in cases {
            var json = try XCTUnwrap(JSONSerialization.jsonObject(with: raw) as? [String: Any])
            json["sidebarOrder"] = field
            try f.repository.write(JSONSerialization.data(withJSONObject: json))
            let center = f.makeCenter()
            XCTAssertEqual(center.sidebarSelections, expected)
            XCTAssertTrue(center.loadedWithoutRecovery)
            XCTAssertNil(center.persistenceError)
            XCTAssertEqual(center.bots, baseline.bots)
            XCTAssertEqual(center.groups, baseline.groups)
            XCTAssertEqual(center.works, baseline.works)
            XCTAssertEqual(center.messages(in: group.conversationID), [message])
            try center.rewriteMemory(lead.id, memory: lead.memory)
            XCTAssertNil(center.persistenceError)
            XCTAssertEqual(f.makeCenter().sidebarSelections, expected)
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: f.directory.url.path), ["bots.json"])
        }

        let center = f.makeCenter()
        center.toggleGroup(group.id)
        var configuration = lead.configuration
        configuration.avatar = .testing
        try center.edit(lead.id, configuration: configuration)
        let newRaw = try Data(contentsOf: f.repository.fileURL)
        let newJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: newRaw) as? [String: Any])
        XCTAssertEqual(newJSON["schemaVersion"] as? Int, 1)
        XCTAssertEqual(newJSON["sidebarOrder"] as? [String], reordered.map { $0.uuid.uuidString })
        let old = BotV1.BotRepository(fileURL: f.repository.fileURL)
        guard case .loaded(let stored) = old.load() else { return XCTFail("舊版讀取失敗") }
        XCTAssertEqual(stored.partialRows, 0)
        try old.save(stored)
        let oldRaw = try Data(contentsOf: f.repository.fileURL)
        for field in ["avatar", "collapsedGroupIDs", "sidebarOrder"] {
            XCTAssertFalse(String(decoding: oldRaw, as: UTF8.self).contains("\"\(field)\""))
        }
        XCTAssertEqual(try BotRepository.decode(oldRaw), baseline)
        XCTAssertEqual(f.makeCenter().sidebarSelections, defaultOrder)
    }

    func testSaveFailureKeepsMovedRowsAndRetriesOnNextSave() async throws {
        let f = try BotCenterFixture()
        let first = try f.createBot("甲"), second = try f.createBot("乙")
        let host = try botTestWindow(center: f.center)
        let sidebar = try sidebar(in: host.controller)
        let path = f.repository.fileURL
        let stored = path.appendingPathExtension("original")
        let bytes = try Data(contentsOf: path)
        try FileManager.default.moveItem(at: path, to: stored)
        try FileManager.default.createDirectory(at: path, withIntermediateDirectories: false)
        try row(.bot(second.id), in: sidebar).button.performClick(nil)
        host.controller.groupBotAction(try groupAction(.moveUp))
        let expected: [BotSelection] = [.bot(second.id), .bot(first.id)]
        XCTAssertEqual(visibleRows(sidebar).map(\.entry.selection), expected)
        let warned = await botEventually {
            self.botViews(NSTextField.self, in: host.window.attachedSheet?.contentView)
                .contains { $0.stringValue.contains("無法儲存 bots.json") }
        }
        XCTAssertTrue(warned)
        XCTAssertEqual(try Data(contentsOf: stored), bytes)
        host.window.endSheet(try XCTUnwrap(host.window.attachedSheet))
        try FileManager.default.removeItem(at: path)
        try FileManager.default.moveItem(at: stored, to: path)
        try f.center.rewriteMemory(first.id, memory: "下次存檔")
        XCTAssertNil(f.center.persistenceError)
        XCTAssertEqual(f.makeCenter().sidebarSelections, expected)
    }

    func testGapSnapshotsAtSidebarWidth220() throws {
        let f = try BotCenterFixture()
        let lead = try f.createBot("技術主管"), dev = try f.createBot("主程式工程師")
        let groupID = BotGroupID()
        let c = try f.createBot("文件助理"), d = try f.createBot("測試助理")
        let members: [BotSidebarGroup.Member] = [
            .init(bot: .init(bot: lead, roleName: "負責人"), summary: .init(text: "")),
            .init(bot: .init(bot: dev, roleName: "開發者"), summary: .init(text: "")),
        ]
        let group = BotSidebarGroup(id: groupID, name: "Splex 團隊", members: members,
                                   summary: .init(text: "整理開發工作"), collapsed: false)
        let solos = [c, d].map {
            BotSidebarEntry(selection: .bot($0.id), name: $0.name, summary: .init(text: $0.agent.botDisplayName),
                            avatar: .bot($0.avatar), selected: $0.id == c.id)
        }
        let shots: [(String, NSAppearance.Name, BotSelection, BotSelection?)] = [
            ("reorder-gap-dark", .darkAqua, .bot(d.id), .group(groupID)),
            ("reorder-gap-light", .aqua, .bot(d.id), .group(groupID)),
            ("reorder-gap-group-dark", .darkAqua, .group(groupID), nil),
        ]
        for (name, appearance, item, before) in shots {
            let panel = ChromePanelView(frame: .init(x: 0, y: 0, width: 220, height: 254))
            let window = NSWindow(contentRect: panel.bounds, styleMask: .borderless, backing: .buffered, defer: true)
            window.appearance = NSAppearance(named: appearance)
            window.contentView = panel
            let sidebar = BotSidebarView(leading: WorkspaceSidebarViewController.contentLeading)
            sidebar.translatesAutoresizingMaskIntoConstraints = false
            panel.addSubview(sidebar)
            NSLayoutConstraint.activate([
                sidebar.leadingAnchor.constraint(equalTo: panel.leadingAnchor),
                sidebar.trailingAnchor.constraint(equalTo: panel.trailingAnchor),
                sidebar.topAnchor.constraint(equalTo: panel.topAnchor),
            ])
            sidebar.show(groups: [group], standalone: solos, selection: .bot(c.id))
            panel.layoutSubtreeIfNeeded()
            let context = try row(.bot(c.id), in: sidebar)
            XCTAssertEqual(context.button.menu?.items.suffix(2).map(\.title), ["上移", "下移"])
            let location = try midpoint(before ?? .bot(d.id), sidebar, below: before == nil)
            let source = try XCTUnwrap(sidebar.makeDrag(item))
            let info = try BotDropInfo(source, at: location)
            XCTAssertEqual(sidebar.draggingEntered(info), .move)
            try assertGap(in: sidebar, before: before, height: source.frame.height)
            let heading = try XCTUnwrap(botViews(NSTextField.self, in: panel).first { $0.stringValue == "BOTS" })
            heading.needsDisplay = true
            try withExtendedLifetime(window) { try writeAvatarShot(botBitmap(panel, scale: 2), name: name) }
            sidebar.finishDrag(source)
        }
    }

    private func sidebar(in host: MainWindowController) throws -> BotSidebarView {
        try XCTUnwrap(botViews(BotSidebarView.self, in: host.window?.contentView).first)
    }

    private func visibleRows(_ sidebar: BotSidebarView) -> [BotSidebarRow] {
        (sidebar.window?.contentView ?? sidebar).layoutSubtreeIfNeeded()
        let document = sidebar.scroll.documentView
        return botViews(BotSidebarRow.self, in: document).filter { !$0.isHidden }.sorted {
            $0.convert($0.bounds, to: document).minY < $1.convert($1.bounds, to: document).minY
        }
    }

    private func row(_ item: BotSelection, in sidebar: BotSidebarView) throws -> BotSidebarRow {
        try XCTUnwrap(visibleRows(sidebar).first { $0.entry.selection == item })
    }

    private func midpoint(_ item: BotSelection, _ sidebar: BotSidebarView, below: Bool = false) throws -> NSPoint {
        let first = try row(item, in: sidebar)
        let last = visibleRows(sidebar).last { $0.entry.parent.map(BotSelection.group) == item } ?? first
        let document = try XCTUnwrap(sidebar.scroll.documentView)
        let block = first.convert(first.bounds, to: document).union(last.convert(last.bounds, to: document))
        let point = NSPoint(x: block.midX, y: block.midY + (below ? 4 : -4))
        document.scrollToVisible(NSRect(origin: point, size: .init(width: 1, height: 1)))
        return document.convert(point, to: nil)
    }

    private func assertVisible(_ row: BotSidebarRow, in sidebar: BotSidebarView) throws {
        let clip = sidebar.scroll.contentView
        XCTAssertTrue(clip.bounds.insetBy(dx: -1, dy: -1).contains(row.convert(row.bounds, to: clip)))
    }

    private func assertGap(in sidebar: BotSidebarView, before: BotSelection?, height: CGFloat) throws {
        let document = try XCTUnwrap(sidebar.scroll.documentView)
        let gap = sidebar.dropGap
        XCTAssertNotNil(gap.superview)
        let frame = gap.convert(gap.bounds, to: document)
        XCTAssertEqual(frame.height, height, accuracy: 0.5)
        let rows = visibleRows(sidebar)
        XCTAssertFalse(rows.contains { frame.intersects($0.convert($0.bounds, to: document)) })
        XCTAssertEqual(rows.first { $0.convert($0.bounds, to: document).minY >= frame.maxY }?.entry.selection, before)
    }

    private func mouse(_ button: NSButton, distance: CGFloat, in window: NSWindow) throws {
        window.contentView?.layoutSubtreeIfNeeded()
        let point = button.convert(NSPoint(x: button.bounds.midX, y: button.bounds.midY), to: nil)
        let content = try XCTUnwrap(window.contentView)
        XCTAssertTrue(content.hitTest(content.superview?.convert(point, from: nil) ?? point) === button)
        func event(_ type: NSEvent.EventType, dx: CGFloat) throws -> NSEvent {
            try XCTUnwrap(NSEvent.mouseEvent(
                with: type, location: .init(x: point.x + dx, y: point.y), modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
        }
        if distance > 0 { window.postEvent(try event(.leftMouseDragged, dx: distance), atStart: false) }
        window.postEvent(try event(.leftMouseUp, dx: distance), atStart: false)
        window.sendEvent(try event(.leftMouseDown, dx: 0))
        NSApp.discardEvents(matching: [.leftMouseUp, .leftMouseDragged], before: nil)
    }

    private func document(_ repository: BotRepository) throws -> BotDocument {
        try BotRepository.decode(Data(contentsOf: repository.fileURL))
    }
}

@MainActor
private final class BotDropInfo: NSObject, @MainActor NSDraggingInfo {
    let draggingPasteboard = NSPasteboard.withUniqueName()
    let draggingSource: Any?
    var draggingLocation: NSPoint
    var draggingFormation: NSDraggingFormation = .default
    var animatesToDestination = false
    var numberOfValidItemsForDrop = 1

    init(_ source: BotSidebarDrag?, at location: NSPoint, type: NSPasteboard.PasteboardType = .string) throws {
        draggingSource = source
        draggingLocation = location
        super.init()
        if let source {
            XCTAssertTrue(draggingPasteboard.writeObjects([source.pasteboardItem]))
        } else {
            XCTAssertTrue(draggingPasteboard.setString("外部資料", forType: type))
        }
    }

    var draggingDestinationWindow: NSWindow? { nil }
    var draggingSourceOperationMask: NSDragOperation {
        (draggingSource as? BotSidebarDrag)?.operationMask(for: .withinApplication) ?? .move
    }
    var draggedImageLocation: NSPoint { .zero }
    var draggedImage: NSImage? { nil }
    var draggingSequenceNumber: Int { 0 }
    var springLoadingHighlight: NSSpringLoadingHighlight { .none }
    func slideDraggedImage(to screenPoint: NSPoint) {}
    func resetSpringLoading() {}
    func enumerateDraggingItems(
        options enumOpts: NSDraggingItemEnumerationOptions = [], for view: NSView?, classes classArray: [AnyClass],
        searchOptions: [NSPasteboard.ReadingOptionKey: Any] = [:],
        using block: (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void
    ) {}
}
