import AppKit
import XCTest
@testable import Splex

/// 長指令提示的偏好設定與設定視窗那一組控制項。
@MainActor
final class CommandFinishSettingsTests: XCTestCase {
    private let enabledKey = "SplexCommandFinishNotices"
    private let secondsKey = "SplexCommandFinishMinimumSeconds"
    private let notificationKey = "SplexSystemNotifications"
    private let usageProvidersKey = "SplexUsageProviders"
    private var savedEnabled: Any?
    private var savedSeconds: Any?
    private var savedNotification: Any?
    private var savedUsageProviders: Any?
    private var settings: SettingsWindowController?

    override func setUp() async throws {
        try await super.setUp()
        // 與 Debug App 共用 UserDefaults，測試結束後還原使用者的選擇。
        savedEnabled = UserDefaults.standard.object(forKey: enabledKey)
        savedSeconds = UserDefaults.standard.object(forKey: secondsKey)
        savedNotification = UserDefaults.standard.object(forKey: notificationKey)
        savedUsageProviders = UserDefaults.standard.object(forKey: usageProvidersKey)
        UserDefaults.standard.removeObject(forKey: enabledKey)
        UserDefaults.standard.removeObject(forKey: secondsKey)
        UserDefaults.standard.removeObject(forKey: notificationKey)
        UserDefaults.standard.removeObject(forKey: usageProvidersKey)
    }

    override func tearDown() async throws {
        settings?.close()
        settings = nil
        restore(savedEnabled, key: enabledKey)
        restore(savedSeconds, key: secondsKey)
        restore(savedNotification, key: notificationKey)
        restore(savedUsageProviders, key: usageProvidersKey)
        try await super.tearDown()
    }

    private func restore(_ value: Any?, key: String) {
        if let value { UserDefaults.standard.set(value, forKey: key) } else { UserDefaults.standard.removeObject(forKey: key) }
    }

    private func makeSettings(
        usageReader: @escaping (AgentUsageProvider) -> AgentUsage? = { _ in nil }
    ) -> SettingsWindowController {
        let gitHub = makeGitHubSettingsDoubles()
        // 不存在的假 HOME：不讀使用者真正的 ~/.claude。
        let claudeConnection = ClaudeUsageConnection(
            home: FileManager.default.temporaryDirectory.appending(path: "CommandFinishSettings-\(UUID().uuidString)"),
            cliPath: "/nonexistent/splex")
        let controller = SettingsWindowController(
            authorization: DeniedAuthorization(), usageReader: usageReader, claudeConnection: claudeConnection,
            gitHubPreferences: gitHub.preferences, gitHubTokenReader: gitHub.tokenReader)
        controller.showWindow(nil)
        settings = controller
        return controller
    }

    private func controls(of controller: SettingsWindowController) throws -> (box: NSButton, field: NSTextField, stepper: NSStepper) {
        let root = controller.window?.contentView
        let box = try XCTUnwrap(descendants(of: NSButton.self, in: root).first { $0.title == "長指令結束時提示" })
        let field = try XCTUnwrap(descendants(of: NSTextField.self, in: root).first { $0.accessibilityLabel() == "提示門檻（秒）" })
        let stepper = try XCTUnwrap(descendants(of: NSStepper.self, in: root).first)
        return (box, field, stepper)
    }

    func testDefaultsAreOnAndTenSeconds() throws {
        XCTAssertEqual(CommandFinishPreferences.rule, .default)
        let (box, field, _) = try controls(of: makeSettings())
        XCTAssertEqual(box.state, .on)
        XCTAssertEqual(field.stringValue, "10")
    }

    func testStoredThresholdIsClampedOrDefaulted() {
        UserDefaults.standard.set(0, forKey: secondsKey)
        XCTAssertEqual(CommandFinishPreferences.minimumSeconds, 5)
        UserDefaults.standard.set(99999, forKey: secondsKey)
        XCTAssertEqual(CommandFinishPreferences.minimumSeconds, 3600)
        UserDefaults.standard.set("x", forKey: secondsKey)
        XCTAssertEqual(CommandFinishPreferences.minimumSeconds, 10)
    }

    func testCheckboxWritesPreferenceAndDisablesThreshold() throws {
        let (box, field, stepper) = try controls(of: makeSettings())
        box.performClick(nil)
        XCTAssertFalse(CommandFinishPreferences.isEnabled)
        XCTAssertFalse(field.isEnabled)
        XCTAssertFalse(stepper.isEnabled)
        box.performClick(nil)
        XCTAssertTrue(CommandFinishPreferences.isEnabled)
        XCTAssertTrue(field.isEnabled)
        XCTAssertTrue(stepper.isEnabled)
    }

    func testEnterWritesThreshold() throws {
        let (_, field, stepper) = try controls(of: makeSettings())
        field.stringValue = "30"
        field.sendAction(field.action, to: field.target)
        XCTAssertEqual(CommandFinishPreferences.minimumSeconds, 30)
        XCTAssertEqual(stepper.integerValue, 30)
    }

