import AppKit
import XCTest
@testable import Splex

@MainActor
final class ClaudeTrustPromptTests: XCTestCase {
    func testPromptChecksTheWholeStructureAndPath() throws {
        let fixture = try TrustFolderFixture()
        let folder = try fixture.directory("專案  Cafe\u{301}")
        let target = try XCTUnwrap(ClaudeTrustTarget.resolve(directory: folder.path, home: fixture.root.path))
        for selection in [ClaudeTrustPrompt.Selection.no, .yes] {
            let screen = trustScreen(path: folder.path.precomposedStringWithCanonicalMapping, selection: selection)
            XCTAssertEqual(ClaudeTrustPrompt.selection(in: screen, target: target), selection)
            for altered in [
                screen + "\nextra",
                screen.replacingOccurrences(of: "Trust this folder?", with: "Trust this folder!"),
                screen.replacingOccurrences(of: "No, exit", with: "No,\n exit"),
                screen.replacingOccurrences(of: "No, exit", with: "No, stay"),
                screen.replacingOccurrences(of: "can run code", with: "can run files"),
                screen.replacingOccurrences(of: "esc to cancel", with: "esc to exit"),
                screen.replacingOccurrences(of: "❯ ", with: ""),
                screen.replacingOccurrences(of: selection == .yes ? "   No" : "   Yes", with: selection == .yes ? " ❯ No" : " ❯ Yes"),
                screen.replacingOccurrences(of: "專案  ", with: "專案 "),
                screen.replacingOccurrences(of: "專案  ", with: "別的  "),
                screen.replacingOccurrences(of: folder.path.precomposedStringWithCanonicalMapping, with: fixture.root.path),
                trustScreen(path: folder.path, home: true),
                "",
            ] {
                XCTAssertNil(ClaudeTrustPrompt.selection(in: altered, target: target), altered)
            }
            let wrappedAtSpace = trustScreen(path: "│ \(fixture.root.path)/專案\n │  Café", selection: selection)
            XCTAssertEqual(ClaudeTrustPrompt.selection(in: wrappedAtSpace, target: target), selection)
        }
    }

    func testRepositoryPromptChecksRootAndOpenedFromSeparately() throws {
        let fixture = try TrustFolderFixture()
        let repo = try fixture.directory("repo")
        try fixture.git(["init", "-q", repo.path])
        try fixture.git(["-C", repo.path, "-c", "user.name=Fixture", "-c", "user.email=fixture@example.invalid",
                         "commit", "--allow-empty", "-qm", "fixture"])
        let worktree = fixture.root.appendingPathComponent("worktree")
        try fixture.git(["-C", repo.path, "worktree", "add", "-q", "--detach", worktree.path])
        let child = try fixture.directory("worktree/sub")
        let repoChild = try fixture.directory("repo/sub")

        for (folder, openedFrom) in [(child, child.path), (worktree, worktree.path), (repoChild, nil)] {
            let target = try XCTUnwrap(ClaudeTrustTarget.resolve(directory: folder.path, home: fixture.root.path))
            XCTAssertEqual(target.repositoryPath, repo.path)
            for selection in [ClaudeTrustPrompt.Selection.no, .yes] {
                let screen = trustScreen(path: repo.path, repository: true, openedFrom: openedFrom, selection: selection)
                XCTAssertEqual(ClaudeTrustPrompt.selection(in: screen, target: target), selection)
                XCTAssertNil(ClaudeTrustPrompt.selection(
                    in: trustScreen(path: repo.path + "2", repository: true, openedFrom: openedFrom), target: target))
                XCTAssertNil(ClaudeTrustPrompt.selection(
                    in: trustScreen(path: fixture.root.path, repository: true, openedFrom: openedFrom), target: target))
                XCTAssertNil(ClaudeTrustPrompt.selection(
                    in: trustScreen(path: repo.path, repository: true, openedFrom: openedFrom == nil ? folder.path : nil),
                    target: target))
                if openedFrom != nil {
                    XCTAssertNil(ClaudeTrustPrompt.selection(
                        in: trustScreen(path: repo.path, repository: true, openedFrom: worktree.path + "2"), target: target))
                    let wrapped = "│ \(fixture.root.path)/re\n │ po\n │ Opened from \(folder.path)"
                    XCTAssertEqual(ClaudeTrustPrompt.selection(
                        in: trustScreen(path: wrapped, repository: true, selection: selection), target: target), selection)
                }
            }
        }
    }

