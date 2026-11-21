import AppKit

/// 設定視窗的 GitLab 組：勾選框、網址輸入框、狀態行與「重新檢查」，和 GitHub 組同一個樣子。
///
/// 沒勾選時網址欄不能編輯。離開輸入框或按 Return 時才驗證並儲存；token 只在勾選且有網址、
/// 儲存成功後與按「重新檢查」時讀，打開視窗不讀，避免鑰匙圈鎖住時跳出解鎖視窗。
@MainActor
final class GitLabSettingsRow: NSObject, NSTextFieldDelegate {
    private enum TokenStatus {
        case unchecked
        case checking
        case readable
        case failed(GitLabError)
    }

    let label = NSTextField(labelWithString: "GitLab：")
    let checkbox = NSButton(checkboxWithTitle: "使用 GitLab（沿用 Keychain 的 gitlab-token）", target: nil, action: nil)
    let field = NSTextField(string: "")
    let statusLine = NSTextField(wrappingLabelWithString: "")
    let recheckButton = NSButton(title: "重新檢查", target: nil, action: nil)

    private let preferences: GitLabPreferences
    private let tokenReader: any GitLabTokenReading
    private var tokenStatus = TokenStatus.unchecked
    private var formatError = false
    /// 儲存後那次背景檢查；測試用來等它結束。
    private(set) var pendingCheck: Task<Void, Never>?
    /// 網址變動或重新載入時遞增，讓晚回來的舊檢查結果不會蓋掉新狀態。
    private var checkGeneration = 0

    init(preferences: GitLabPreferences, tokenReader: any GitLabTokenReading) {
        self.preferences = preferences
        self.tokenReader = tokenReader
        super.init()
        label.font = Typography.text
        checkbox.font = Typography.text
        checkbox.target = self
        checkbox.action = #selector(checkboxPressed)
        field.font = Typography.text
        field.placeholderString = "https://gitlab.example.com"
        field.setAccessibilityLabel("GitLab 網址")
        field.delegate = self
        field.target = self
        field.action = #selector(fieldEntered)
        field.widthAnchor.constraint(equalToConstant: 300).isActive = true
        statusLine.font = Typography.text
        statusLine.textColor = .secondaryLabelColor
        // 讀不到 token 時狀態行會寫建立指令，要能選取拷貝。
        statusLine.isSelectable = true
        recheckButton.isBordered = false
        recheckButton.font = Typography.text
        recheckButton.contentTintColor = .controlAccentColor
        recheckButton.target = self
        recheckButton.action = #selector(recheckPressed)
        reload()
    }

    /// 每次顯示視窗時重新讀取已儲存的勾選與網址；不讀 token。
    func reload() {
        field.stringValue = preferences.baseURL?.absoluteString ?? ""
        formatError = false
        invalidatePendingCheck()
        tokenStatus = .unchecked
        updateStatus()
    }

    /// 依勾選框目前的狀態儲存。取消勾選時丟掉還沒存的輸入；勾選時有網址就檢查 token，沒有就把游標放進網址欄。
    func toggle() {
        let isOn = checkbox.state == .on
        invalidatePendingCheck()
        tokenStatus = .unchecked
        if !isOn {
            _ = field.abortEditing()
            field.stringValue = preferences.baseURL?.absoluteString ?? ""
            formatError = false
        }
        preferences.setEnabled(isOn)
        updateStatus()
        guard isOn else { return }
        if preferences.activeBaseURL != nil {
            startCheck()
        } else {
            field.window?.makeFirstResponder(field)
        }
    }

    private func startCheck() {
        tokenStatus = .checking
        updateStatus()
        pendingCheck = Task { await recheck() }
    }

    private func invalidatePendingCheck() {
        checkGeneration += 1
        pendingCheck?.cancel()
        pendingCheck = nil
    }

    func commit() {
        switch GitLabPreferences.validate(field.stringValue) {
        case .failure:
            formatError = true
            updateStatus()
        case .success(let url):
            formatError = false
            // 只有網址真的改變才重新檢查：開關視窗或重複 commit 不該去讀鑰匙圈。
            let previousURL = preferences.baseURL
            preferences.save(url)
            if let url { field.stringValue = url.absoluteString }
            guard preferences.baseURL != previousURL else {
                updateStatus()
                return
            }
            invalidatePendingCheck()
            tokenStatus = .unchecked
            updateStatus()
            guard preferences.activeBaseURL != nil else { return }
            startCheck()
        }
    }

    func recheck() async {
        guard preferences.activeBaseURL != nil else { return }
        let generation = checkGeneration
        let result: TokenStatus
        do throws(GitLabError) {
            _ = try await tokenReader.read()
            result = .readable
        } catch {
            result = .failed(error)
        }
        guard generation == checkGeneration else { return }
        tokenStatus = result
        updateStatus()
    }

    func controlTextDidEndEditing(_ notification: Notification) {
        commit()
    }

    @objc private func fieldEntered() { commit() }

    @objc private func checkboxPressed() { toggle() }

    @objc private func recheckPressed() {
        invalidatePendingCheck()
        startCheck()
    }

    private func updateStatus() {
        let isEnabled = preferences.isEnabled
        let baseURL = preferences.activeBaseURL
        checkbox.state = isEnabled ? .on : .off
        field.isEnabled = isEnabled
        // 不能按的時候直接收起來：無框的文字按鈕停用時看起來和可按的一樣。
        let canRecheck = !formatError && baseURL != nil
        recheckButton.isEnabled = canRecheck
        recheckButton.isHidden = !canRecheck
        if !isEnabled {
            statusLine.stringValue = "勾選並填入網址後，GitLab 專案的 Workspace 會顯示指派給你或你開的單。"
            return
        }
        if formatError {
            statusLine.stringValue = "網址要以 http:// 或 https:// 開頭，並包含主機名稱。"
            return
        }
        guard let baseURL else {
            statusLine.stringValue = "填入網址後，標題列會出現「我的單」按鈕。"
            return
        }
        var lines: [String] = []
        if GitLabPreferences.needsATSWarning(baseURL) {
            lines.append("明文 http 只支援區域網路位址，請改用 https。")
        }
        switch tokenStatus {
        case .unchecked: lines.append("Keychain 的 gitlab-token：還沒檢查")
        case .checking: lines.append("Keychain 的 gitlab-token：檢查中…")
        case .readable: lines.append("Keychain 的 gitlab-token：讀得到")
        case .failed(let error):
            if let hint = error.tokenHint {
                lines.append("Keychain 的 gitlab-token：讀不到（找不到這筆）")
                // 指令自成一行，換行只會發生在指令裡，不會和說明攪在一起。
                lines.append("在終端機執行下面的指令，再貼上 token：")
                lines.append(hint.command)
            } else {
                lines.append("Keychain 的 gitlab-token：讀不到（鑰匙圈可能已鎖定）")
            }
        }
        statusLine.stringValue = lines.joined(separator: "\n")
    }
}
