import Foundation

/// 計算每個終端機最終的環境變數：注入控制通道的 token／socket 與 `splex` CLI 的位置。
enum ControlEnvironment {
    private static let tokenName = "SPLEX_SESSION_TOKEN"
    private static let socketName = "SPLEX_SOCKET"
    private static let helpersSuffix = "/Splex.app/Contents/Helpers"

    /// token 與 socket 必須同時存在才注入；缺一時連輸入裡已有的值也移除，
    /// 避免 Workspace 設定偽造的 `SPLEX_SESSION_TOKEN`／`SPLEX_SOCKET` 殘留。
    /// PATH 開頭固定放 `helpersPath`，並剔除其他（例如另一份安裝的）Splex Helpers 目錄，
    /// 以免 `splex` 指令解析到別的版本。
    static func apply(
        to environment: [String: String],
        token: String?,
        socketPath: String?,
        helpersPath: String,
        processPath: String
    ) -> [String: String] {
        var result = environment
        result.removeValue(forKey: tokenName)
        result.removeValue(forKey: socketName)
        if let token, let socketPath {
            result[tokenName] = token
            result[socketName] = socketPath
        }
        result["SPLEX_CLI"] = helpersPath + "/splex"

        let remainingEntries = (environment["PATH"] ?? processPath)
            .split(separator: ":", omittingEmptySubsequences: true)
            .map(String.init)
            .filter { !$0.hasSuffix(helpersSuffix) }
        result["PATH"] = ([helpersPath] + remainingEntries).joined(separator: ":")
        return result
    }
}
