import AppKit

/// Splex 外框 UI 的外觀：跟隨系統、淺色、深色。選擇記在 UserDefaults，下次啟動沿用。
///
/// 外框（Sidebar、工具列、Git 歷史等）與終端機都跟著切換：Ghostty 設定檔有 `theme = light:X,dark:Y` 時換成對應的主題，
/// 沒有自訂背景時，淺色使用 Splex 淡灰背景，深色沿用視窗背景（見 `GhosttyRuntime`）。
enum AppearanceMode: String, CaseIterable {
    case system, light, dark

    private static let defaultsKey = "SplexAppearanceMode"

    static var current: AppearanceMode {
        get { AppearanceMode(rawValue: UserDefaults.standard.string(forKey: defaultsKey) ?? "") ?? .system }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: defaultsKey) }
    }

    var title: String {
        switch self {
        case .system: "跟隨系統"
        case .light: "淺色"
        case .dark: "深色"
        }
    }

    /// 選擇外觀：記住並立即套用（設定視窗與「顯示方式」選單共用）。
    @MainActor
    static func select(_ mode: AppearanceMode) {
        current = mode
        mode.apply()
    }

    @MainActor
    func apply() {
        NSApp.appearance = switch self {
        case .system: nil
        case .light: NSAppearance(named: .aqua)
        case .dark: NSAppearance(named: .darkAqua)
        }
    }
}