    func testHomeAndUnsupportedPaths() throws {
        let fixture = try TrustFolderFixture()
        let target = try XCTUnwrap(ClaudeTrustTarget.resolve(directory: fixture.root.path, home: fixture.root.path))
        for selection in [ClaudeTrustPrompt.Selection.no, .yes] {
            XCTAssertEqual(ClaudeTrustPrompt.selection(
                in: trustScreen(path: fixture.root.path, home: true, selection: selection), target: target), selection)
        }
        XCTAssertNil(ClaudeTrustPrompt.selection(in: trustScreen(path: fixture.root.path), target: target))
        XCTAssertNil(ClaudeTrustPrompt.selection(
            in: trustScreen(path: fixture.root.path, home: true)
                .replacingOccurrences(of: "folder?", with: "repository and your home folder?"), target: target))
        for name in ["a\nb", "a\tb"] {
            let folder = try fixture.directory(name)
            XCTAssertNil(ClaudeTrustTarget.resolve(directory: folder.path, home: fixture.root.path))
        }
        try fixture.git(["init", "-q", fixture.root.path])
        let child = try fixture.directory("child")
        XCTAssertNil(ClaudeTrustTarget.resolve(directory: child.path, home: fixture.root.path))
    }

    func testWaitsForFreshStableYesAfterDown() throws {
        let h = try TrustAttemptFixture()
        h.session.trustScreenText = h.no
        h.advance(1)
        XCTAssertEqual(h.session.trustKeys, [])
        h.advance(4)
        XCTAssertEqual(h.session.trustKeys, [.down])
        h.session.trustScreenText = h.yes
        h.advance(1)
        h.session.trustScreenText = h.no
        h.advance(3)
        XCTAssertEqual(h.session.trustKeys, [.down])
        h.advance(2)
        XCTAssertEqual(h.session.trustKeys, [.down, .down])
        h.session.trustScreenText = h.yes
        h.advance(4)
        XCTAssertEqual(h.session.trustKeys, [.down, .down])
        h.advance(1)
        XCTAssertEqual(h.session.trustKeys, [.down, .down, .return])
    }

    func testWholeScreenMustStayStableAndBadStartupMayRecover() throws {
        let h = try TrustAttemptFixture()
        h.session.codingAgent = nil
        h.advance(1)
        h.session.codingAgent = .claude
        h.session.trustScreenText = "啟動中"
        h.advance(3)
        h.session.trustScreenText = h.yes
        h.workingDirectory = nil
        h.advance(5)
        h.workingDirectory = h.folder.path
        for i in 0..<3 {
            h.session.trustScreenText = "shell \(i)\n" + h.yes
            h.advance(3)
        }
        XCTAssertEqual(h.session.trustKeys, [])
        h.session.view.setFrameSize(NSSize(width: 200, height: 100))
        h.advance(4)
        XCTAssertEqual(h.session.trustKeys, [])
        h.advance(1)
        XCTAssertEqual(h.session.trustKeys, [.return])
    }

    func testWrongWorkingDirectoryWaitsUntilDeadline() throws {
        let h = try TrustAttemptFixture()
        h.session.trustScreenText = h.yes
        h.workingDirectory = h.fixture.root.path
        h.advance(121)
        h.workingDirectory = h.folder.path
        h.advance(10)
        XCTAssertEqual(h.session.trustKeys, [])
        XCTAssertEqual(h.stop, .expired)
    }

