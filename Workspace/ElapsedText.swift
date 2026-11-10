import Foundation

/// 把經過秒數寫成「N 秒」「N 分 M 秒」「N 小時 M 分」。
enum ElapsedText {
    static func format(seconds: TimeInterval) -> String {
        let wholeSeconds = max(Int(seconds), 0)
        if wholeSeconds < 60 { return "\(wholeSeconds) 秒" }
        if wholeSeconds < 3_600 { return "\(wholeSeconds / 60) 分 \(wholeSeconds % 60) 秒" }
        return "\(wholeSeconds / 3_600) 小時 \(wholeSeconds % 3_600 / 60) 分"
    }
}
