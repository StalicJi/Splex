import AppKit
import CoreFoundation
import Darwin
import XCTest
@testable import Splex

@MainActor
final class FilePaneTests: XCTestCase {
    private var directory: URL!
    private var engine: FakeTerminalEngine!

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("SplexFilePane-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        directory = directory.resolvingSymlinksInPath()
        engine = FakeTerminalEngine()
    }

    override func tearDown() async throws {
        try FileManager.default.removeItem(at: directory)
        engine = nil
        directory = nil
    }

    func testLatestFileWinsAndKeepsWidthAndOtherTabs() async throws {
        let loads = DeferredFileLoads()
        let manager = makeManager(reader: FilePaneReader(read: { url, _ in await loads.read(url) }))
        let workspace = try newWorkspace(manager)
        let first = try XCTUnwrap(manager.selectedWorkspace?.selectedTab?.id)
        open("a.md", in: first, manager: manager)
        await loads.finish("a.md")
        try await eventually { manager.selectedWorkspace?.selectedTab?.filePane?.url.lastPathComponent == "a.md" }
        manager.setFilePaneWidth(0.4, in: workspace)
        manager.setFilePaneMode(.source, in: workspace)

        manager.newTab(in: workspace)
        let second = try XCTUnwrap(manager.selectedWorkspace?.selectedTab?.id)
        open("other.md", in: second, manager: manager)
        await loads.finish("other.md")
        try await eventually { manager.selectedWorkspace?.selectedTab?.filePane != nil }
        manager.selectTab(first, in: workspace)

        open("b.md", in: first, manager: manager)
        open("c.swift", in: first, manager: manager)
        await loads.finish("c.swift")
        try await eventually { manager.selectedWorkspace?.selectedTab?.filePane?.url.lastPathComponent == "c.swift" }
        await loads.finish("b.md")
        try await Task.sleep(for: .milliseconds(75))

        XCTAssertEqual(manager.selectedWorkspace?.selectedTab?.filePane?.url.lastPathComponent, "c.swift")
        XCTAssertEqual(manager.selectedWorkspace?.selectedTab?.filePane?.width, 0.4)
        XCTAssertEqual(manager.contents(ofFilePaneIn: first).latest?.content, .text("c.swift", encoding: .utf8, bytes: 7))
        XCTAssertEqual(manager.workspace(workspace)?.tabs.first { $0.id == second }?.filePane?.url.lastPathComponent, "other.md")
        open("fresh.md", in: first, manager: manager)
        await loads.finish("fresh.md")
        try await eventually { manager.selectedWorkspace?.selectedTab?.filePane?.url.lastPathComponent == "fresh.md" }
        XCTAssertEqual(manager.selectedWorkspace?.selectedTab?.filePane?.mode, .preview)
    }

    func testFileLimitsAndEncodingsAndNonRegularFiles() async throws {
        let reader = FilePaneReader()
        func expect(_ url: URL, _ content: FilePaneSnapshot.Content) async {
            let read = await reader.read(url, nil)
            XCTAssertEqual(read?.content, content, url.lastPathComponent)
        }
        let exactSize = FilePaneReader.byteLimit
        let exact = String(repeating: "a", count: exactSize)
        await expect(try file("exact.txt", exact), .text(exact, encoding: .utf8, bytes: exactSize))
        await expect(try file("large.txt", exact + "b"), .tooLarge(exactSize + 1))
        let markdown = String(repeating: "a", count: 600 * 1024)
        await expect(try file("long.md", markdown), .text(markdown, encoding: .utf8, bytes: 600 * 1024))
        await expect(try file("binary.txt", "one\0two"), .unsupported)
        let utf16 = directory.appendingPathComponent("unicode.txt")
        let content = "繁體中文 🐱"
        let utf16Bytes = try XCTUnwrap(content.data(using: .utf16))
        try utf16Bytes.write(to: utf16)
        await expect(utf16, .text(content, encoding: .utf16, bytes: utf16Bytes.count))
        let big5 = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(
            CFStringEncoding(CFStringEncodings.big5.rawValue)))
        let big5File = directory.appendingPathComponent("big5.txt")
        let big5Bytes = try XCTUnwrap("繁體中文".data(using: big5))
        try big5Bytes.write(to: big5File)
        await expect(big5File, .text("繁體中文", encoding: .big5, bytes: big5Bytes.count))
        let png = directory.appendingPathComponent("pic.png")
        try Data([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a, 0, 0, 0, 13]).write(to: png)
        await expect(png, .unsupported)