    func testDialogBetweenChecksAndGapsResetStability() throws {
        let h = try TrustAttemptFixture()
        h.session.trustScreenText = h.yes
        h.advance(4)
        h.dialogRevision += 2
        h.advance(4)
        XCTAssertEqual(h.session.trustKeys, [])
        h.now += 5
        h.advance(4)
        XCTAssertEqual(h.session.trustKeys, [])
        h.advance(1)
        XCTAssertEqual(h.session.trustKeys, [.return])
    }

    func testPermanentStopsAndRetryLimit() throws {
        for reason in [ClaudeTrustAttempt.Stop.userInput, .closed, .processChanged, .binding, .targetChanged, .downLimit] {
            let h = try TrustAttemptFixture()
            h.session.trustScreenText = h.no
            h.advance(2)
            switch reason {
            case .userInput: h.session.hasUserInteraction = true
            case .closed: h.isLive = false
            case .processChanged: h.session.foregroundProcessID = 82
            case .binding: h.session.blockedTrustKey = .down
            case .targetChanged:
                try FileManager.default.moveItem(at: h.folder, to: h.fixture.root.appendingPathComponent("old"))
                _ = try h.fixture.directory("folder")
            default: break
            }
            h.advance(30)
            XCTAssertEqual(h.stop, reason)
            XCTAssertEqual(h.session.trustKeys, reason == .downLimit ? [.down, .down, .down] : [])
            h.session.hasUserInteraction = false
            h.isLive = true
            h.session.foregroundProcessID = 81
            h.session.blockedTrustKey = nil
            h.session.trustScreenText = h.yes
            h.advance(10)
            XCTAssertFalse(h.session.trustKeys.contains(.return))
        }
    }
}

@MainActor
private final class TrustAttemptFixture {
    let fixture: TrustFolderFixture
    let folder: URL
    let target: ClaudeTrustTarget
    let session = FakeTerminalSession(configuration: .init())
    var workingDirectory: String?
    var isLive = true
    var dialogRevision = 0
    var dialogOpen = false
    var observedDialog: (() -> ClaudeTrustAttempt.Dialog)?
    var now = 0.0
    var stop: ClaudeTrustAttempt.Stop?
    var no: String { trustScreen(path: folder.path) }
    var yes: String { trustScreen(path: folder.path, selection: .yes) }

    private lazy var attempt = ClaudeTrustAttempt(
        session: session, target: target, startedAt: 0,
        isLive: { [unowned self] _ in isLive },
        clock: { [unowned self] in now },
        dialog: { [unowned self] in observedDialog?() ?? .init(isOpen: dialogOpen, revision: dialogRevision) },
        startDate: { _ in Date(timeIntervalSince1970: 1) },
        workingDirectory: { [unowned self] _ in workingDirectory })

    init() throws {
        fixture = try TrustFolderFixture()
        folder = try fixture.directory("folder")
        target = try XCTUnwrap(ClaudeTrustTarget.resolve(directory: folder.path, home: fixture.root.path))
        workingDirectory = folder.path
        session.foregroundProcessID = 81
        session.codingAgent = .claude
    }

    func advance(_ checks: Int) {
        for _ in 0..<checks {
            now += 0.25
            if stop == nil { stop = attempt.check() }
        }
    }
}

final class TrustFolderFixture {
    let root: URL

    init() throws {
        let temporary = FileManager.default.temporaryDirectory
        let path = try XCTUnwrap(realpath(temporary.path, nil))
        defer { free(path) }
        root = URL(fileURLWithPath: String(cString: path), isDirectory: true).appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    deinit { try? FileManager.default.removeItem(at: root) }

    func directory(_ name: String) throws -> URL {
        let folder = root.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    func git(_ arguments: [String]) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.environment = ["HOME": root.path, "PATH": "/usr/bin:/bin", "GIT_CONFIG_NOSYSTEM": "1"]
        process.arguments = arguments
        try process.run()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0, arguments.joined(separator: " "))
    }
}

