import AppKit
import OSLog
import UserNotifications

/// 系統通知的開關：在設定視窗勾選，記在 UserDefaults。預設開啟。
@MainActor
enum NotificationPreferences {
    static let didChange = Notification.Name("SplexNotificationPreferencesDidChange")
    private static let defaultsKey = "SplexSystemNotifications"

    private static let reminderShownKey = "SplexNotificationPermissionReminderShown"

    static var isEnabled: Bool {
        get { UserDefaults.standard.object(forKey: defaultsKey) as? Bool ?? true }
        set {
            UserDefaults.standard.set(newValue, forKey: defaultsKey)
            NotificationCenter.default.post(name: didChange, object: nil)
        }
    }

    /// 新裝後第一次取得權限結果時記下，之後不再跳出「打開通知設定」的提醒。
    static var hasShownPermissionReminder: Bool {
        get { UserDefaults.standard.bool(forKey: reminderShownKey) }
        set { UserDefaults.standard.set(newValue, forKey: reminderShownKey) }
    }
}

/// macOS 的通知權限；測試時換成假的，不會跳出權限對話框。
@MainActor
protocol NotificationAuthorizing: AnyObject {
    /// 還沒決定時跳出系統的詢問；回呼參數是使用者是否允許。
    func requestAuthorization(completion: @escaping @MainActor (Bool) -> Void)
    /// 只查詢目前是否允許，不會跳出詢問。
    func checkAuthorization(completion: @escaping @MainActor (Bool) -> Void)
}

/// 一則要送出的系統通知。
struct SystemNotification: Equatable {
    /// 終端機用 SessionID；單據通知的識別碼包含單據位置與事件。
    let identifier: String
    let title: String
    let subtitle: String
    let body: String
}

/// 實際送出系統通知的方式；測試時換成假的，不會跳出權限對話框。
@MainActor
protocol SystemNotificationPosting: AnyObject {
    /// 使用者點了某則通知，參數是它的識別碼。
    var onOpen: ((String) -> Void)? { get set }
    func post(_ notification: SystemNotification)
    func removeDeliveredTerminalNotifications()
}

/// App 不在前景時，把新的「需要注意」提示（Claude Code 等你授權或回覆、回答完成、子代理失敗、長指令結束、響鈴）
/// 送成 macOS 系統通知；點通知切到那個終端機。
///
/// 在 Splex 裡時不送：Sidebar 與工具列的需要注意清單已經顯示同樣的內容。回到 App 時也清掉已送出的通知。
@MainActor
final class AttentionNotifier {
    private let manager: WorkspaceManager
    private let poster: SystemNotificationPosting
    private let authorization: NotificationAuthorizing
    private let isAppActive: () -> Bool
    private var preferencesObserver: NSObjectProtocol?

    /// 新裝後第一次啟動時沒有通知權限：提醒使用者打開系統設定。整個安裝期間只呼叫一次。
    var onPermissionMissing: (() -> Void)?
    /// 點通知時切到那個終端機的方式：App 裡接主視窗的 `reveal`（離開審閱、收起 Git 歷史、交出焦點）；
    /// 沒設定時只切換選取。
    var reveal: ((SessionID) -> Void)?
    var revealIssue: ((IssueCommentTarget) -> Void)?

    init(
        manager: WorkspaceManager, poster: SystemNotificationPosting = UserNotificationPoster(),
        authorization: NotificationAuthorizing = UserNotificationAuthorization(),
        isAppActive: @escaping () -> Bool = { NSApp.isActive }
    ) {
        self.manager = manager
        self.poster = poster
        self.authorization = authorization
        self.isAppActive = isAppActive
    }

