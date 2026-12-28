import Foundation

enum FilePaneLink: Equatable {
    case ignore
    case system(TerminalLink)
    case preview(TerminalLink)

    init(_ url: URL, document: URL) {
        let reference = url.absoluteString
        if reference.hasPrefix("#") {
            self = .ignore
        } else if url.scheme != nil || url.host != nil {
            self = .system(TerminalLink(text: reference, source: .osc8))
        } else if url.query != nil && url.path.isEmpty {
            // 沒有檔名時保留原本的網址檢查。
            let absolute = URL(string: reference, relativeTo: document)?.absoluteString ?? reference
            self = .system(TerminalLink(text: absolute, source: .osc8))
        } else {
            let link = TerminalLink(text: url.path, source: .detected)
                .relative(to: document.deletingLastPathComponent().path)
            self = .preview(link)
        }
    }
}