    func testEndEditingWritesThreshold() throws {
        let (_, field, _) = try controls(of: makeSettings())
        field.stringValue = "45"
        NotificationCenter.default.post(name: NSControl.textDidEndEditingNotification, object: field)
        XCTAssertEqual(CommandFinishPreferences.minimumSeconds, 45)
    }

    func testClosingWindowCommitsEditing() throws {
        let controller = makeSettings()
        let (_, field, _) = try controls(of: controller)
        let window = try XCTUnwrap(controller.window)
        XCTAssertTrue(window.makeFirstResponder(field))
        field.currentEditor()?.string = "60"
        window.performClose(nil)
        XCTAssertEqual(CommandFinishPreferences.minimumSeconds, 60)
    }

    func testInvalidThresholdReverts() throws {
        let (_, field, _) = try controls(of: makeSettings())
        for invalid in ["abc", "4", "3601"] {
            field.stringValue = invalid
            field.sendAction(field.action, to: field.target)
            XCTAssertEqual(field.stringValue, "10", "\(invalid) 要退回原值")
            XCTAssertEqual(CommandFinishPreferences.minimumSeconds, 10)
        }
    }

    func testStepperChangesByOneAndWritesImmediately() throws {
        let (_, field, stepper) = try controls(of: makeSettings())
        stepper.integerValue += 1
        stepper.sendAction(stepper.action, to: stepper.target)
        XCTAssertEqual(CommandFinishPreferences.minimumSeconds, 11)
        XCTAssertEqual(field.stringValue, "11")
    }

    func testControlsDescribeThemselves() throws {
        let (box, field, stepper) = try controls(of: makeSettings())
        XCTAssertEqual(field.accessibilityLabel(), "提示門檻（秒）")
        XCTAssertEqual(stepper.accessibilityLabel(), "提示門檻（秒）")
        XCTAssertTrue(box.nextKeyView === field)
        XCTAssertEqual(stepper.minValue, 5)
        XCTAssertEqual(stepper.maxValue, 3600)
        XCTAssertEqual(stepper.increment, 1)
        XCTAssertFalse(stepper.valueWraps)
    }

    func testNewGroupKeepsConditionalRowsWorking() throws {
        let controller = makeSettings()
        let root = controller.window?.contentView
        let warning = try XCTUnwrap(descendants(of: NSTextField.self, in: root).first { $0.stringValue == "macOS 尚未允許 Splex 發出通知" })
        let usageNote = try XCTUnwrap(descendants(of: NSTextField.self, in: root).first { $0.stringValue == "還沒有 Codex 的用量紀錄。" })
        XCTAssertFalse(warning.isHiddenOrHasHiddenAncestor)
        XCTAssertFalse(usageNote.isHiddenOrHasHiddenAncestor)
        let notification = try XCTUnwrap(descendants(of: NSButton.self, in: root).first { $0.title == "顯示系統通知" })
        notification.performClick(nil)
        XCTAssertTrue(warning.isHiddenOrHasHiddenAncestor)
        XCTAssertFalse(usageNote.isHiddenOrHasHiddenAncestor)
    }

    /// 設定說明可區分背景通知與指派提醒，終端機通知的細節放在 tooltip。
    func testNotificationNoteMentionsLongCommandsAndNewAssignments() {
        let fields = descendants(of: NSTextField.self, in: makeSettings().window?.contentView)
        XCTAssertTrue(fields.contains {
            $0.stringValue.contains("單據指派給你時，前景和背景都會提醒") && ($0.toolTip ?? "").contains("長指令結束")
        })
    }

    func testNotesAreOnePlainSentenceWithDetailsInTooltip() throws {
        let fields = descendants(of: NSTextField.self, in: makeSettings().window?.contentView)
        let notes: [(String, String)] = [
            ("外框和終端機一起換。", "Ghostty"),
            ("在狀態列顯示 5 小時與每週用量。", "~/.codex/sessions"),
            ("背景的指令跑很久，結束時提醒你。", "shell integration"),
        ]
        for (text, detail) in notes {
            let note = try XCTUnwrap(fields.first { $0.stringValue == text }, text)
            XCTAssertTrue((note.toolTip ?? "").contains(detail), text)
        }
        XCTAssertFalse(fields.contains { $0.stringValue.contains("notify-on-command-finish") }, "技術細節不放在畫面上")
    }

    private func descendants<View: NSView>(of type: View.Type, in root: NSView?) -> [View] {
        guard let root else { return [] }
        return root.subviews.flatMap { [$0 as? View].compactMap { $0 } + descendants(of: type, in: $0) }
    }
}

/// 永遠回報「尚未允許」，不會跳出系統的權限詢問。
@MainActor
private final class DeniedAuthorization: NotificationAuthorizing {
    func requestAuthorization(completion: @escaping @MainActor (Bool) -> Void) { completion(false) }
    func checkAuthorization(completion: @escaping @MainActor (Bool) -> Void) { completion(false) }
}
