import Foundation
import GhosttyKit
import UniformTypeIdentifiers

/// 使用者在終端機裡 ⌘ 點的連結，以及該怎麼處理它。
///
/// 終端機輸出不可信（`cat` 一個檔案、ssh 遠端、clone 下來的 repo 都能印出連結），不能直接交給系統開啟。
/// 規則移植自 Ghostty 的 `UntrustedURL.swift`（MIT，© Mitchell Hashimoto 與 Ghostty contributors）。
struct TerminalLink: Equatable, Sendable {
    enum Source: Equatable, Sendable {
        /// 程式用 OSC 8 指定的目標，畫面上的文字可以和它完全不同。
        case osc8
        /// 從輸出文字辨識出來的網址或路徑。
        case detected
        /// Ghostty 自己產生的檔案（例如把捲動內容寫成檔案），不必檢查。
        case generated
    }

    enum Denial: Equatable, Sendable {
        case malformed, unsafeCharacters, invalidWebURL, inaccessibleFile, unsafeFile
    }

    enum Decision: Equatable, Sendable {
        /// 可以直接開啟；檔案是解析過 symlink 的實際目標。
        case allow(URL)
        /// 其他 App 註冊的 scheme，先讓使用者看到目標再決定。
        case confirm(URL)
        case deny(Denial)
    }

    let text: String
    let source: Source

    var isFileReference: Bool { Self.url(for: text).isFileURL }

    /// Ghostty 回報的相對路徑以該終端機的目錄為準，不能落到 Splex 程序的工作目錄。
    func relative(to directory: String) -> TerminalLink {
        guard source == .detected, URL(string: text)?.scheme == nil,
              !text.isEmpty, !text.hasPrefix("/"), !text.hasPrefix("~") else { return self }
        return TerminalLink(text: directory + "/" + text, source: source)
    }

    var filePreviewURL: URL? {
        guard source != .generated, validationFailure == nil else { return nil }
        let url = Self.url(for: text)
        guard url.isFileURL, Self.isLocalFileURL(url),
              !url.path.unicodeScalars.contains(where: Self.isUnsafe) else { return nil }
        return URL(fileURLWithPath: url.path)
    }

    private var validationFailure: Denial? {
        if text.unicodeScalars.contains(where: Self.isUnsafe) { return .unsafeCharacters }
        if text.isEmpty || (source == .osc8 && URL(string: text)?.scheme == nil) { return .malformed }
        return nil
    }

    var decision: Decision {
        if source == .generated { return .allow(Self.url(for: text)) }
        // 不可見、換行或反轉文字方向的字元，轉成 URL 時會被編碼而看不出來，所以先檢查原文。
        // OSC 8 的目標必須是完整的網址；輸出裡辨識到的才可能是單純的路徑。
        if let failure = validationFailure { return .deny(failure) }

        let url = Self.url(for: text)
        switch url.scheme?.lowercased() {
        case "http", "https":
            return url.host?.isEmpty == false ? .allow(url) : .deny(.invalidWebURL)
        case "mailto":
            let address = URLComponents(url: url, resolvingAgainstBaseURL: false)?.path ?? ""
            return address.isEmpty ? .deny(.malformed) : .allow(url)
        case "file":
            return Self.fileDecision(for: url)
        default:
            return .confirm(url)
        }
    }

    /// 給使用者看的實際目標：路徑解析過 `..` 與 symlink，看不見的字元顯示成編碼，固定一行。
    var displayText: String {
        let url = Self.url(for: text)
        let target = url.isFileURL ? url.standardizedFileURL.resolvingSymlinksInPath().path : text
        return target.unicodeScalars.reduce(into: "") { result, scalar in
            if Self.isUnsafe(scalar) {
                result += "\\u{\(String(scalar.value, radix: 16, uppercase: true))}"
            } else {
                result.unicodeScalars.append(scalar)
            }
        }
    }

    // MARK: - 私有輔助

    private static func url(for text: String) -> URL {
        if let url = URL(string: text), url.scheme != nil { return url }
        return URL(fileURLWithPath: (text as NSString).expandingTildeInPath)
    }

    private static func fileDecision(for url: URL) -> Decision {
        guard isLocalFileURL(url) else { return .deny(.malformed) }
        guard !url.path.unicodeScalars.contains(where: isUnsafe) else { return .deny(.unsafeCharacters) }

        // 依實際目標判斷，symlink 的名字再無害也沒用。
        let target = URL(fileURLWithPath: url.path).standardizedFileURL.resolvingSymlinksInPath()
        guard let values = try? target.resourceValues(
            forKeys: [.contentTypeKey, .isDirectoryKey, .isExecutableKey, .isRegularFileKey]),
            values.isDirectory == true || values.isRegularFile == true
        else { return .deny(.inaccessibleFile) }

        let isUnsafe = unsafeExtensions.contains(target.pathExtension.lowercased())
            || values.contentType.map { type in unsafeTypes.contains { type.conforms(to: $0) } } == true
            || (values.isDirectory != true && values.isExecutable == true)
        return isUnsafe ? .deny(.unsafeFile) : .allow(target)
    }

