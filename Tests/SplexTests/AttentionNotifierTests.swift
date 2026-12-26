import XCTest
@testable import Splex

/// 系統通知：App 不在前景時把新的提示送成通知，點通知切到那個終端機，回到 App 時清掉已送出的通知。
/// 沒有通知權限時，新裝後第一次啟動提醒一次，設定視窗則一直顯示狀態。
@MainActor
final class AttentionNotifierTests: XCTestCase {
    private var engine = FakeTerminalEngine()
    private var appIsActive = false
    private let poster = FakeNotificationPoster()
    private let authorization = FakeNotificationAuthorization()
    private var permissionReminders = 0
    /// 持有 notifier；它的回呼是 weak，沒人持有時會被釋放（App 裡由 AppDelegate 持有）。
    private var notifier: AttentionNotifier?
    private var savedPreferences: [String: Any] = [:]
    private let preferenceKeys = ["SplexSystemNotifications", "SplexNotificationPermissionReminderShown"]

    override func setUp() async throws {
        try await super.setUp()
        // 設定與 Debug App 共用 UserDefaults，測試結束後還原使用者的選擇。
        for key in preferenceKeys {
            savedPreferences[key] = UserDefaults.standard.object(forKey: key)
            UserDefaults.standard.removeObject(forKey: key)
        }
    }

    override func tearDown() async throws {
        for key in preferenceKeys {
            UserDefaults.standard.set(savedPreferences[key], forKey: key)
        }
        try await super.tearDown()
    }

    private func makeManager() -> WorkspaceManager {
        WorkspaceManager(
            document: WorkspaceDocument(),
            sessions: TerminalSessionManager(engine: engine),
            autosaver: nil,
            directoryExists: { ["/work/a", "/work/b"].contains($0) },
            isAppActive: { [unowned self] in self.appIsActive }, locateConversation: { _ in nil })
    }

    /// A 在背景、B 是目前選取的 Workspace，回傳 A 的終端機。
    private func makeNotifier() throws -> (AttentionNotifier, WorkspaceManager, FakeTerminalSession) {
        let manager = makeManager()
        _ = try manager.createWorkspace(name: "MQTT", workingDirectory: "/work/a", linkToProject: false)
        let session = try XCTUnwrap(engine.createdSessions.last)
        session.simulateTitleChange("claude")
        _ = try manager.createWorkspace(name: "Splex", workingDirectory: "/work/b", linkToProject: false)
        let notifier = AttentionNotifier(
            manager: manager, poster: poster, authorization: authorization,
            isAppActive: { [unowned self] in self.appIsActive })
        notifier.onPermissionMissing = { [unowned self] in self.permissionReminders += 1 }
        notifier.start()
        self.notifier = notifier
        return (notifier, manager, session)
    }

    func testPostsNotificationWhileAppIsInBackground() throws {
        let (_, _, session) = try makeNotifier()
        XCTAssertEqual(authorization.requests, 1, "開關預設開啟，啟動時要求通知權限")

        session.simulateAttention(.notification(title: "Claude Code", body: "Claude is waiting for your input"))

        let posted = try XCTUnwrap(poster.posted.first)
        XCTAssertEqual(posted.title, "MQTT", "標題是 Workspace")
        XCTAssertEqual(posted.subtitle, "claude", "副標題是終端機名稱")
        XCTAssertEqual(posted.body, "Claude is waiting for your input")
        XCTAssertEqual(poster.posted.count, 1)
    }

    func testNoNotificationWhileAppIsActiveOrDisabled() throws {
        let (_, _, session) = try makeNotifier()
        appIsActive = true
        session.simulateAttention(.bell)
        XCTAssertTrue(poster.posted.isEmpty, "在 Splex 裡時只靠 Sidebar 與通知列表")

        appIsActive = false
        NotificationPreferences.isEnabled = false
        session.simulateAttention(.notification(title: "Claude Code", body: "完成"))
        XCTAssertTrue(poster.posted.isEmpty, "關掉開關後不送")
    }