func trustScreen(
    path: String, repository: Bool = false, openedFrom: String? = nil, home: Bool = false,
    selection: ClaudeTrustPrompt.Selection = .no
) -> String {
    let kind = repository ? "repository" : "folder"
    return [
        "shell",
        " Trust this \(kind)?",
        "",
        " \(path)",
        openedFrom.map { " Opened from \($0)" },
        home ? " This is your home folder, so Yes lasts for this session only." : nil,
        "",
        " Files here can run code without asking. Learn more",
        "",
        selection == .no ? " ❯ No, exit" : "   No, exit",
        selection == .yes ? " ❯ Yes, I trust this \(kind)" : "   Yes, I trust this \(kind)",
        "",
        " enter to confirm · esc to cancel",
    ].compactMap { $0 }.joined(separator: "\n")
}

extension ClaudeTrustPromptTests {
    func testRelativeWorktreeBareRepositoryAndSubmodule() throws {
        let fixture = try TrustFolderFixture()
        let repo = try fixture.committedRepository("repo")
        let origin = try fixture.committedRepository("origin")
        try fixture.git(["-C", repo.path, "-c", "protocol.file.allow=always", "submodule", "add", "-q", origin.path, "submodule"])
        let submodule = repo.appendingPathComponent("submodule")
        let subdirectory = try fixture.directory("repo/submodule/child")

        let worktree = fixture.root.appendingPathComponent("relative")
        try fixture.git(["-C", repo.path, "worktree", "add", "-q", "--detach", worktree.path])
        let metadata = repo.appendingPathComponent(".git/worktrees/relative")
        try "gitdir: ../repo/.git/worktrees/relative\n".write(
            to: worktree.appendingPathComponent(".git"), atomically: true, encoding: .utf8)
        try "../../../../relative/.git\n".write(
            to: metadata.appendingPathComponent("gitdir"), atomically: true, encoding: .utf8)
        try "../..\n".write(to: metadata.appendingPathComponent("commondir"), atomically: true, encoding: .utf8)

        let bare = fixture.root.appendingPathComponent("bare")
        try fixture.git(["clone", "-q", "--bare", origin.path, bare.path])
        let bareWorktree = fixture.root.appendingPathComponent("bare-worktree")
        try fixture.git(["-C", bare.path, "worktree", "add", "-q", "--detach", bareWorktree.path])
        for (directory, root, openedFrom) in [
            (submodule, submodule, nil), (subdirectory, submodule, nil),
            (worktree, repo, worktree.path), (bareWorktree, bare, bareWorktree.path),
        ] {
            let target = try XCTUnwrap(ClaudeTrustTarget.resolve(directory: directory.path, home: fixture.root.path))
            XCTAssertEqual(target.repositoryPath, root.path)
            for selection in [ClaudeTrustPrompt.Selection.no, .yes] {
                XCTAssertEqual(ClaudeTrustPrompt.selection(
                    in: trustScreen(path: root.path, repository: true, openedFrom: openedFrom, selection: selection),
                    target: target), selection)
            }
        }

        try "../../../../another/.git\n".write(
            to: metadata.appendingPathComponent("gitdir"), atomically: true, encoding: .utf8)
        XCTAssertNil(ClaudeTrustTarget.resolve(directory: worktree.path, home: fixture.root.path))
        for invalid in ["bad", "gitdir: missing", "gitdir: ", "gitdir: missing\nmore"] {
            try invalid.write(to: worktree.appendingPathComponent(".git"), atomically: true, encoding: .utf8)
            XCTAssertNil(ClaudeTrustTarget.resolve(directory: worktree.path, home: fixture.root.path))
        }
    }

