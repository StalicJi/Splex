import AppKit

/// 設定視窗的 GitHub 組：勾選框、狀態行與「重新檢查」。
///
/// 只有勾選的當下與按「重新檢查」時才執行 gh；打開視窗不執行，
/// 避免每次開設定都去呼叫外部程式。
@MainActor
final class GitHubSettingsRow: NSObject {
    private enum CheckStatus {
        case unchecked
        case checking
        case succeeded
        case failed(GitLabError)
    }

    let checkbox = NSButton(checkboxWithTitle: "使用 GitHub（沿用 gh 的登入）", target: nil, action: nil)
    let statusLine = NSTextField(wrappingLabelWithString: "")
    let recheckButton = NSButton(title: "重新檢查", target: nil, action: nil)

    private let preferences: GitHubPreferences
    private let tokenReader: any GitLabTokenReading
    private var status = CheckStatus.unchecked
    /// 勾選或按「重新檢查」那次背景檢查；測試用來等它結束。
    private(set) var pendingCheck: Task<Void, Never>?
    /// 取消勾選或重新載入時遞增，讓晚回來的舊檢查結果不會蓋掉新狀態。
    private var checkGeneration = 0

    init(preferences: GitHubPreferences, tokenReader: any GitLabTokenReading) {
        self.preferences = preferences
        self.tokenReader = tokenReader
        super.init()
        checkbox.font = Typography.text
        checkbox.target = self
        checkbox.action = #selector(checkboxPressed)
        statusLine.font = Typography.text
        statusLine.textColor = .secondaryLabelColor
        // 失敗時狀態行會寫要執行的指令，要能選取拷貝。
        statusLine.isSelectable = true
        recheckButton.isBordered = false
        recheckButton.font = Typography.text
        recheckButton.contentTintColor = .controlAccentColor
        recheckButton.target = self
        recheckButton.action = #selector(recheckPressed)
        reload()
    }

    /// 每次顯示視窗時重新讀取勾選狀態；不執行 gh。
    func reload() {
        invalidatePendingCheck()
        status = .unchecked
        checkbox.state = preferences.isEnabled ? .on : .off
        updateStatus()
    }

    /// 依勾選框目前的狀態儲存；勾選的當下才檢查 gh。
    func toggle() {
        let isOn = checkbox.state == .on
        invalidatePendingCheck()
        status = .unchecked
        preferences.setEnabled(isOn)
        updateStatus()
        guard isOn else { return }
        startCheck()
    }

    func recheck() async {
        guard preferences.isEnabled else { return }
        let generation = checkGeneration
        let result: CheckStatus
        do throws(GitLabError) {
            _ = try await tokenReader.read()
            result = .succeeded
        } catch {
            result = .failed(error)
        }
        guard generation == checkGeneration else { return }
        status = result
        updateStatus()
    }

    private func startCheck() {
        status = .checking
        updateStatus()
        pendingCheck = Task { await recheck() }
    }

    private func invalidatePendingCheck() {
        checkGeneration += 1
        pendingCheck?.cancel()
        pendingCheck = nil
    }

    @objc private func checkboxPressed() { toggle() }

    @objc private func recheckPressed() {
        invalidatePendingCheck()
        startCheck()
    }

    private func updateStatus() {
        // 不能按的時候直接收起來：無框的文字按鈕停用時看起來和可按的一樣。
        recheckButton.isEnabled = preferences.isEnabled
        recheckButton.isHidden = !preferences.isEnabled
        switch status {
        case .unchecked:
            statusLine.stringValue = preferences.isEnabled
                ? "還沒檢查 gh 的登入。" : "勾選後，GitHub 專案的 Workspace 會顯示指派給你、你開的或你留過言的 issue。"
        case .checking: statusLine.stringValue = "檢查 gh 的登入…"
        case .succeeded: statusLine.stringValue = "已取得 gh 的登入。"
        case .failed(.ghNotLoggedIn): statusLine.stringValue = "gh 尚未登入：在終端機執行 gh auth login。"
        case .failed(.ghNotFound): statusLine.stringValue = "找不到 gh：brew install gh。"
        case .failed: statusLine.stringValue = "無法執行 gh（鑰匙圈鎖定、逾時或無法執行）。"
        }
    }
}
