import Foundation

struct FilePaneState: Codable, Equatable, Sendable {
    enum Mode: String, Codable, Sendable {
        case preview, source
    }

    let path: String
    var mode: Mode = .preview
    var width: Double = 0.5
    var isZoomed = false

    var url: URL { URL(fileURLWithPath: path) }
    var isMarkdown: Bool { GitSyntaxLanguage.forPath(path) == .markdown }

    var isValid: Bool {
        path.hasPrefix("/") && !path.unicodeScalars.contains(where: TerminalLink.isUnsafe)
            && (SplitTree.minimumRatio...SplitTree.maximumRatio).contains(width)
    }
}
