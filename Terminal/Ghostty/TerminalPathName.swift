import Darwin
import Foundation

/// 以畫面文字中的 Character 為單位剝除檔名周圍的標點。範圍都相對於同一行。
enum TerminalPathName {
    private static let separators = Set("，。；：！？、")
    private static let hard = Set("'\"`“”‘’「」『』,;|=*<>")
    private static let brackets: [Character: Character] = [
        "(": ")", "[": "]", "{": "}", "（": "）", "［": "］", "｛": "｝", "【": "】", "《": "》", "〈": "〉",
    ]

    private static func isHard(_ character: Character) -> Bool {
        if hard.contains(character) { return true }
        guard let scalar = character.unicodeScalars.first, !scalar.isASCII else { return false }
        switch scalar.properties.generalCategory {
        case .otherSymbol, .mathSymbol, .modifierSymbol, .currencySymbol: return true
        default: return false
        }
    }

    private static func isCJK(_ character: Character) -> Bool {
        switch character.unicodeScalars.first!.value {
        case 0x3040...0x30FF, 0x3100...0x312F, 0x3400...0x9FFF, 0xAC00...0xD7AF,
             0xF900...0xFAFF, 0x20000...0x3FFFF: true
        default: false
        }
    }

    static func resolve(text: String, offset: Int, directory: String, home: String) -> String? {
        find(in: text, offset: offset) { name in
            let path: String
            if name.hasPrefix("/") { path = name }
            else if name.hasPrefix("~/") { path = home + name.dropFirst() }
            else { path = directory + "/" + name }
            var info = stat()
            guard stat(path, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return nil }
            return URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL.path
        }
    }

    static func find(in text: String, offset: Int, lookup: (String) -> String?) -> String? {
        guard offset >= 0, offset < text.utf16.count,
              let index = String.Index(utf16Offset: offset, in: text).samePosition(in: text) else { return nil }
        let start = text[..<index].lastIndex(of: "\n").map { text.index(after: $0) } ?? text.startIndex
        let end = text[index...].firstIndex(of: "\n") ?? text.endIndex
        let line = Array(text[start..<end])
        let click = text.distance(from: start, to: index)
        guard line.indices.contains(click) else { return nil }
        // 保留原字拼出路徑，分隔、括號與文字分類只看 Character 的第一個 scalar。
        let symbols = line.map { Character(String($0.unicodeScalars.first!)) }
        let symbol = symbols[click]
        guard !symbol.isWhitespace, !isHard(symbol), !separators.contains(symbol) else { return nil }
        let whole = segment(symbols, around: click, separatedBy: { $0.isWhitespace })
        let raw = segment(symbols, around: click, separatedBy: { $0.isWhitespace || separators.contains($0) })
        let followsSlash = start != text.startIndex && text[..<text.index(before: start)].last == "/"
        func eligible(_ range: Range<Int>) -> Bool {
            valid(line[range]) && !(followsSlash && symbols[..<range.lowerBound].allSatisfy(\.isWhitespace))
        }
        guard eligible(raw), !String(line[raw]).contains("://") else { return nil }

        var tested = Set<String>()
        func query(_ range: Range<Int>) -> String? {
            let name = String(line[range])
            return tested.insert(name).inserted ? lookup(name) : nil
        }
        if eligible(whole), let found = query(whole) { return found }

        var pending: Set<Range<Int>> = [raw]
        var visited = Set<Range<Int>>()
        while tested.count < 32, let range = pending.max(by: {
            ($0.count, -$0.lowerBound) < ($1.count, -$1.lowerBound)
        }) {
            pending.remove(range)
            visited.insert(range)
            if let found = query(range) { return found }
            guard range.contains(click) else { continue }
            for child in children(symbols, range: range, click: click) where !child.isEmpty && !visited.contains(child) {
                // 不能把路徑的一部分剝掉，誤開目前目錄下的同名檔案。
                if !symbols[raw.lowerBound..<child.lowerBound].contains("/"),
                   !symbols[child.upperBound..<raw.upperBound].contains("/") { pending.insert(child) }
            }
        }
        return nil
    }

    private static func valid(_ part: ArraySlice<Character>) -> Bool {
        part.count <= 1024 && !part.contains { $0.unicodeScalars.contains(where: TerminalLink.isUnsafe) }
    }

    private static func segment(_ line: [Character], around click: Int,
                                separatedBy stop: (Character) -> Bool) -> Range<Int> {
        var left = click
        var right = click + 1
        while left > 0, !stop(line[left - 1]) { left -= 1 }
        while right < line.count, !stop(line[right]) { right += 1 }
        return left..<right
    }

    private static func children(_ line: [Character], range: Range<Int>, click: Int) -> [Range<Int>] {
        let first = range.lowerBound
        let end = range.upperBound
        let last = end - 1
        let left = line[first..<click].lastIndex(where: isHard).map { $0 + 1 } ?? first
        let right = line[click..<end].firstIndex(where: isHard) ?? end
        var result = [left..<right]
        var stack: [Int] = []
        var pairs: [Int: Int] = [:]
        for i in range {
            if brackets[line[i]] != nil { stack.append(i) }
            else if let open = stack.last, brackets[line[open]] == line[i] {
                pairs[i] = stack.removeLast()
            }
        }
        if first < click, line[first] == "@" || stack.contains(first) { result.append((first + 1)..<end) }
        if last > click, ".:!?".contains(line[last]) || (brackets.values.contains(line[last]) && pairs[last] == nil) {
            result.append(first..<last)
        }
        if let open = pairs[last] {
            if open < click, click < last { result.append((open + 1)..<last) }
            if click < open { result.append(first..<open) }
        }
        if let cut = line[(click + 1)..<end].firstIndex(where: { $0 == ":" || $0 == "#" }) {
            result.append(first..<cut)
        }
        let name = String(line[range])
        if let suffix = name.range(of: #"(:[0-9]+(:[0-9]+)?|#L[0-9]+)$"#, options: .regularExpression) {
            let cut = first + name.distance(from: name.startIndex, to: suffix.lowerBound)
            if click >= cut { result.append(first..<cut) }
        }
        if !isCJK(line[click]) {
            let begin = line[first..<click].lastIndex(where: isCJK).map { $0 + 1 } ?? first
            let finish = line[click..<end].firstIndex(where: isCJK) ?? end
            let part = line[begin..<finish]
            if part.contains(".") || part.contains("/") { result.append(begin..<finish) }
        }
        return result
    }
}
