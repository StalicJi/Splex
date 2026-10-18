import Foundation
import OSLog

/// 帶 `schemaVersion` 的設定文件（Workspace、任務）。
protocol VersionedDocument: Codable, Equatable, Sendable {
    static var currentSchemaVersion: Int { get }

    /// 依版本逐步轉換舊格式的 JSON。新增版本時在這裡加入轉換步驟，
    /// 例如：`if version < 2 { data = try migrateV1ToV2(data) }`。
    static func migrate(_ data: Data, from version: Int) throws -> Data
}

extension VersionedDocument {
    static func migrate(_ data: Data, from version: Int) throws -> Data { data }
}

/// 讀取設定檔的結果。
enum DocumentLoadResult<Document: Equatable>: Equatable {
    /// 第一次使用，尚無設定檔。
    case empty
    case loaded(Document)
    /// 設定檔無法使用（損毀、版本過新等），已備份原檔並改用空白設定。
    case recovered(reason: String, backupURL: URL?)
}

/// 版本化設定文件的 JSON 持久化。
///
/// - 寫入使用原子寫入（先寫暫存檔再替換），寫到一半當機也不會留下殘缺的檔案。
/// - 讀取失敗不會讓 App 崩潰：原檔改名備份，回傳 `.recovered`，由呼叫端提示使用者。
/// - 只持有不可變的檔案路徑，可以安全地在背景佇列寫檔。
struct VersionedJSONFile<Document: VersionedDocument>: Sendable {
    private static var logger: Logger { Logger(subsystem: Bundle.main.bundleIdentifier ?? "Splex", category: "Settings") }

    let fileURL: URL

    init(fileURL: URL) {
        self.fileURL = fileURL
    }

    /// `~/Library/Application Support/<bundle id>/<fileName>`
    static func defaultFileURL(named fileName: String) throws -> URL {
        let support = try FileManager.default.url(
            for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        let folderName = Bundle.main.bundleIdentifier ?? "Splex"
        return support.appendingPathComponent(folderName, isDirectory: true).appendingPathComponent(fileName)
    }

    func load() -> DocumentLoadResult<Document> {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return .empty }
        do {
            let data = try Data(contentsOf: fileURL)
            return .loaded(try Self.decode(data))
        } catch {
            let reason = (error as? LocalizedError)?.errorDescription ?? String(describing: error)
            Self.logger.error("\(fileURL.lastPathComponent, privacy: .public) 無法讀取：\(reason, privacy: .public)")
            return .recovered(reason: reason, backupURL: backUpUnreadableFile())
        }
    }

    static func encode(_ document: Document) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(document)
    }

    /// 寫入已編碼的資料。會自動建立上層目錄。
    func write(_ data: Data) throws {
        try FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: fileURL, options: .atomic)
    }

    func save(_ document: Document) throws {
        try write(Self.encode(document))
    }

    // MARK: - 解碼與遷移

    enum DecodeError: LocalizedError, Equatable {
        case unsupportedSchemaVersion(Int)

        var errorDescription: String? {
            switch self {
            case .unsupportedSchemaVersion(let version):
                "設定檔版本 \(version) 比目前 App 支援的版本 \(Document.currentSchemaVersion) 新。"
            }
        }
    }

    private struct VersionProbe: Decodable {
        let schemaVersion: Int
    }

    static func decode(_ data: Data) throws -> Document {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let version = try decoder.decode(VersionProbe.self, from: data).schemaVersion
        guard version <= Document.currentSchemaVersion else {
            throw DecodeError.unsupportedSchemaVersion(version)
        }
        let migrated = try Document.migrate(data, from: version)
        return try decoder.decode(Document.self, from: migrated)
    }

    /// 把無法讀取的檔案改名保存，避免下次存檔時覆蓋掉使用者的資料。
    private func backUpUnreadableFile() -> URL? {
        let timestamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "-")
        let backupURL = fileURL.deletingPathExtension()
            .appendingPathExtension("unreadable-\(timestamp).json")
        do {
            try FileManager.default.moveItem(at: fileURL, to: backupURL)
            return backupURL
        } catch {
            Self.logger.error("無法備份 \(fileURL.lastPathComponent, privacy: .public)：\(error.localizedDescription, privacy: .public)")
            return nil
        }
    }
}
