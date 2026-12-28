import AppKit
import OSLog

struct ClaudeTrustTarget: Equatable {
    private struct Directory: Equatable {
        let path: String
        let device: dev_t
        let inode: ino_t

        init?(_ location: String) {
            guard let resolved = realpath(location, nil) else { return nil }
            defer { free(resolved) }
            let path = String(cString: resolved)
            var info = stat()
            guard stat(path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR,
                  !path.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else { return nil }
            self.path = path
            device = info.st_dev
            inode = info.st_ino
        }
    }

    private let enteredDirectory: String
    private let homeDirectory: String
    private let folder: Directory
    private let repository: Directory?
    let isWorktree: Bool
    let isHome: Bool

    var folderPath: String { folder.path }
    var repositoryPath: String? { repository?.path }
    var disclosedRepositoryPath: String? { repositoryPath == folderPath ? nil : repositoryPath }

    func isStillCurrent() -> Bool {
        self == Self.resolve(directory: enteredDirectory, home: homeDirectory)
    }

    static func resolve(directory: String, home: String) -> Self? {
        guard !directory.isEmpty, !directory.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains),
              let folder = Directory((directory as NSString).standardizingPath) else { return nil }
        let physicalHome = Directory(home)?.path ?? home
        let isHome = folder.path == physicalHome
        var ancestor = folder.path
        var repository: Directory?
        var isWorktree = false
        while true {
            let marker = append(".git", to: ancestor)
            var info = stat()
            if lstat(marker, &info) == 0 {
                guard let root = repositoryRoot(marker: marker, ancestor: ancestor) else { return nil }
                repository = root.directory
                isWorktree = root.isWorktree
                break
            }
            guard errno == ENOENT else { return nil }
            if ancestor == "/" { break }
            ancestor = (ancestor as NSString).deletingLastPathComponent
        }
        guard repository?.path != physicalHome || isHome else { return nil }
        return Self(
            enteredDirectory: directory, homeDirectory: home, folder: folder, repository: repository,
            isWorktree: isWorktree, isHome: isHome)
    }

    private static func repositoryRoot(marker: String, ancestor: String) -> (directory: Directory, isWorktree: Bool)? {
        if Directory(marker) != nil {
            return Directory(ancestor).map { ($0, false) }
        }
        guard let pointer = pathLine(at: marker), pointer.hasPrefix("gitdir: "), pointer.count > "gitdir: ".count,
              let metadata = Directory(append(String(pointer.dropFirst("gitdir: ".count)), to: ancestor)) else { return nil }
        let commonFile = append("commondir", to: metadata.path)
        var info = stat()
        if lstat(commonFile, &info) != 0 {
            guard errno == ENOENT else { return nil }
            return Directory(ancestor).map { ($0, false) }
        }

        // Worktree 的反向連結必須指回這一份 .git，避免認錯另一個 checkout。
        guard let backlink = pathLine(at: append("gitdir", to: metadata.path)),
              let resolved = realpath(append(backlink, to: metadata.path), nil) else { return nil }
        defer { free(resolved) }
        guard let resolvedMarker = realpath(marker, nil) else { return nil }
        defer { free(resolvedMarker) }
        guard String(cString: resolved) == String(cString: resolvedMarker),
              let common = pathLine(at: commonFile),
              let commonDirectory = Directory(append(common, to: metadata.path)) else { return nil }
        if (commonDirectory.path as NSString).lastPathComponent == ".git" {
            return Directory((commonDirectory.path as NSString).deletingLastPathComponent).map { ($0, true) }
        }
        return (commonDirectory, true)
    }

    private static func append(_ path: String, to directory: String) -> String {
        path.hasPrefix("/") ? path : (directory as NSString).appendingPathComponent(path)
    }

    private static func pathLine(at path: String) -> String? {
        var info = stat()
        guard stat(path, &info) == 0, info.st_mode & S_IFMT == S_IFREG, (1...8192).contains(info.st_size),
              var text = try? String(contentsOfFile: path, encoding: .utf8) else { return nil }
        if text.hasSuffix("\n") { text.removeLast() }
        guard !text.isEmpty, !text.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else { return nil }
        return text
    }
}