    /// 開始接收提示。開關開啟時要求通知權限；之後打開開關時也會要求。
    func start() {
        manager.onAttentionRaised = { [weak self] notice in self?.notify(notice) }
        poster.onOpen = { [weak self] identifier in self?.open(identifier) }
        if NotificationPreferences.isEnabled {
            authorization.requestAuthorization { [weak self] granted in self?.remindOnceIfMissing(granted) }
        }
        preferencesObserver = NotificationCenter.default.addObserver(
            forName: NotificationPreferences.didChange, object: nil, queue: nil
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                if NotificationPreferences.isEnabled {
                    self?.authorization.requestAuthorization { _ in }
                }
            }
        }
    }

    /// 只看新裝後第一次的結果：當時允許了就永遠不提醒，之後權限被關掉時改由設定視窗顯示狀態。
    private func remindOnceIfMissing(_ granted: Bool) {
        guard !NotificationPreferences.hasShownPermissionReminder else { return }
        NotificationPreferences.hasShownPermissionReminder = true
        if !granted {
            onPermissionMissing?()
        }
    }

    func appDidBecomeActive() {
        poster.removeDeliveredTerminalNotifications()
    }

    private func notify(_ notice: AttentionNotice) {
        guard NotificationPreferences.isEnabled, !isAppActive() else { return }
        poster.post(SystemNotification(
            identifier: notice.sessionID.description,
            title: manager.workspace(notice.workspaceID)?.name ?? "Splex",
            subtitle: manager.title(ofSession: notice.sessionID),
            body: notice.reason.summary))
    }

    func notifyIssueComment(_ notice: IssueCommentNotice) {
        guard NotificationPreferences.isEnabled, !isAppActive(), let key = notice.target.notificationKey else { return }
        poster.post(SystemNotification(
            identifier: IssueCommentTarget.notificationPrefix + key + ":\(notice.note.id)",
            title: "\(notice.target.source.displayName) 新留言",
            subtitle: notice.reference,
            body: notice.body))
    }

    func notifyIssueAssignment(_ notice: IssueAssignmentNotice) {
        guard NotificationPreferences.isEnabled, let key = notice.target.notificationKey else { return }
        poster.post(SystemNotification(
            identifier: IssueCommentTarget.assignmentNotificationPrefix + key + ":\(UUID().uuidString)",
            title: "\(notice.target.source.displayName) 有單據指派給你",
            subtitle: notice.reference,
            body: notice.title))
    }

    private func open(_ identifier: String) {
        if let target = IssueCommentTarget.fromNotificationIdentifier(identifier) {
            revealIssue?(target)
            return
        }
        guard let uuid = UUID(uuidString: identifier) else { return }
        let sessionID = SessionID(uuid)
        if let reveal {
            reveal(sessionID)
        } else {
            manager.revealSession(sessionID)
        }
    }
}

/// 用 UserNotifications 送出系統通知；點通知時系統會把 App 帶到前景。
@MainActor
final class UserNotificationPoster: NSObject, SystemNotificationPosting, UNUserNotificationCenterDelegate {
    var onOpen: ((String) -> Void)?
    private let center = UNUserNotificationCenter.current()

    override init() {
        super.init()
        center.delegate = self
    }

    func post(_ notification: SystemNotification) {
        let content = UNMutableNotificationContent()
        content.title = notification.title
        content.subtitle = notification.subtitle
        content.body = notification.body
        content.sound = .default
        center.add(UNNotificationRequest(identifier: notification.identifier, content: content, trigger: nil))
    }

    func removeDeliveredTerminalNotifications() {
        center.getDeliveredNotifications { notifications in
            let identifiers = notifications.map(\.request.identifier).filter { UUID(uuidString: $0) != nil }
            UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: identifiers)
        }
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        if notification.request.identifier.hasPrefix(IssueCommentTarget.assignmentNotificationPrefix) {
            return [.banner, .list, .sound]
        }
        return []
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse
    ) async {
        let identifier = response.notification.request.identifier
        await MainActor.run { onOpen?(identifier) }
    }
}

/// 用 UserNotifications 查詢與要求通知權限。不設定 delegate，可以在設定視窗另外建立而不搶走點通知的回呼。
@MainActor
final class UserNotificationAuthorization: NotificationAuthorizing {
    private nonisolated static let logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "Splex", category: "Notification")

    func requestAuthorization(completion: @escaping @MainActor (Bool) -> Void) {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { granted, error in
            if let error {
                Self.logger.error("無法取得通知權限：\(error.localizedDescription, privacy: .public)")
            }
            Task { @MainActor in completion(granted) }
        }
    }

    func checkAuthorization(completion: @escaping @MainActor (Bool) -> Void) {
        UNUserNotificationCenter.current().getNotificationSettings { settings in
            let isAuthorized = [.authorized, .provisional].contains(settings.authorizationStatus)
            Task { @MainActor in completion(isAuthorized) }
        }
    }
}

/// 沒有通知權限時的提醒：主視窗的 sheet 與設定視窗共用「打開通知設定」。
@MainActor
enum NotificationPermissionReminder {
    static let openSettingsTitle = "打開通知設定"

    static func present(on window: NSWindow) {
        let alert = NSAlert()
        alert.messageText = "沒有開啟通知權限"
        alert.informativeText = "Claude Code 等你授權或回覆、回答完成、子代理失敗、長指令結束，或終端機響鈴時，"
            + "Splex 無法在你離開 App 或縮小視窗時通知你。之後也可以在 Splex › 設定… 打開。"
        alert.addButton(withTitle: openSettingsTitle)
        alert.addButton(withTitle: "稍後")
        alert.beginSheetModal(for: window) { response in
            if response == .alertFirstButtonReturn {
                openSystemSettings()
            }
        }
    }

    /// 打開「系統設定 › 通知」裡 Splex 的頁面；指定 App 的網址失效時退回通知總覽。
    static func openSystemSettings() {
        let bundleID = Bundle.main.bundleIdentifier ?? ""
        let candidates = [
            "x-apple.systempreferences:com.apple.Notifications-Settings.extension?id=\(bundleID)",
            "x-apple.systempreferences:com.apple.preference.notifications",
        ]
        for case let url? in candidates.map(URL.init(string:)) where NSWorkspace.shared.open(url) {
            return
        }
    }
}
