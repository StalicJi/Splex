import Foundation
import OSLog

/// 讀取 Workspace 設定檔的結果。
enum WorkspaceLoadResult: Equatable {
    /// 第一次使用，尚無設定檔。
    case empty
    case loaded(WorkspaceDocument)
    /// 設定檔無法使用（損毀、版本過新等），已備份原檔並改用空白設定。
    case recovered(reason: String, backupURL: URL?)
}

/// Workspace 設定的 JSON 持久化。
///
/// - 寫入使用原子寫入（先寫暫存檔再替換），寫到一半當機也不會留下殘缺的檔案。
/// - 讀取失敗不會讓 App 崩潰：原檔改名備份，回傳 `.recovered`，由呼叫端提示使用者。
/// - 物件只持有不可變的檔案路徑，可以安全地在背景佇列寫檔。
final class WorkspaceRepository: Sendable {
    private static let logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "DevMux", category: "Workspace")

    let fileURL: URL

    init(fileURL: URL) {
        self.fileURL = fileURL
    }

    /// `~/Library/Application Support/<bundle id>/workspaces.json`
    static func defaultFileURL() throws -> URL {
        let support = try FileManager.default.url(
            for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        let folderName = Bundle.main.bundleIdentifier ?? "DevMux"
        return support.appendingPathComponent(folderName, isDirectory: true)
            .appendingPathComponent("workspaces.json")
    }

    func load() -> WorkspaceLoadResult {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return .empty }
        do {
            let data = try Data(contentsOf: fileURL)
            return .loaded(try Self.decode(data))
        } catch {
            let reason = (error as? LocalizedError)?.errorDescription ?? String(describing: error)
            Self.logger.error("Workspace 設定檔無法讀取：\(reason, privacy: .public)")
            return .recovered(reason: reason, backupURL: backUpUnreadableFile())
        }
    }

    static func encode(_ document: WorkspaceDocument) throws -> Data {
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

    func save(_ document: WorkspaceDocument) throws {
        try write(Self.encode(document))
    }

    // MARK: - 解碼與遷移

    enum DecodeError: LocalizedError, Equatable {
        case unsupportedSchemaVersion(Int)

        var errorDescription: String? {
            switch self {
            case .unsupportedSchemaVersion(let version):
                "設定檔版本 \(version) 比目前 App 支援的版本 \(WorkspaceDocument.currentSchemaVersion) 新。"
            }
        }
    }

    private struct VersionProbe: Decodable {
        let schemaVersion: Int
    }

    static func decode(_ data: Data) throws -> WorkspaceDocument {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let version = try decoder.decode(VersionProbe.self, from: data).schemaVersion
        guard version <= WorkspaceDocument.currentSchemaVersion else {
            throw DecodeError.unsupportedSchemaVersion(version)
        }
        let migrated = try migrate(data, from: version)
        return try decoder.decode(WorkspaceDocument.self, from: migrated)
    }

    /// 依版本逐步轉換舊格式的 JSON。目前只有第 1 版，新增版本時在這裡加入轉換步驟，
    /// 例如：`if version < 2 { data = try migrateV1ToV2(data) }`。
    private static func migrate(_ data: Data, from version: Int) throws -> Data {
        data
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
            Self.logger.error("無法備份 Workspace 設定檔：\(error.localizedDescription, privacy: .public)")
            return nil
        }
    }
}
