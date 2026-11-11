import AppKit

/// 設定視窗的 GitLab 組：網址輸入框、狀態行與「重新檢查」。
///
/// 離開輸入框或按 Return 時才驗證並儲存；token 只在儲存成功後與按「重新檢查」時讀，
/// 打開視窗不讀，避免鑰匙圈鎖住時跳出解鎖視窗。
@MainActor
final class GitLabSettingsRow: NSObject, NSTextFieldDelegate {
    private enum TokenStatus {
        case unchecked
        case readable
        case failed(GitLabError)
    }

    let label = NSTextField(labelWithString: "GitLab：")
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
        field.font = Typography.text
        field.placeholderString = "https://gitlab.example.com"
        field.setAccessibilityLabel("GitLab 網址")
        field.delegate = self
        field.target = self
        field.action = #selector(fieldEntered)
        field.widthAnchor.constraint(equalToConstant: 300).isActive = true
        statusLine.font = Typography.text
        statusLine.textColor = .secondaryLabelColor
        recheckButton.isBordered = false
        recheckButton.font = Typography.text
        recheckButton.contentTintColor = .controlAccentColor
        recheckButton.target = self
        recheckButton.action = #selector(recheckPressed)
        reload()
    }

    /// 每次顯示視窗時重新讀取已儲存的網址；不讀 token。
    func reload() {
        field.stringValue = preferences.baseURL?.absoluteString ?? ""
        formatError = false
        invalidatePendingCheck()
        tokenStatus = .unchecked
        updateStatus()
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
            guard url != nil else { return }
            pendingCheck = Task { await recheck() }
        }
    }

    func recheck() async {
        guard preferences.baseURL != nil else { return }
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

    @objc private func recheckPressed() {
        invalidatePendingCheck()
        pendingCheck = Task { await recheck() }
    }

    private func updateStatus() {
        let baseURL = preferences.baseURL
        recheckButton.isHidden = formatError || baseURL == nil
        if formatError {
            statusLine.stringValue = "網址要以 http:// 或 https:// 開頭，並包含主機名稱。"
            return
        }
        guard let baseURL else {
            statusLine.stringValue = "填入網址後，標題列會出現 GitLab 清單按鈕。"
            return
        }
        var lines: [String] = []
        if GitLabPreferences.needsATSWarning(baseURL) {
            lines.append("明文 http 只支援區域網路位址，請改用 https。")
        }
        switch tokenStatus {
        case .unchecked: break
        case .readable: lines.append("Keychain 的 gitlab-token：讀得到")
        case .failed(.tokenNotFound): lines.append("Keychain 的 gitlab-token：讀不到（找不到這筆）")
        case .failed: lines.append("Keychain 的 gitlab-token：讀不到（鑰匙圈可能已鎖定）")
        }
        statusLine.stringValue = lines.joined(separator: "\n")
    }
}