    private static func isLocalFileURL(_ url: URL) -> Bool {
        // query 與 fragment 不屬於檔案路徑；指定其他主機的 file URL 可能觸發網路存取。
        let host = url.host?.lowercased() ?? ""
        return url.query == nil && url.fragment == nil && (host.isEmpty || host == "localhost")
    }

    static func isUnsafe(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x00...0x1F, 0x7F...0x9F: true  // 控制字元
        case 0x061C, 0x200B...0x200F, 0x202A...0x202E, 0x2066...0x2069: true  // 零寬、文字方向
        case 0x2028...0x2029: true  // 行、段落分隔
        case 0x2060, 0xFEFF: true  // 不可見的連接字元、BOM
        default: false
        }
    }

    /// 沒有執行權限也會被系統拿去執行或改設定的檔案。
    private static let unsafeExtensions: Set<String> = [
        "action", "app", "applescript", "class", "command", "desktop", "inetloc", "jar", "mobileconfig", "mpkg", "pkg",
        "scpt", "terminal", "tool", "url", "webloc", "workflow",
    ]
    private static let unsafeTypes: [UTType] = [.application, .executable, .script]
}

extension TerminalLink.Denial {
    var message: String {
        switch self {
        case .malformed: "連結不是完整的網址。"
        case .unsafeCharacters: "連結含有看不見或換行的字元。"
        case .invalidWebURL: "網址沒有主機名稱。"
        case .inaccessibleFile: "檔案不存在，或不是一般的檔案與資料夾。"
        case .unsafeFile: "開啟這個檔案可能會執行程式。"
        }
    }
}

extension TerminalLink {
    private static let webLinkPattern = try! NSRegularExpression(
        pattern: #"(?i)(?<![a-z0-9+.-])(https?://)[^\s<>"'`「」『』（）【】〈〉《》〔〕〖〗〘〙〚〛［］｛｝｢｣“”‘’＂＇＜＞，。；：！？、…．｡､]+"#)
    private static let trailingWebPunctuation: Set<Character> = Set(".,;!?…。，；！？、”’»›」』")

    static func detectWebLink(in line: String, atUTF16Offset offset: Int) -> TerminalLink? {
        guard offset >= 0, offset < line.utf16.count else { return nil }
        let range = NSRange(line.startIndex..<line.endIndex, in: line)
        guard let match = webLinkPattern.matches(in: line, range: range).first(where: {
            NSLocationInRange(offset, $0.range)
        }), let candidateRange = Range(match.range, in: line) else { return nil }
        let url = droppingExternalPunctuation(from: line[candidateRange])
        let linkRange = NSRange(location: match.range.location, length: url.utf16.count)
        guard linkRange.length > match.range(at: 1).length, NSLocationInRange(offset, linkRange) else { return nil }
        return TerminalLink(text: String(url), source: .detected)
    }

    private static func droppingExternalPunctuation(from candidate: Substring) -> Substring {
        var openBrackets: [Character] = []
        var matchedClosings: Set<String.Index> = []
        for index in candidate.indices {
            switch candidate[index] {
            case "(", "[": openBrackets.append(candidate[index])
            case ")" where openBrackets.last == "(", "]" where openBrackets.last == "[":
                openBrackets.removeLast()
                matchedClosings.insert(index)
            default: break
            }
        }

        var trimmed = candidate
        while let last = trimmed.last {
            let lastIndex = candidate.index(before: trimmed.endIndex)
            let isUnpairedClosing = (last == ")" || last == "]") && !matchedClosings.contains(lastIndex)
            guard trailingWebPunctuation.contains(last) || isUnpairedClosing else { break }
            trimmed.removeLast()
        }
        return trimmed
    }

    /// 內容不是 UTF-8 或沒有內容時為 nil。
    init?(_ action: ghostty_action_open_url_s) {
        guard let url = action.url else { return nil }
        let bytes = UnsafeRawBufferPointer(start: url, count: Int(action.len))
        guard let text = String(bytes: bytes, encoding: .utf8) else { return nil }
        let source: Source
        switch action.kind {
        case GHOSTTY_ACTION_OPEN_URL_KIND_TEXT, GHOSTTY_ACTION_OPEN_URL_KIND_HTML: source = .generated
        case GHOSTTY_ACTION_OPEN_URL_KIND_UNKNOWN: source = .detected
        default: source = .osc8  // 包含之後才會有的種類：先用最嚴的規則
        }
        self.init(text: text, source: source)
    }
}
