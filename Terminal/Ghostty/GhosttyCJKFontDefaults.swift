import Foundation

/// Splex 預設的 CJK 字型對應（Ghostty 的 `font-codepoint-map`），依系統偏好語言選系統內建的 CJK 字型。
///
/// 為什麼需要：Ghostty 只有 CJK 統一漢字（U+4E00–U+9FFF）會請 macOS 依語系挑字型，其他字元（例如注音組字時的 ㄨ）
/// 會從所有已安裝字型裡挑，可能挑到使用者裝的標楷體；而後續的漢字會優先沿用已載入、剛好有這個字的字型，
/// 結果整串中文都變成標楷體，縮放重建字型後才恢復。固定對應整個 CJK 範圍，就不會受載入順序影響。
///
/// 在使用者設定檔之前載入：`font-codepoint-map` 後寫的優先，使用者自己的對應仍然有效。
/// 對應的字型缺某個字時，Ghostty 會照常往下找 fallback 字型。
enum GhosttyCJKFontDefaults {
    /// 漢字、CJK 標點、全形字元等中日共用的範圍。
    private static let sharedRanges = [
        "U+2E80-U+2FDF",  // 部首
        "U+3000-U+303F",  // CJK 符號與標點
        "U+3400-U+4DBF",  // 擴充 A
        "U+4E00-U+9FFF",  // 統一漢字
        "U+F900-U+FAFF",  // 相容漢字
        "U+FE30-U+FE4F",  // 相容形式（直排標點）
        "U+FF00-U+FFEF",  // 半形與全形
    ]
    private static let kanaRanges = ["U+3040-U+309F", "U+30A0-U+30FF"]
    private static let bopomofoRanges = ["U+3100-U+312F", "U+31A0-U+31BF"]
    private static let hangulRanges = ["U+1100-U+11FF", "U+3130-U+318F", "U+AC00-U+D7AF"]

    /// 設定檔的一行；偏好語言裡沒有中日韓語言時為 nil，維持 Ghostty 原本的行為。
    static func configLine(preferredLanguages: [String] = Locale.preferredLanguages) -> String? {
        guard let (font, ranges) = preferredLanguages.lazy.compactMap(fontAndRanges(for:)).first else { return nil }
        return "font-codepoint-map = \(ranges.joined(separator: ","))=\(font)"
    }

    private static func fontAndRanges(for language: String) -> (font: String, ranges: [String])? {
        let locale = Locale(identifier: language)
        switch locale.language.languageCode?.identifier {
        case "zh":
            let traditional = locale.language.script?.identifier == "Hant"
                || ["TW", "HK", "MO"].contains(locale.language.region?.identifier ?? "")
            let font = !traditional ? "PingFang SC"
                : locale.language.region?.identifier == "HK" ? "PingFang HK" : "PingFang TC"
            return (font, sharedRanges + bopomofoRanges + kanaRanges)
        case "ja":
            return ("Hiragino Sans", sharedRanges + kanaRanges)
        case "ko":
            return ("Apple SD Gothic Neo", hangulRanges)
        default:
            return nil
        }
    }
}