        let script = try file("script.sh", "#!/bin/sh\n")
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        await expect(script, .text("#!/bin/sh\n", encoding: .utf8, bytes: 10))
        XCTAssertEqual(TerminalLink(text: script.absoluteString, source: .osc8).decision, .deny(.unsafeFile))
        let symlink = directory.appendingPathComponent("script-link")
        try FileManager.default.createSymbolicLink(at: symlink, withDestinationURL: script)
        let resolved = await reader.read(symlink, nil)
        XCTAssertEqual(resolved?.path, script.path)
        XCTAssertEqual(resolved?.content, .text("#!/bin/sh\n", encoding: .utf8, bytes: 10))

        let fifo = directory.appendingPathComponent("pipe")
        XCTAssertEqual(mkfifo(fifo.path, 0o600), 0)
        await expect(fifo, .unsupported)
        let fifoDecision = TerminalLink(text: fifo.path, source: .detected).decision
        XCTAssertEqual(fifoDecision, .deny(.inaccessibleFile))
        await expect(directory, .unsupported)
        XCTAssertEqual(TerminalLink(text: directory.path, source: .detected).decision, .allow(directory))
        let unreadable = try file("unreadable.txt", "hello")
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: unreadable.path)
        await expect(unreadable, .unreadable)
        await expect(directory.appendingPathComponent("missing.md"), .missing)
    }

    func testPersistenceAndCorruptOptionalFieldPreserveTerminalLayout() throws {
        let pane = PaneID()
        let tab = TerminalTabModel(id: TabID(), layout: SplitTree(pane: pane), activePaneID: pane, paneSessions: [pane: SessionID()])
        let encoder = JSONEncoder()
        let decoder = JSONDecoder()
        let original = try XCTUnwrap(JSONSerialization.jsonObject(with: encoder.encode(tab)) as? [String: Any])
        XCTAssertNil(original["filePane"])
        var saved = tab
        saved.filePane = FilePaneState(path: "/file-pane-test/missing.md", mode: .source, width: 0.4, isZoomed: true)
        saved.filePaneFocused = true
        XCTAssertEqual(try decoder.decode(TerminalTabModel.self, from: encoder.encode(saved)), saved)

        for malformed: Any in ["wrong type", ["width": 0.4], ["path": "relative.md", "mode": "source", "width": 0.4, "isZoomed": false]] {
            var json = original
            json["filePane"] = malformed
            let restored = try decoder.decode(TerminalTabModel.self, from: JSONSerialization.data(withJSONObject: json))
            XCTAssertEqual(restored, tab)
        }
    }

    func testFileFollowsMovesAndMergeKeepsDestinationFile() async throws {
        let manager = makeManager()
        let source = try newWorkspace(manager)
        let file = try file("a.md", "plain")
        var tab = try XCTUnwrap(manager.selectedWorkspace?.selectedTab)
        open(file.lastPathComponent, in: tab.id, manager: manager)
        try await eventually { manager.selectedWorkspace?.selectedTab?.filePane != nil }
        manager.setFilePaneWidth(0.4, in: source)
        manager.setFilePaneMode(.source, in: source)
        manager.focusFilePane(in: source)
        manager.toggleZoom(in: source)
        tab = try XCTUnwrap(manager.selectedWorkspace?.selectedTab)

        let destination = try newWorkspace(manager, name: "B")
        let target = try XCTUnwrap(manager.selectedWorkspace?.selectedTab?.activePaneID)
        XCTAssertTrue(manager.transfer(.tab(tab.id), to: destination))
        XCTAssertEqual(manager.selectedWorkspace?.selectedTab, tab)
        XCTAssertTrue(manager.transfer(.pane(tab.activePaneID), to: source))
        XCTAssertEqual(manager.selectedWorkspace?.selectedTab?.filePane, tab.filePane)
        XCTAssertTrue(manager.transfer(.pane(tab.activePaneID), to: destination))

        var moved = try XCTUnwrap(manager.selectedWorkspace?.selectedTab)
        XCTAssertTrue(manager.move(.tab(moved.id), to: .beside(target, .right), in: destination))
        XCTAssertEqual(manager.selectedWorkspace?.selectedTab?.filePane, tab.filePane)
        let targetID = try XCTUnwrap(manager.selectedWorkspace?.selectedTab?.id)

        manager.newTab(in: destination)
        moved = try XCTUnwrap(manager.selectedWorkspace?.selectedTab)
        _ = try self.file("other.md", "# other")
        open("other.md", in: moved.id, manager: manager)
        try await eventually { manager.selectedWorkspace?.selectedTab?.filePane != nil }
        XCTAssertTrue(manager.move(.tab(moved.id), to: .beside(target, .down), in: destination))
        XCTAssertEqual(manager.selectedWorkspace?.selectedTab?.id, targetID)
        XCTAssertEqual(manager.selectedWorkspace?.selectedTab?.filePane, tab.filePane)
    }

    func testInvalidWorkspaceTransferKeepsFilePaneAndCachedContents() async throws {
        let manager = makeManager()
        let source = try newWorkspace(manager)
        let destination = try manager.createWorkspace(name: "B", workingDirectory: directory.path, linkToProject: false, select: false)
        let tab = try XCTUnwrap(manager.selectedWorkspace?.selectedTab)
        let document = try file("moving.md", "原本的檔案內容")
        open(document.lastPathComponent, in: tab.id, manager: manager)
        try await eventually { manager.selectedWorkspace?.selectedTab?.filePane?.path == document.path }
        manager.setFilePaneMode(.source, in: source)
        manager.updateFilePane(FilePaneSnapshot(path: document.path, content: .missing), in: tab.id, path: document.path)
        manager.saveFilePaneViewport(CGPoint(x: 0, y: 480), in: tab.id, path: document.path)
        let original = manager.document
        let filePane = try XCTUnwrap(manager.selectedWorkspace?.selectedTab?.filePane)
        let cached = manager.contents(ofFilePaneIn: tab.id)
        XCTAssertEqual(cached.latest?.content, .missing)
        XCTAssertNotNil(cached.lastText)
        XCTAssertEqual(cached.viewport, CGPoint(x: 0, y: 480))

        for invalidTarget in [source, WorkspaceID()] {
            for transfer: TerminalTransfer in [.tab(tab.id), .pane(tab.activePaneID)] {
                XCTAssertFalse(manager.transfer(transfer, to: invalidTarget))
                XCTAssertEqual(manager.document, original)
                let remaining = manager.contents(ofFilePaneIn: tab.id)
                XCTAssertEqual(remaining.latest, cached.latest)
                XCTAssertEqual(remaining.lastText, cached.lastText)
                XCTAssertEqual(remaining.viewport, cached.viewport)
            }
        }

        XCTAssertTrue(manager.transfer(.pane(tab.activePaneID), to: destination))
        let moved = try XCTUnwrap(manager.selectedWorkspace?.selectedTab)
        XCTAssertNotEqual(moved.id, tab.id)
        XCTAssertEqual(moved.filePane, filePane)
        let movedCache = manager.contents(ofFilePaneIn: moved.id)
        XCTAssertEqual(movedCache.latest, cached.latest)
        XCTAssertEqual(movedCache.lastText, cached.lastText)
        XCTAssertEqual(movedCache.viewport, cached.viewport)
        XCTAssertNil(manager.contents(ofFilePaneIn: tab.id).latest)
    }

    func testFileZoomPreservesBellAndAgentPromptUntilTerminalReappears() async throws {
        let manager = makeManager()
        let workspace = try newWorkspace(manager)
        let tab = try XCTUnwrap(manager.selectedWorkspace?.selectedTab)
        let sessionID = try XCTUnwrap(tab.paneSessions[tab.activePaneID])
        let session = try XCTUnwrap(engine.createdSessions.first)
        _ = try file("wait.md", "# Wait")
        open("wait.md", in: tab.id, manager: manager)
        try await eventually { manager.selectedWorkspace?.selectedTab?.filePane != nil }
        manager.focusFilePane(in: workspace)
        XCTAssertFalse(session.simulateAttention(.bell), "檔案未放大時，終端機仍看得見")
        manager.toggleZoom(in: workspace)
        XCTAssertTrue(manager.raiseAgentAlert(.waiting("等你授權"), for: sessionID))
        XCTAssertEqual(manager.attentionCount, 1)
        XCTAssertTrue(session.simulateAttention(.bell))
        XCTAssertEqual(manager.attentionCount, 1)
        manager.setAgentWaiting(AgentWaiting(text: "等你授權", since: Date()), for: sessionID)
        XCTAssertEqual(manager.status(of: sessionID, in: workspace), .waiting)
        manager.toggleZoom(in: workspace)
        XCTAssertEqual(manager.attentionCount, 0)
        XCTAssertFalse(session.simulateAttention(.bell))
    }

    func testZoomedFileIgnoresFocusFromHiddenTerminal() async throws {
        let manager = makeManager()
        let workspace = try newWorkspace(manager)
        let tab = try XCTUnwrap(manager.selectedWorkspace?.selectedTab)
        let session = try XCTUnwrap(engine.createdSessions.first)
        _ = try file("zoom.txt", "檔案文字")
        open("zoom.txt", in: tab.id, manager: manager)
        try await eventually { manager.selectedWorkspace?.selectedTab?.filePane != nil }
        manager.focusFilePane(in: workspace)
        manager.toggleZoom(in: workspace)
        XCTAssertTrue(session.simulateAttention(.bell))
        let zoomed = try XCTUnwrap(manager.selectedWorkspace?.selectedTab)
        XCTAssertTrue(zoomed.isFilePaneZoomed)
        XCTAssertTrue(zoomed.filePaneFocused)

        session.simulateFocus()

        XCTAssertEqual(manager.selectedWorkspace?.selectedTab, zoomed)
        XCTAssertEqual(manager.attentionCount, 1)
    }

    func testPreviewDestinationsAndSSHFileRequests() async throws {
        let manager = makeManager()
        let workspace = try newWorkspace(manager)
        let session = try XCTUnwrap(engine.createdSessions.first)
        let doc = try file("README.md", "text")
        let next = try file("next.md", "next")
        func destination(_ reference: String) throws -> FilePaneLink {
            FilePaneLink(try XCTUnwrap(URL(string: reference)), document: doc)
        }
        XCTAssertEqual(try destination("#paragraph"), .ignore)
        XCTAssertEqual(try destination("next.md"), .preview(TerminalLink(text: next.path, source: .detected)))
        XCTAssertEqual(try destination("next.md?x=1"), .preview(TerminalLink(text: next.path, source: .detected)))
        for url in ["https://example.com", "http://example.com", next.absoluteString, "thing://target", "javascript:fake()"] {
            XCTAssertEqual(try destination(url), .system(TerminalLink(text: url, source: .osc8)))
        }

        let relative = TerminalLink(text: "next.md", source: .detected)
        session.sshCommand = SSHCommand(arguments: ["fake-host"])
        var fallbacks: [TerminalLink] = []
        XCTAssertTrue(manager.terminalSession(session, open: relative, fallback: { fallbacks.append($0) }))
        try await Task.sleep(for: .milliseconds(75))
        XCTAssertNil(manager.workspace(workspace)?.selectedTab?.filePane)
        XCTAssertTrue(fallbacks.isEmpty)
        session.sshCommand = nil

        let png = try file("pic.png", "\0")
        XCTAssertTrue(manager.terminalSession(session, open: TerminalLink(text: "pic.png", source: .detected),
                                              fallback: { fallbacks.append($0) }))
        try await eventually { !fallbacks.isEmpty }
        XCTAssertEqual(fallbacks.first?.decision, .allow(png))
        XCTAssertNil(manager.workspace(workspace)?.selectedTab?.filePane)

        let tab = try XCTUnwrap(manager.selectedWorkspace?.selectedTab)
        let sessionID = try XCTUnwrap(tab.paneSessions[tab.activePaneID])
        manager.markLaunched(sessionID, connection: nil, command: SSHCommand(arguments: ["fake-host"]))
        XCTAssertTrue(manager.terminalSession(session, open: relative, fallback: { fallbacks.append($0) }))
        try await Task.sleep(for: .milliseconds(75))
        XCTAssertNil(manager.workspace(workspace)?.selectedTab?.filePane)
        XCTAssertEqual(fallbacks.count, 1)
    }

    private func makeManager(reader: FilePaneReader = FilePaneReader()) -> WorkspaceManager {
        WorkspaceManager(document: WorkspaceDocument(), sessions: TerminalSessionManager(engine: engine),
                         autosaver: nil, locateConversation: { _ in nil }, filePaneReader: reader)
    }

    private func newWorkspace(_ manager: WorkspaceManager, name: String = "A") throws -> WorkspaceID {
        try manager.createWorkspace(name: name, workingDirectory: directory.path, linkToProject: false)
    }

    private func file(_ name: String, _ text: String) throws -> URL {
        let url = directory.appendingPathComponent(name)
        try text.write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    private func open(_ name: String, in id: TabID, manager: WorkspaceManager) {
        let path = directory.appendingPathComponent(name).path
        manager.openFilePaneLink(TerminalLink(text: path, source: .detected), in: id) { _ in
            XCTFail("文字檔應在窗格開啟")
        }
    }

    private func eventually(_ predicate: () -> Bool) async throws {
        let clock = ContinuousClock()
        let limit = clock.now + .seconds(2)
        while !predicate(), clock.now < limit { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(predicate(), "兩秒內應更新檔案狀態")
    }
}

private actor DeferredFileLoads {
    private var handlers: [String: (URL, CheckedContinuation<FilePaneSnapshot?, Never>)] = [:]

    func read(_ url: URL) async -> FilePaneSnapshot? {
        await withCheckedContinuation { handlers[url.lastPathComponent] = (url, $0) }
    }

    func finish(_ name: String) async {
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(2)
        while handlers[name] == nil, clock.now < deadline { try? await Task.sleep(for: .milliseconds(1)) }
        guard let (url, continuation) = handlers.removeValue(forKey: name) else {
            XCTFail("沒有收到讀取 \(name) 的要求")
            return
        }
        continuation.resume(returning: FilePaneSnapshot(path: url.path, content: .text(name, encoding: .utf8, bytes: name.utf8.count)))
    }
}
