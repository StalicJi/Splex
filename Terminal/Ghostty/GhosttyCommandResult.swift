import Foundation
import GhosttyKit

extension CommandResult {
    /// libghostty 以負數表示沒有結束碼，duration 的單位是奈秒。
    init(_ raw: ghostty_action_command_finished_s) {
        exitCode = raw.exit_code < 0 ? nil : Int(raw.exit_code)
        duration = TimeInterval(raw.duration) / 1_000_000_000
    }
}