    func testActualSheetAndModalEventsResetATimerBetweenChecks() throws {
        let h = try TrustAttemptFixture()
        let dialogs = ClaudeTrustDialogs()
        defer { dialogs.stop() }
        h.observedDialog = { dialogs.state }
        h.session.trustScreenText = h.yes
        h.advance(4)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 480, height: 320),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let sheet = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 260, height: 160),
                             styleMask: [.titled], backing: .buffered, defer: false)
        sheet.isReleasedWhenClosed = false
        defer { sheet.close() }
        let beforeSheet = dialogs.state.revision
        window.beginSheet(sheet)
        XCTAssertTrue(dialogs.state.isOpen)
        window.endSheet(sheet)
        XCTAssertFalse(dialogs.state.isOpen)
        XCTAssertGreaterThanOrEqual(dialogs.state.revision, beforeSheet + 2)
        h.advance(4)
        XCTAssertEqual(h.session.trustKeys, [])

        let beforeModal = dialogs.state.revision
        let timer = Timer(timeInterval: 0.01, repeats: false) { _ in
            MainActor.assumeIsolated {
                XCTAssertTrue(dialogs.state.isOpen)
                NSApp.stopModal(withCode: .cancel)
            }
        }
        RunLoop.main.add(timer, forMode: .modalPanel)
        XCTAssertEqual(NSApp.runModal(for: sheet), .cancel)
        sheet.orderOut(nil)
        XCTAssertFalse(dialogs.state.isOpen)
        XCTAssertGreaterThanOrEqual(dialogs.state.revision, beforeModal + 2)
        h.advance(4)
        XCTAssertEqual(h.session.trustKeys, [])
        h.advance(1)
        XCTAssertEqual(h.session.trustKeys, [.return])
    }

    func testPermanentStopsAtEachStageAndWhenForegroundProgramChangesBack() throws {
        for stage in 0..<3 {
            for reason in [ClaudeTrustAttempt.Stop.userInput, .closed, .processChanged, .expired] {
                let h = try TrustAttemptFixture()
                h.session.trustScreenText = stage == 0 ? "啟動中" : h.no
                h.advance(stage == 2 ? 5 : 4)
                if stage == 2 {
                    h.session.trustScreenText = h.yes
                    h.advance(4)
                }
                let earlierKeys = h.session.trustKeys
                switch reason {
                case .userInput: h.session.hasUserInteraction = true
                case .closed: h.isLive = false
                case .processChanged: h.session.codingAgent = .codex
                case .expired: h.now = 30
                default: XCTFail("未預期的停手原因")
                }
                h.advance(1)
                XCTAssertEqual(h.stop, reason)
                h.session.hasUserInteraction = false
                h.isLive = true
                h.session.codingAgent = .claude
                h.session.trustScreenText = h.yes
                h.advance(6)
                XCTAssertEqual(h.session.trustKeys, earlierKeys)
            }
        }
    }

    func testDialogOpenPastDeadlineAndReturnBindingAreIndependentStops() throws {
        let h = try TrustAttemptFixture()
        h.session.trustScreenText = h.yes
        h.dialogOpen = true
        h.advance(121)
        h.dialogOpen = false
        h.advance(6)
        XCTAssertEqual(h.stop, .expired)
        XCTAssertEqual(h.session.trustKeys, [])

        let bound = try TrustAttemptFixture()
        bound.session.trustScreenText = bound.yes
        bound.session.blockedTrustKey = .return
        bound.advance(5)
        bound.session.blockedTrustKey = nil
        bound.advance(5)
        XCTAssertEqual(bound.stop, .binding)
        XCTAssertEqual(bound.session.trustKeys, [])
    }

    func testRenamedRepositoryOrDirectoryInodeCannotUseTheOldApproval() throws {
        for stage in 0..<3 {
            for replaceRepo in [true, false] {
                let fixture = try TrustFolderFixture()
                let repo = try fixture.committedRepository("repo")
                let worktree = fixture.root.appendingPathComponent("checkout")
                try fixture.git(["-C", repo.path, "worktree", "add", "-q", "--detach", worktree.path])
                let target = try XCTUnwrap(ClaudeTrustTarget.resolve(directory: worktree.path, home: fixture.root.path))
                let session = FakeTerminalSession(configuration: .init())
                session.codingAgent = .claude
                session.foregroundProcessID = 71
                var now = 0.0
                let attempt = ClaudeTrustAttempt(
                    session: session, target: target, startedAt: now, isLive: { _ in true },
                    clock: { now }, dialog: { .init(isOpen: false, revision: 0) },
                    startDate: { _ in Date(timeIntervalSince1970: 1) }, workingDirectory: { _ in worktree.path })
                let no = trustScreen(path: repo.path, repository: true, openedFrom: worktree.path)
                let yes = trustScreen(path: repo.path, repository: true, openedFrom: worktree.path, selection: .yes)
                session.trustScreenText = stage > 0 ? no : "啟動中"
                for _ in 0..<(stage == 2 ? 5 : 4) {
                    now += 0.25
                    XCTAssertNil(attempt.check())
                }
                let early = session.trustKeys
                let changed = replaceRepo ? repo : worktree
                let moved = fixture.root.appendingPathComponent("moved")
                try FileManager.default.moveItem(at: changed, to: moved)
                try FileManager.default.createDirectory(at: changed, withIntermediateDirectories: false)
                try FileManager.default.moveItem(
                    at: moved.appendingPathComponent(".git"), to: changed.appendingPathComponent(".git"))
                session.trustScreenText = yes
                for _ in 0..<4 {
                    now += 0.25
                    XCTAssertNil(attempt.check())
                }
                now += 0.25
                XCTAssertEqual(attempt.check(), .targetChanged)
                XCTAssertEqual(session.trustKeys, early)
            }
        }
    }
}