    func testOpeningNotificationRevealsTerminalAndActivationClearsDelivered() throws {
        let (notifier, manager, session) = try makeNotifier()
        session.simulateAttention(.bell)
        let posted = try XCTUnwrap(poster.posted.first)

        poster.onOpen?(posted.identifier)
        XCTAssertEqual(manager.selectedWorkspace?.name, "MQTT", "點通知切到那個終端機")
        XCTAssertEqual(manager.attentionCount, 0)

        notifier.appDidBecomeActive()
        XCTAssertEqual(poster.removeAllCount, 1, "回到 App 時清掉已送出的通知")
    }

    /// spec C4：點通知改走主視窗共用的 reveal（離開審閱、收起 Git 歷史、交出焦點），notifier 自己不再切換。
    func testOpeningNotificationUsesSharedReveal() throws {
        let (notifier, manager, session) = try makeNotifier()
        var revealed: [SessionID] = []
        notifier.reveal = { revealed.append($0) }
        session.simulateAttention(.bell)
        let sessionID = try XCTUnwrap(manager.workspace(try XCTUnwrap(manager.workspaces.first?.id))?.sessions.keys.first)
        let posted = try XCTUnwrap(poster.posted.first)

        poster.onOpen?(posted.identifier)

        XCTAssertEqual(revealed, [sessionID])
        XCTAssertEqual(manager.selectedWorkspace?.name, "Splex", "切換交給 reveal，notifier 不自己再切一次")
    }

    func testIssueCommentUsesItsOwnNotificationDestination() throws {
        let (notifier, _, _) = try makeNotifier()
        let item = GitLabTestFixtures.item(source: .gitHub, projectPath: "team/splex")
        let target = IssueCommentTarget(item: item)
        let note = GitLabNote(id: 7, author: GitLabTestFixtures.bob, body: "有新進度嗎？\n請看測試。",
                              createdAt: Date(), isSystem: false)
        var opened: [IssueCommentTarget] = []
        notifier.revealIssue = { opened.append($0) }

        notifier.notifyIssueComment(IssueCommentNotice(target: target, reference: "team/splex#65", note: note))
        let posted = try XCTUnwrap(poster.posted.first)
        XCTAssertEqual(posted.title, "GitHub 新留言")
        XCTAssertEqual(posted.subtitle, "team/splex#65")
        XCTAssertEqual(posted.body, "小華 · 有新進度嗎？ 請看測試。")
        poster.onOpen?(posted.identifier)
        XCTAssertEqual(opened, [target])
    }

    func testIssueAssignmentNotifiesInForegroundAndOpensIssue() throws {
        let (notifier, _, _) = try makeNotifier()
        appIsActive = true
        let item = GitLabTestFixtures.item(iid: 34, source: .gitHub, projectPath: "team/device", title: "檢查狀態")
        let notice = IssueAssignmentNotice(item: item)
        var opened: [IssueCommentTarget] = []
        notifier.revealIssue = { opened.append($0) }

        notifier.notifyIssueAssignment(notice)
        let posted = try XCTUnwrap(poster.posted.first)
        XCTAssertTrue(posted.identifier.hasPrefix(IssueCommentTarget.assignmentNotificationPrefix))
        XCTAssertEqual(posted.title, "GitHub 有單據指派給你")
        XCTAssertEqual(posted.subtitle, "team/device#34")
        XCTAssertEqual(posted.body, "檢查狀態")
        poster.onOpen?(posted.identifier)
        XCTAssertEqual(opened, [notice.target])

        NotificationPreferences.isEnabled = false
        notifier.notifyIssueAssignment(notice)
        XCTAssertEqual(poster.posted.count, 1)
    }

    func testTurningPreferenceOnRequestsAuthorization() throws {
        NotificationPreferences.isEnabled = false
        _ = try makeNotifier()
        XCTAssertEqual(authorization.requests, 0, "關閉時不跳出權限對話框")
        NotificationPreferences.isEnabled = true
        XCTAssertEqual(authorization.requests, 1)
    }

