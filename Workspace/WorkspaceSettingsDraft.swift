/// 設定畫面編輯的內容：Workspace 本身的欄位，以及關聯的 Project。
///
/// 由 `WorkspaceManager.settingsDraft(for:)` 產生、`applySettings(_:to:)` 套用，
/// 畫面只需要處理這個值，不必知道設定實際存在哪些模型裡。
struct WorkspaceSettingsDraft: Equatable {
    var name: String
    /// 沒有開啟中的終端機時，新 Tab 與重新啟動使用的目錄。
    var workingDirectory: String
    /// 新終端機執行的指令；空字串表示使用者的登入 Shell。
    var defaultCommand: String
    var environment: [String: String]
    /// nil 表示不關聯 Project。
    var project: ProjectSettingsDraft?
    /// 畫面顯示的儲存對象，含首次關聯與改關聯。nil 沿用原本的關聯規則。
    var relinkTarget: ProjectRelinkTarget? = nil
}

enum ProjectRelinkTarget: Hashable {
    case existing(ProjectID)
    case new(rootDirectory: String)
}

struct ProjectSettingsDraft: Equatable {
    var name: String
    /// 所有關聯此 Project 的 Workspace 都會帶入；同名時 Workspace 的設定優先。
    var environment: [String: String]
}
