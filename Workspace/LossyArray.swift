import Foundation
import os

/// 解碼時丟棄壞掉的元素、保留其餘的陣列。
///
/// 用在存進 `workspaces.json` 的清單：`VersionedJSONFile` 解碼失敗會把整份檔案當損毀，
/// 一筆讀不懂的元素不能讓所有 Workspace 跟著消失。
struct LossyArray<Element: Codable>: Codable {
    private static var logger: Logger {
        Logger(subsystem: Bundle.main.bundleIdentifier ?? "Splex", category: "Workspace")
    }

    var elements: [Element]

    init(_ elements: [Element] = []) {
        self.elements = elements
    }

    init(from decoder: Decoder) throws {
        guard var container = try? decoder.unkeyedContainer() else {
            Self.logger.error("清單不是陣列，整份丟棄")
            elements = []
            return
        }
        var decoded: [Element] = []
        while !container.isAtEnd {
            if let element = try? container.decode(Element.self) {
                decoded.append(element)
            } else {
                // 解碼失敗時容器不會前進，要用空殼元素跳過，否則會無限迴圈。
                _ = try? container.decode(DiscardedElement.self)
                Self.logger.error("丟棄一筆讀不懂的 \(String(describing: Element.self), privacy: .public)")
            }
        }
        elements = decoded
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.unkeyedContainer()
        for element in elements { try container.encode(element) }
    }
}

extension LossyArray: Equatable where Element: Equatable {}
extension LossyArray: Sendable where Element: Sendable {}

private struct DiscardedElement: Decodable {
    init(from decoder: Decoder) throws {}
}
