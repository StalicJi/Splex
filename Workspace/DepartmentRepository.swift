import Foundation

typealias DepartmentRepository = VersionedJSONFile<DepartmentDocument>

extension VersionedJSONFile where Document == DepartmentDocument {
    static func defaultFileURL() throws -> URL {
        try defaultFileURL(named: "departments.json")
    }
}

struct DepartmentDocument: VersionedDocument {
    static let currentSchemaVersion = 1

    var schemaVersion = Self.currentSchemaVersion
    var departments = LossyArray<Department>()
    var conversations = LossyArray<DepartmentConversation>()
    var isAllPaused = false
}

/// 保留秒以下的時間精度，讓重開後的送達排序與用量重置邊界一致。
@propertyWrapper
struct DepartmentTimestamp: Codable, Equatable, Sendable {
    var wrappedValue: Date

    init(wrappedValue: Date) {
        self.wrappedValue = wrappedValue
    }

    init(from decoder: Decoder) throws {
        wrappedValue = try Date(from: decoder)
    }

    func encode(to encoder: Encoder) throws {
        try wrappedValue.encode(to: encoder)
    }
}