extension TrustFolderFixture {
    func committedRepository(_ name: String) throws -> URL {
        let repo = try directory(name)
        try git(["init", "-q", repo.path])
        try git(["-C", repo.path, "-c", "user.name=Fixture", "-c", "user.email=fixture@example.invalid",
                 "commit", "--allow-empty", "-qm", "fixture"])
        return repo
    }
}

extension ClaudeTrustPromptTests {
    func testDialogBlocksKeysAtEachStageAndClosingItStartsANewWait() throws {
        for stage in 0..<3 {
            let h = try TrustAttemptFixture()
            h.session.trustScreenText = stage == 0 ? "" : h.no
            h.advance(stage == 2 ? 5 : 4)
            h.dialogOpen = true
            h.dialogRevision += 1
            h.session.trustScreenText = h.yes
            let previous = h.session.trustKeys
            h.advance(20)
            XCTAssertEqual(h.session.trustKeys, previous)
            XCTAssertNil(h.stop)
            h.dialogOpen = false
            h.dialogRevision += 1
            h.advance(4)
            XCTAssertEqual(h.session.trustKeys, previous)
            h.advance(1)
            XCTAssertEqual(h.session.trustKeys, previous + [.return])
        }
    }
}

extension ClaudeTrustPromptTests {
    func testCopiedWorktreeWithAnExistingBacklinkIsRejected() throws {
        let fixture = try TrustFolderFixture()
        let repo = try fixture.committedRepository("repo")
        let original = fixture.root.appendingPathComponent("original")
        let copy = fixture.root.appendingPathComponent("copy")
        try fixture.git(["-C", repo.path, "worktree", "add", "-q", "--detach", original.path])
        try FileManager.default.copyItem(at: original, to: copy)

        XCTAssertEqual(ClaudeTrustTarget.resolve(directory: original.path, home: fixture.root.path)?.repositoryPath, repo.path)
        XCTAssertNil(ClaudeTrustTarget.resolve(directory: copy.path, home: fixture.root.path))

        let agents = NewWorkspaceAgents(home: fixture.root, defaults: nil)
        let form = CreateWorkspaceForm(defaultDirectory: copy.path, agents: agents)
        form.agentMenu.selectItem(withTitle: "claude")
        form.changeAgent()
        XCTAssertEqual(form.trustNote.stringValue, "")
        XCTAssertNil(form.trustNote.toolTip)
    }

