import CoreFoundation
import Darwin
import Foundation
import UniformTypeIdentifiers

struct FilePaneSnapshot: Equatable, Sendable {
    enum Encoding: String, Equatable, Sendable {
        case utf8 = "UTF-8"
        case utf16 = "UTF-16"
        case big5 = "Big5"
    }

    enum Content: Equatable, Sendable {
        case text(String, encoding: Encoding, bytes: Int)
        case tooLarge(Int)
        case unsupported
        case missing
        case unreadable
    }

    let path: String
    let content: Content
    fileprivate var revision: Revision?

    init(path: String, content: Content) {
        self.path = path
        self.content = content
    }

    fileprivate init(path: String, content: Content, revision: Revision?) {
        self.init(path: path, content: content)
        self.revision = revision
    }

    fileprivate struct Revision: Equatable, Sendable {
        let device: dev_t
        let inode: ino_t
        let size: off_t
        let modifiedSeconds: Int
        let modifiedNanoseconds: Int
        let changedSeconds: Int
        let changedNanoseconds: Int

        init(_ value: stat) {
            device = value.st_dev
            inode = value.st_ino
            size = value.st_size
            modifiedSeconds = value.st_mtimespec.tv_sec
            modifiedNanoseconds = value.st_mtimespec.tv_nsec
            changedSeconds = value.st_ctimespec.tv_sec
            changedNanoseconds = value.st_ctimespec.tv_nsec
        }
    }
}

struct FilePaneContents: Sendable {
    private(set) var latest: FilePaneSnapshot?
    private(set) var lastText: FilePaneSnapshot.Content?
    var viewport: CGPoint = .zero

    mutating func update(with snapshot: FilePaneSnapshot) {
        latest = snapshot
        if case .text = snapshot.content { lastText = snapshot.content }
    }
}

struct FilePaneReader: Sendable {
    static let byteLimit = 2 * 1024 * 1024
    static let previewByteLimit = 512 * 1024

    /// 傳入上次的結果時，只在路徑或檔案版本變動後讀取內容。
    var read: @Sendable (URL, FilePaneSnapshot?) async -> FilePaneSnapshot? = { url, previous in
        let operation = Task.detached(priority: .userInitiated) { load(url, previous: previous) }
        return await withTaskCancellationHandler {
            await operation.value
        } onCancel: {
            operation.cancel()
        }
    }

    private static func load(_ url: URL, previous: FilePaneSnapshot?) -> FilePaneSnapshot? {
        guard !Task.isCancelled else { return nil }
        let target = url.resolvingSymlinksInPath()
        let path = target.path
        func snapshot(_ content: FilePaneSnapshot.Content, revision: FilePaneSnapshot.Revision? = nil) -> FilePaneSnapshot? {
            let result = FilePaneSnapshot(path: path, content: content, revision: revision)
            return result == previous ? nil : result
        }
        guard !path.unicodeScalars.contains(where: TerminalLink.isUnsafe) else { return snapshot(.unsupported) }

        var info = stat()
        guard lstat(path, &info) == 0 else {
            return snapshot(errno == ENOENT || errno == ENOTDIR ? .missing : .unreadable)
        }
        guard (info.st_mode & S_IFMT) == S_IFREG else { return snapshot(.unsupported) }
        // 先排除非一般檔，並防止檢查後被換成 symlink 或 FIFO 時跟過去或阻塞。
        let fd = open(path, O_RDONLY | O_CLOEXEC | O_NONBLOCK | O_NOFOLLOW)
        guard fd >= 0 else { return snapshot(errno == ENOENT ? .missing : .unreadable) }
        defer { close(fd) }
        guard fstat(fd, &info) == 0 else { return snapshot(.unreadable) }
        guard (info.st_mode & S_IFMT) == S_IFREG else { return snapshot(.unsupported) }
        let revision = FilePaneSnapshot.Revision(info)
        guard previous?.path != path || previous?.revision != revision else { return nil }

        if info.st_size > byteLimit {
            let type = try? target.resourceValues(forKeys: [.contentTypeKey]).contentType
            if let type, !type.conforms(to: .text),
               [.image, .pdf, .audio, .movie, .archive, .executable].contains(where: { type.conforms(to: $0) }) {
                return snapshot(.unsupported, revision: revision)
            }
            return snapshot(.tooLarge(Int(info.st_size)), revision: revision)
        }

        var data = Data()
        data.reserveCapacity(Int(info.st_size))
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        while !Task.isCancelled {
            let length = min(buffer.count, byteLimit + 1 - data.count)
            let count = buffer.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress, length) }
            if count < 0 {
                if errno == EINTR { continue }
                return snapshot(.unreadable)
            }
            if count == 0 { break }
            data.append(contentsOf: buffer.prefix(count))
            if data.count > byteLimit {
                let size = fstat(fd, &info) == 0 ? max(Int(info.st_size), data.count) : data.count
                return snapshot(.tooLarge(size), revision: revision)
            }
        }
        guard !Task.isCancelled else { return nil }
        return snapshot(decode(data), revision: revision)
    }

    private static func decode(_ data: Data) -> FilePaneSnapshot.Content {
        let big5 = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(
            CFStringEncoding(CFStringEncodings.big5.rawValue)))
        let encodings: [(String.Encoding, FilePaneSnapshot.Encoding)]
        if data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF]) {
            encodings = [(.utf16, .utf16)]
        } else if data.contains(0) {
            // 無 BOM 時，只有足量的零值規律出現在同一個位元組位置才視為 UTF-16。
            let sample = data.prefix(256)
            let zeros = sample.enumerated().reduce(into: [0, 0]) { counts, byte in
                if byte.element == 0 { counts[byte.offset % 2] += 1 }
            }
            if zeros[0] >= 4 && zeros[1] == 0 {
                encodings = [(.utf16BigEndian, .utf16)]
            } else if zeros[1] >= 4 && zeros[0] == 0 {
                encodings = [(.utf16LittleEndian, .utf16)]
            } else {
                return .unsupported
            }
        } else {
            encodings = [(.utf8, .utf8), (big5, .big5)]
        }
        for (encoding, label) in encodings {
            if let text = String(data: data, encoding: encoding),
               !text.unicodeScalars.contains(where: isBinaryControl) {
                return .text(text, encoding: label, bytes: data.count)
            }
        }
        return .unsupported
    }

    private static func isBinaryControl(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0...8, 14...31, 127...159: true
        default: false
        }
    }
}
