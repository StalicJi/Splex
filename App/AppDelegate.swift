import AppKit
import OSLog

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private static let logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "Splex", category: "App")

    private let terminalEngine: TerminalEngine
    private var workspaceManager: WorkspaceManager?
    private var windowController: MainWindowController?
    private var taskManager: TaskManager?
    private var departmentWrites: DepartmentWriteQueue?
    /// `splex` 指令的控制通道；作為單元測試 host 時不建立（不碰使用者的 socket）。
    private var controlService: ControlServiceAssembly?
    /// App 不在前景時把需要注意的終端機送成系統通知。
    private var attentionNotifier: AttentionNotifier?
    private var issueCommentReveal: Task<Void, Never>?

    init(terminalEngine: TerminalEngine) {
        self.terminalEngine = terminalEngine
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        MainMenu.install(on: NSApp)

        // 作為單元測試的 Host App 時不開啟視窗，測試會自行建立需要的物件。
        guard !Self.isRunningUnitTests else { return }

        // 任何終端機啟動前先準備好 socket，還原的終端機才拿得到 token。
        let control = makeControlService()
        controlService = control
        let home = FileManager.default.homeDirectoryForCurrentUser
        let cliPath = Bundle.main.bundleURL.appending(path: "Contents/Helpers/splex").path
        let agentSources = AgentSources(home: home, cliPath: cliPath)
        let (departments, departmentLoadProblem) = makeDepartmentCenter(usageReader: agentSources.usage.reader)
        let locateConversation = WorkspaceManager.foregroundAgentConversation(home: home)
        let (manager, workspaceLoadProblem) = makeWorkspaceManager(
            locateConversation: locateConversation, sessionEnvironment: control.sessionEnvironment,
            departments: departments, departmentSocketPath: control.socketPath)
        workspaceManager = manager
        let (tasks, taskLoadProblem) = makeTaskManager(workspaces: manager)
        taskManager = tasks
        manager.isTaskWorkspace = { [weak tasks] in tasks?.task(forWorkspace: $0) != nil }
        manager.restoreSessionsFromLastRun()
        if manager.workspaces.isEmpty {
            createDefaultWorkspace(in: manager)
        }

        // CLI 路徑可能因 App 搬位置而失效，背景修復 statusline 轉接腳本，不擋啟動。
        Task.detached(priority: .utility) { ClaudeUsageConnection.standard.repairScriptIfNeeded() }

        // 先建立視窗（會套用使用者選的外觀），再讀取終端機主題，主題才會對應到正確的淺色／深色。
        let controller = MainWindowController(manager: manager, agentSources: agentSources, tasks: tasks)
        controller.applyTerminalTheme(terminalEngine.terminalTheme)
        terminalEngine.onTerminalThemeChange = { [weak controller] theme in
            controller?.applyTerminalTheme(theme)
        }
        controller.showWindow(nil)
        windowController = controller
        control.start(workspaces: manager, tasks: tasks, window: controller)
        let notifier = AttentionNotifier(manager: manager, isAppActive: isUserViewingWindow)
        notifier.reveal = { [weak controller] in controller?.reveal($0) }
        notifier.revealIssue = { [weak self, weak controller] target in
            self?.issueCommentReveal?.cancel()
            self?.issueCommentReveal = Task { await controller?.revealIssueComment(target) }
        }
        controller.observeIssueActivity(
            onComment: { [weak notifier] in notifier?.notifyIssueComment($0) },
            onAssignment: { [weak notifier] in notifier?.notifyIssueAssignment($0) })
        notifier.onPermissionMissing = { [weak controller] in
            guard let window = controller?.window else { return }
            NotificationPermissionReminder.present(on: window)
        }
        notifier.start()
        attentionNotifier = notifier
        // 視窗從縮小恢復、或不再被蓋住時 App 早已在前景，不會收到 applicationDidBecomeActive，要另外接。
        NotificationCenter.default.addObserver(
            self, selector: #selector(windowDidChangeOcclusionState(_:)),
            name: NSWindow.didChangeOcclusionStateNotification, object: controller.window)
        NSApp.activate(ignoringOtherApps: true)
        Task { await tasks.reconcileOnLaunch() }

        let loadProblems = [workspaceLoadProblem, taskLoadProblem, departmentLoadProblem].compactMap { $0 }
        if !loadProblems.isEmpty, let window = controller.window {
            presentLoadProblem(loadProblems.joined(separator: "\n\n"), on: window)
        }
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        userDidReturnToWindow()
    }

    @objc private func windowDidChangeOcclusionState(_ notification: Notification) {
        userDidReturnToWindow()
    }

    /// 使用者重新看到主視窗：作用中窗格的提示視為已看到，並清掉已送出的系統通知。
    private func userDidReturnToWindow() {
        guard isUserViewingWindow() else { return }
        workspaceManager?.appDidBecomeActive()
        attentionNotifier?.appDidBecomeActive()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        !Self.isRunningUnitTests
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard terminalEngine.needsQuitConfirmation else { return .terminateNow }
        return Self.makeQuitConfirmation().runModal() == .alertFirstButtonReturn ? .terminateNow : .terminateCancel
    }

    /// 結束前的確認視窗，第一個按鈕是「結束」。標題用 App 名稱，與 App 選單相同。
    static func makeQuitConfirmation(appName: String = ProcessInfo.processInfo.processName) -> NSAlert {
        let alert = NSAlert()
        alert.messageText = "要結束 \(appName) 嗎？"
        alert.informativeText = "終端機中仍有程序在執行，結束後程序會被終止。Workspace 與版面會保留，下次開啟可以重新啟動。"
        alert.addButton(withTitle: "結束")
        alert.addButton(withTitle: "取消")
        return alert
    }

    /// 先停止控制通道（等待中的 `splex` 看到連線中斷）並等任務紀錄寫完，再存檔並結束所有 Session（釋放 surface），
    /// 最後才釋放引擎全域資源；socket 最後關，結束途中另一個 Splex 不會接手服務。
    func applicationWillTerminate(_ notification: Notification) {
        issueCommentReveal?.cancel()
        controlService?.stop()
        // 先停檢查：中斷的結果要在 flush 之前寫進任務紀錄。
        windowController?.taskChecks.stopAll()
        windowController?.stopAgentMonitor()
        taskManager?.flush()
        departmentWrites?.flush()
        if let workspaceManager {
            workspaceManager.prepareForTermination()
        } else {
            terminalEngine.shutdown()
        }
        controlService?.closeSocket()
    }

    // MARK: - Workspace 初始化

    /// 傳給 WorkspaceManager 與 AttentionNotifier 的 `isAppActive`：App 在前景而且主視窗看得到（縮小時不算）。
    private var isUserViewingWindow: () -> Bool {
        { [weak self] in WindowViewing.isUserViewing(self?.windowController?.window) }
    }

    /// 準備 `~/Library/Application Support/<bundle id>/control/` 的 socket；不能服務時由 assembly 記下原因。
    private func makeControlService() -> ControlServiceAssembly {
        let preparation: ControlEndpoint.Preparation
        do {
            let applicationSupport = try FileManager.default.url(
                for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            let directory = ControlEndpoint.socketDirectory(
                applicationSupport: applicationSupport, bundleID: Bundle.main.bundleIdentifier ?? "Splex")
            preparation = ControlEndpoint.prepare(directory: directory)
        } catch {
            preparation = .unavailable("找不到 Application Support 資料夾：\(error.localizedDescription)")
        }
        return ControlServiceAssembly(
            preparation: preparation,
            helpersPath: Bundle.main.bundleURL.appending(path: "Contents/Helpers").path,
            processPath: ProcessInfo.processInfo.environment["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin")
    }

    private func makeWorkspaceManager(
        locateConversation: @escaping @MainActor (TerminalSession) -> AgentConversation?,
        sessionEnvironment: @escaping @MainActor (SessionID, [String: String]) -> [String: String],
        departments: DepartmentCenter?, departmentSocketPath: String?
    ) -> (WorkspaceManager, loadProblem: String?) {
        let sessions = TerminalSessionManager(engine: terminalEngine)
        let repository: WorkspaceRepository
        do {
            repository = WorkspaceRepository(fileURL: try WorkspaceRepository.defaultFileURL())
        } catch {
            Self.logger.error("無法建立設定檔目錄：\(error.localizedDescription, privacy: .public)")
            let manager = WorkspaceManager(
                document: WorkspaceDocument(), sessions: sessions, autosaver: nil, isAppActive: isUserViewingWindow,
                commandFinishRule: { CommandFinishPreferences.rule },
                locateConversation: locateConversation, sessionEnvironment: sessionEnvironment,
                departments: departments, departmentSocketPath: departmentSocketPath)
            return (manager, "無法建立設定檔目錄，這次的 Workspace 變更不會被保存。\n\(error.localizedDescription)")
        }

        let document: WorkspaceDocument
        var loadProblem: String?
        switch repository.load() {
        case .empty:
            document = WorkspaceDocument()
        case .loaded(let loaded):
            document = loaded
        case .recovered(let reason, let backupURL):
            document = WorkspaceDocument()
            loadProblem = Self.recoveryMessage(
                "Workspace 設定", reason: reason, backupURL: backupURL, fileURL: repository.fileURL)
        }
        let manager = WorkspaceManager(
            document: document, sessions: sessions, autosaver: WorkspaceAutosaver(repository: repository),
            isAppActive: isUserViewingWindow,
            commandFinishRule: { CommandFinishPreferences.rule },
            locateConversation: locateConversation, sessionEnvironment: sessionEnvironment,
            departments: departments, departmentSocketPath: departmentSocketPath)
        return (manager, loadProblem)
    }

    /// 讀取 `tasks.json`；無法讀取時改用空白紀錄。存檔在背景序列佇列寫入，任務狀態很少變動，不必延遲合併；
    /// `flush()` 排一個空工作到同一個佇列並等它，前面的寫入就都完成了。
    private func makeTaskManager(workspaces: WorkspaceManager) -> (TaskManager, loadProblem: String?) {
        let repository: TaskRepository
        do {
            repository = TaskRepository(fileURL: try TaskRepository.defaultFileURL())
        } catch {
            Self.logger.error("無法建立任務紀錄檔目錄：\(error.localizedDescription, privacy: .public)")
            let manager = TaskManager(workspaces: workspaces, git: TaskGitCLI(), document: TaskDocument(), save: { _ in })
            return (manager, "無法建立任務紀錄檔目錄，這次的任務變更不會被保存。\n\(error.localizedDescription)")
        }
        var document = TaskDocument()
        var loadProblem: String?
        switch repository.load() {
        case .empty:
            break
        case .loaded(let loaded):
            document = loaded
        case .recovered(let reason, let backupURL):
            loadProblem = Self.recoveryMessage(
                "任務紀錄", reason: reason, backupURL: backupURL, fileURL: repository.fileURL)
        }
        let writeQueue = DispatchQueue(label: "Splex.TaskRepository", qos: .utility)
        let manager = TaskManager(workspaces: workspaces, git: TaskGitCLI(), document: document, save: { document in
            do {
                let data = try TaskRepository.encode(document)
                writeQueue.async {
                    do {
                        try repository.write(data)
                    } catch {
                        Self.logger.error("任務紀錄寫檔失敗：\(error.localizedDescription, privacy: .public)")
                    }
                }
            } catch {
                Self.logger.error("任務紀錄編碼失敗：\(error.localizedDescription, privacy: .public)")
            }
        }, flush: { writeQueue.sync {} })
        return (manager, loadProblem)
    }

    private static func recoveryMessage(_ name: String, reason: String, backupURL: URL?, fileURL: URL) -> String {
        let backupNote = backupURL.map { "原檔已備份為：\($0.path)" }
            ?? "原檔保留在：\(fileURL.path)\n備份失敗，這次的變更不會被保存。"
        return "\(name)無法讀取，已改用空白資料。\n原因：\(reason)\n\(backupNote)"
    }

    private func makeDepartmentCenter(usageReader: AgentUsageReader) -> (DepartmentCenter?, loadProblem: String?) {
        do {
            let repository = DepartmentRepository(fileURL: try DepartmentRepository.defaultFileURL())
            let writes = DepartmentWriteQueue(repository: repository)
            let center = try DepartmentCenter(repository: repository, usage: { agent in
                guard let window = usageReader.read(agent == .claude ? .claude : .codex)?.fiveHour,
                      !window.isReset(at: Date()) else { return nil }
                return DepartmentUsage(usedPercent: window.usedPercent, resetsAt: window.resetsAt)
            }, writeInBackground: writes.save, writeImmediately: { document in
                // 搬移要等部門存檔確認成功；先完成背景寫入，避免舊版本稍後覆蓋新位置。
                writes.flush()
                try repository.save(document)
            })
            departmentWrites = writes
            let problem = center.recoveryProblem.map {
                Self.recoveryMessage("部門紀錄", reason: $0.reason, backupURL: $0.backupURL, fileURL: repository.fileURL)
            }
            return (center, problem)
        } catch {
            Self.logger.error("無法讀取部門紀錄：\(error.localizedDescription, privacy: .public)")
            return (nil, "無法讀取部門紀錄。\n\(error.localizedDescription)")
        }
    }

    private func createDefaultWorkspace(in manager: WorkspaceManager) {
        do {
            try manager.createWorkspace(name: "", workingDirectory: NSHomeDirectory(), linkToProject: false)
        } catch {
            Self.logger.error("無法建立預設 Workspace：\(error.localizedDescription, privacy: .public)")
        }
    }

    private func presentLoadProblem(_ message: String, on window: NSWindow) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Splex 資料未能還原"
        alert.informativeText = message
        alert.beginSheetModal(for: window)
    }

    private static var isRunningUnitTests: Bool {
        ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
    }
}