enum ClaudeTrustPrompt {
    enum Selection { case no, yes }

    private static let folderTitle = "Trust this folder?"
    private static let repoTitle = "Trust this repository?"
    private static let help = "Files here can run code without asking. Learn more"
    private static let homeNotice = "This is your home folder, so Yes lasts for this session only."
    private static let footer = "enter to confirm · esc to cancel"

    static func selection(in screen: String, target: ClaudeTrustTarget) -> Selection? {
        let lines = screen.split(separator: "\n").map { $0.drop(while: { $0 == " " }) }.filter { !$0.isEmpty }
        guard let start = lines.lastIndex(where: { $0.hasPrefix("Trust this ") }),
              lines.count - start >= 6,
              trim(lines[lines.count - 1]) == footer else { return nil }

        let title = trim(lines[start])
        var paths: [String]
        let yes: String
        switch title {
        case folderTitle:
            guard !target.isWorktree, target.repositoryPath == nil || target.repositoryPath == target.folderPath else {
                return nil
            }
            paths = [target.folderPath]
            yes = "Yes, I trust this folder"
        case repoTitle:
            guard let repository = target.repositoryPath else { return nil }
            paths = [repository]
            if target.isWorktree { paths.append("Opened from " + target.folderPath) }
            yes = "Yes, I trust this repository"
        default: return nil
        }

        let noLine = trim(lines[lines.count - 3])
        let yesLine = trim(lines[lines.count - 2])
        let selection: Selection
        switch (noLine, yesLine) {
        case ("❯ No, exit", yes): selection = .no
        case ("No, exit", "❯ " + yes): selection = .yes
        default: return nil
        }

        let body = lines[(start + 1)..<(lines.count - 3)]
        guard let helpStart = body.firstIndex(where: { $0.hasPrefix("Files ") || $0 == "Files" }),
              body[helpStart...].map(trim).joined(separator: " ") == help else { return nil }
        var pathLines = body[..<helpStart]
        if title == folderTitle, target.isHome {
            guard let noticeStart = pathLines.firstIndex(where: { $0.hasPrefix("This ") || $0 == "This" }),
                  pathLines[noticeStart...].map(trim).joined(separator: " ") == homeNotice else { return nil }
            pathLines = pathLines[..<noticeStart]
        }
        return pathsMatch(pathLines, expected: paths) ? selection : nil
    }

    private static func trim(_ line: Substring) -> String {
        line.trimmingCharacters(in: CharacterSet(charactersIn: " "))
    }

    private static func pathsMatch(_ lines: ArraySlice<Substring>, expected: [String]) -> Bool {
        let normalized = lines.map { $0.precomposedStringWithCanonicalMapping }
        let paths = expected.map(\.precomposedStringWithCanonicalMapping)
        guard normalized.contains(where: { $0.hasPrefix("│ ") }) else { return normalized == paths }
        guard normalized.allSatisfy({ $0.hasPrefix("│ ") }) else { return false }

        // 每一條路徑獨立接回去，只有同一條路徑的折行接縫允許空白差異。
        var fragments = normalized.map { $0.dropFirst(2) }[...]
        for path in paths {
            var remainder = path[...]
            var continued = false
            while true {
                guard let fragment = fragments.popFirst(), !fragment.isEmpty else { return false }
                let line = continued ? fragment.drop(while: { $0 == " " }) : fragment
                if line == remainder { break }
                let prefix = line.dropLast(line.reversed().prefix(while: { $0 == " " }).count)
                guard !prefix.isEmpty, remainder.hasPrefix(prefix) else { return false }
                remainder = remainder.dropFirst(prefix.count).drop(while: { $0 == " " })
                guard !remainder.isEmpty else { return false }
                continued = true
            }
        }
        return fragments.isEmpty
    }
}

@MainActor
final class ClaudeTrustAttempt {
    enum Stop: String {
        case expired, closed, userInput, processChanged, targetChanged, binding, downLimit, confirmed, appTermination
    }