    func testTrustActivityIsHeldUntilEachKindOfAttemptEnds() throws {
        let reasons: [ClaudeTrustAttempt.Stop] = [
            .expired, .closed, .userInput, .processChanged, .targetChanged, .binding, .downLimit, .confirmed, .appTermination,
        ]
        for reason in reasons {
            let h = try TrustAttemptFixture()
            let activity = RecordingTrustActivity()
            let automation = ClaudeTrustAutomation(
                clock: { h.now }, startDate: { _ in Date(timeIntervalSince1970: 1) },
                workingDirectory: { _ in h.workingDirectory }, activity: activity)
            defer { automation.stop() }
            let id = SessionID()
            h.session.trustScreenText = reason == .downLimit ? h.no : h.yes
            automation.start(id: id, session: h.session, target: h.target, startedAt: h.now, isLive: { _ in h.isLive })
            XCTAssertTrue(activity.isHeld, reason.rawValue)

            h.now += 0.25
            automation.checkAttempts()
            switch reason {
            case .expired: h.now = 30
            case .closed: h.isLive = false
            case .userInput: h.session.hasUserInteraction = true
            case .processChanged: h.session.foregroundProcessID = 82
            case .targetChanged:
                try FileManager.default.moveItem(at: h.folder, to: h.fixture.root.appendingPathComponent("old"))
                _ = try h.fixture.directory("folder")
            case .binding: h.session.blockedTrustKey = .return
            case .appTermination: automation.stop()
            case .downLimit, .confirmed: break
            }
            for _ in 0..<24 {
                h.now += 0.25
                automation.checkAttempts()
            }
            XCTAssertFalse(activity.isHeld, reason.rawValue)
            XCTAssertEqual(activity.begins, 1, reason.rawValue)
            XCTAssertEqual(activity.ends, 1, reason.rawValue)
        }
    }

    func testTrustActivityStaysHeldUntilTheLastAttemptEnds() throws {
        let h = try TrustAttemptFixture()
        let activity = RecordingTrustActivity()
        let automation = ClaudeTrustAutomation(
            clock: { h.now }, startDate: { _ in Date(timeIntervalSince1970: 1) },
            workingDirectory: { _ in h.folder.path }, activity: activity)
        defer { automation.stop() }
        let second = FakeTerminalSession(configuration: .init())
        automation.start(id: SessionID(), session: h.session, target: h.target, startedAt: h.now, isLive: { _ in true })
        automation.start(id: SessionID(), session: second, target: h.target, startedAt: h.now, isLive: { _ in true })
        XCTAssertEqual(activity.begins, 1)
        XCTAssertTrue(activity.isHeld)

        h.session.hasUserInteraction = true
        automation.checkAttempts()
        XCTAssertTrue(activity.isHeld)
        XCTAssertEqual(activity.ends, 0)

        second.hasUserInteraction = true
        automation.checkAttempts()
        XCTAssertFalse(activity.isHeld)
        XCTAssertEqual(activity.ends, 1)
    }

    func testRealTimerDrivesTheAutomation() throws {
        let h = try TrustAttemptFixture()
        h.session.trustScreenText = h.yes
        let automation = ClaudeTrustAutomation(
            startDate: { _ in Date(timeIntervalSince1970: 1) }, workingDirectory: { _ in h.folder.path })
        defer { automation.stop() }
        let startedAt = ClaudeTrustAutomation.now()
        automation.start(id: SessionID(), session: h.session, target: h.target, startedAt: startedAt, isLive: { _ in true })
        while h.session.trustKeys.isEmpty, ClaudeTrustAutomation.now() - startedAt < 2.5 {
            RunLoop.main.run(until: Date().addingTimeInterval(0.025))
        }
        XCTAssertEqual(h.session.trustKeys, [.return])
        XCTAssertGreaterThanOrEqual(ClaudeTrustAutomation.now() - startedAt, 1)
    }
}

@MainActor
private final class RecordingTrustActivity: ActivityHolding {
    private(set) var begins = 0
    private(set) var ends = 0

    var isHeld: Bool { begins > ends }

    func begin() { begins += 1 }
    func end() { ends += 1 }
}