    func testRemindsOnlyOnceWhenFirstLaunchHasNoPermission() throws {
        authorization.isAuthorized = false
        _ = try makeNotifier()
        XCTAssertEqual(permissionReminders, 1, "新裝後第一次啟動沒有權限，提醒打開通知設定")

        _ = try makeNotifier()
        XCTAssertEqual(permissionReminders, 1, "重新啟動後不再提醒")
    }

    func testNoReminderWhenFirstLaunchHasPermission() throws {
        _ = try makeNotifier()
        authorization.isAuthorized = false
        _ = try makeNotifier()
        XCTAssertEqual(permissionReminders, 0, "只看新裝後第一次的結果，之後權限被關掉交給設定視窗顯示")
    }

    func testSettingsShowsPermissionWarningOnlyWhenNotAllowed() throws {
        authorization.isAuthorized = false
        let gitHub = makeGitHubSettingsDoubles()
        let settings = SettingsWindowController(
            usageSource: AgentUsageHomeFixture.empty,
            authorization: authorization, gitHubPreferences: gitHub.preferences, gitHubTokenReader: gitHub.tokenReader)
        settings.showWindow(nil)
        defer { settings.close() }
        let button = try XCTUnwrap(descendants(of: NSButton.self, in: settings.window?.contentView)
            .first { $0.title == "打開通知設定" })
        XCTAssertFalse(button.isHiddenOrHasHiddenAncestor, "macOS 沒有允許通知時顯示")

        let checkbox = try XCTUnwrap(descendants(of: NSButton.self, in: settings.window?.contentView)
            .first { $0.title == "顯示系統通知" })
        checkbox.performClick(nil)
        XCTAssertTrue(button.isHiddenOrHasHiddenAncestor, "關掉 Splex 的通知開關後不提示權限")

        authorization.isAuthorized = true
        checkbox.performClick(nil)
        XCTAssertTrue(button.isHiddenOrHasHiddenAncestor, "允許通知後不顯示")
    }

    func testSettingsCheckboxTogglesNotifications() throws {
        let gitHub = makeGitHubSettingsDoubles()
        let settings = SettingsWindowController(
            usageSource: AgentUsageHomeFixture.empty,
            authorization: authorization, gitHubPreferences: gitHub.preferences, gitHubTokenReader: gitHub.tokenReader)
        settings.showWindow(nil)
        defer { settings.close() }
        let checkbox = try XCTUnwrap(descendants(of: NSButton.self, in: settings.window?.contentView)
            .first { $0.title == "顯示系統通知" })
        XCTAssertEqual(checkbox.state, .on, "預設開啟")

        checkbox.performClick(nil)
        XCTAssertFalse(NotificationPreferences.isEnabled)
        checkbox.performClick(nil)
        XCTAssertTrue(NotificationPreferences.isEnabled)
    }

    private func descendants<View: NSView>(of type: View.Type, in root: NSView?) -> [View] {
        guard let root else { return [] }
        return root.subviews.flatMap { [$0 as? View].compactMap { $0 } + descendants(of: type, in: $0) }
    }
}

/// 主視窗的跳轉測試也用它觸發點通知。
@MainActor
final class FakeNotificationPoster: SystemNotificationPosting {
    var onOpen: ((String) -> Void)?
    private(set) var posted: [SystemNotification] = []
    private(set) var removeAllCount = 0

    func post(_ notification: SystemNotification) { posted.append(notification) }
    func removeDeliveredTerminalNotifications() { removeAllCount += 1 }
}

/// 立即回覆的權限：真的 UserNotifications 會在背景執行緒回覆，這裡同步回覆讓測試不用等待。
@MainActor
final class FakeNotificationAuthorization: NotificationAuthorizing {
    var isAuthorized = true
    private(set) var requests = 0

    func requestAuthorization(completion: @escaping @MainActor (Bool) -> Void) {
        requests += 1
        completion(isAuthorized)
    }

    func checkAuthorization(completion: @escaping @MainActor (Bool) -> Void) {
        completion(isAuthorized)
    }
}