    struct Dialog {
        let isOpen: Bool
        let revision: Int
    }

    private struct ProcessIdentity: Equatable {
        let pid: pid_t
        let started: Date
    }

    private struct Screen {
        let text: String
        let size: NSSize
        let selection: ClaudeTrustPrompt.Selection

        func matches(_ other: Screen) -> Bool {
            size == other.size && text.utf8.elementsEqual(other.text.utf8)
        }
    }

    private enum Observation {
        case wait
        case stop(Stop)
        case screen(Screen)
    }

    private weak var session: (any TerminalSession)?
    private let target: ClaudeTrustTarget
    private let startedAt: TimeInterval
    private let isLive: (any TerminalSession) -> Bool
    private let clock: () -> TimeInterval
    private let dialog: () -> Dialog
    private let startDate: (pid_t) -> Date?
    private let workingDirectory: (pid_t) -> String?
    private var priorCheck: TimeInterval?
    private var dialogRevision: Int?
    private var process: ProcessIdentity?
    private var stable: (screen: Screen, since: TimeInterval)?
    private var downCount = 0

    init(
        session: any TerminalSession, target: ClaudeTrustTarget, startedAt: TimeInterval,
        isLive: @escaping (any TerminalSession) -> Bool,
        clock: @escaping () -> TimeInterval, dialog: @escaping () -> Dialog,
        startDate: @escaping (pid_t) -> Date? = ProcessDetails.startDate,
        workingDirectory: @escaping (pid_t) -> String? = ProcessDetails.workingDirectory
    ) {
        self.session = session
        self.target = target
        self.startedAt = startedAt
        self.isLive = isLive
        self.clock = clock
        self.dialog = dialog
        self.startDate = startDate
        self.workingDirectory = workingDirectory
    }

    func check() -> Stop? {
        let now = clock()
        let dialog = dialog()
        if let priorCheck, now - priorCheck > 0.5 { stable = nil }
        if dialogRevision != dialog.revision { stable = nil }
        priorCheck = now
        dialogRevision = dialog.revision

        switch observe(now: now, dialog: dialog) {
        case .stop(let reason): return reason
        case .wait: stable = nil
        case .screen(let screen):
            if let stable, stable.screen.matches(screen) {
                if now - stable.since >= 1 { return sendKey(after: screen) }
            } else {
                stable = (screen, clock())
            }
        }
        return nil
    }

    private func observe(now: TimeInterval, dialog: Dialog) -> Observation {
        guard now - startedAt < 30 else { return .stop(.expired) }
        guard let session, isLive(session) else { return .stop(.closed) }
        guard !session.hasUserInteraction else { return .stop(.userInput) }

        let pid = session.foregroundProcessID
        let foreground: ProcessIdentity?
        if let pid, session.codingAgent == .claude, session.foregroundProcessID == pid, let started = startDate(pid) {
            foreground = ProcessIdentity(pid: pid, started: started)
        } else {
            foreground = nil
        }
        if let process, process != foreground { return .stop(.processChanged) }
        guard let foreground else { return .wait }
        process = foreground
        guard !dialog.isOpen, let cwd = workingDirectory(foreground.pid),
              cwd.precomposedStringWithCanonicalMapping == target.folderPath.precomposedStringWithCanonicalMapping else {
            return .wait
        }
        let text = session.activeScreenText()
        guard let selection = ClaudeTrustPrompt.selection(in: text, target: target) else { return .wait }
        return .screen(Screen(text: text, size: session.view.frame.size, selection: selection))
    }

    private func sendKey(after screen: Screen) -> Stop? {
        stable = nil
        let dialog = dialog()
        // 再核對目錄的身分與畫面，從檢查到送鍵都在同一個主執行緒呼叫中。
        guard target.isStillCurrent() else { return .targetChanged }
        switch observe(now: clock(), dialog: dialog) {
        case .stop(let reason): return reason
        case .wait: return nil
        case .screen(let current):
            guard dialog.revision == dialogRevision, current.matches(screen), let session else { return nil }
            if current.selection == .no, downCount == 3 { return .downLimit }
            let key: TerminalPromptKey = current.selection == .no ? .down : .return
            guard clock() - startedAt < 30 else { return .expired }
            guard session.sendPromptKey(key) else { return .binding }
            if key == .return { return .confirmed }
            downCount += 1
            return nil
        }
    }

    func logStop(_ reason: Stop) {
        Self.logger.info("Claude 信任提示結束：\(reason.rawValue, privacy: .public)，目錄 \(self.target.folderPath, privacy: .private)")
    }

    private static let logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "Splex", category: "ClaudeTrustPrompt")
}

@MainActor
final class ClaudeTrustDialogs: NSObject {
    private var revision = 0
    private var modalDepth = 0
    private var observer: CFRunLoopObserver?

    override init() {
        super.init()
        for name in [NSWindow.willBeginSheetNotification, NSWindow.didEndSheetNotification] {
            NotificationCenter.default.addObserver(self, selector: #selector(sheetChanged), name: name, object: nil)
        }
        let activities = CFRunLoopActivity.entry.rawValue | CFRunLoopActivity.exit.rawValue
        observer = CFRunLoopObserverCreateWithHandler(nil, activities, true, 0) { [weak self] _, activity in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.revision += 1
                self.modalDepth += activity == .entry ? 1 : -1
            }
        }
        CFRunLoopAddObserver(CFRunLoopGetMain(), observer, CFRunLoopMode(RunLoop.Mode.modalPanel.rawValue as CFString))
    }

    @objc private func sheetChanged() { revision += 1 }

    var state: ClaudeTrustAttempt.Dialog {
        .init(isOpen: modalDepth > 0 || NSApp.modalWindow != nil || NSApp.windows.contains { $0.attachedSheet != nil },
              revision: revision)
    }

    func stop() {
        NotificationCenter.default.removeObserver(self)
        if let observer { CFRunLoopObserverInvalidate(observer) }
        observer = nil
    }
}

@MainActor
final class ClaudeTrustAutomation {
    private let dialogs = ClaudeTrustDialogs()
    private var attempts: [SessionID: ClaudeTrustAttempt] = [:]
    private var timer: Timer?
    private let activity: ActivityHolding
    let clock: () -> TimeInterval
    private let startDate: (pid_t) -> Date?
    private let workingDirectory: (pid_t) -> String?

    init(
        clock: @escaping () -> TimeInterval = ClaudeTrustAutomation.now,
        startDate: @escaping (pid_t) -> Date? = ProcessDetails.startDate,
        workingDirectory: @escaping (pid_t) -> String? = ProcessDetails.workingDirectory,
        activity: ActivityHolding = ProcessActivityHolder()
    ) {
        self.clock = clock
        self.startDate = startDate
        self.workingDirectory = workingDirectory
        self.activity = activity
    }

    nonisolated static func now() -> TimeInterval {
        Double(clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW)) / 1_000_000_000
    }

    func start(
        id: SessionID, session: any TerminalSession, target: ClaudeTrustTarget, startedAt: TimeInterval,
        isLive: @escaping (any TerminalSession) -> Bool
    ) {
        guard attempts[id] == nil else { return }
        attempts[id] = ClaudeTrustAttempt(
            session: session, target: target, startedAt: startedAt, isLive: isLive,
            clock: clock, dialog: { [dialogs] in dialogs.state }, startDate: startDate,
            workingDirectory: workingDirectory)
        guard timer == nil else { return }
        let timer = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.checkAttempts() }
        }
        self.timer = timer
        activity.begin()
        RunLoop.main.add(timer, forMode: .common)
    }

    func checkAttempts() {
        for (id, attempt) in attempts {
            if let reason = attempt.check() {
                attempt.logStop(reason)
                attempts.removeValue(forKey: id)
            }
        }
        if attempts.isEmpty { stopTimer() }
    }

    private func stopTimer() {
        guard let timer else { return }
        timer.invalidate()
        self.timer = nil
        activity.end()
    }

    func stop() {
        stopTimer()
        dialogs.stop()
        for attempt in attempts.values { attempt.logStop(.appTermination) }
        attempts.removeAll()
    }
}
