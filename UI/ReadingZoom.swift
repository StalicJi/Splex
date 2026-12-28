import AppKit
import Carbon.HIToolbox
import Combine

/// 閱讀檢視共用的內文字級偏好。
@MainActor
final class ReadingZoom {
    static let defaultsKey = "SplexReadingPointSize"
    static let defaultPointSize = Int(ReadingType.bodySize)
    private static let allowedSizes = 9...28
    private let defaults: UserDefaults

    @Published private(set) var pointSize: Int

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let value = defaults.object(forKey: Self.defaultsKey)
        if let number = value as? NSNumber,
           !["f", "d"].contains(String(cString: number.objCType)),
           let saved = number as? Int, Self.allowedSizes.contains(saved) {
            pointSize = saved
        } else {
            pointSize = Self.defaultPointSize
        }
    }

    enum Action {
        case increase, decrease, reset

        init?(event: NSEvent) {
            guard event.type == .keyDown else { return nil }
            let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])
            guard flags == .command || flags == [.command, .shift] else { return nil }
            switch event.characters {
            case "=", "+", "＝", "＋": self = .increase
            case "-", "－", "−":
                guard flags == .command else { return nil }
                self = .decrease
            case "0", "０":
                guard flags == .command else { return nil }
                self = .reset
            default:
                // 注音等輸入法可能回傳組字字元，此時以 ANSI 實體鍵判斷。
                guard event.characters?.utf8.allSatisfy({ $0 < 128 }) != true else { return nil }
                switch Int(event.keyCode) {
                case kVK_ANSI_Equal: self = .increase
                case kVK_ANSI_Minus where flags == .command: self = .decrease
                case kVK_ANSI_0 where flags == .command: self = .reset
                default: return nil
                }
            }
        }
    }

    func apply(_ action: Action) {
        let next = switch action {
        case .increase: min(pointSize + 1, Self.allowedSizes.upperBound)
        case .decrease: max(pointSize - 1, Self.allowedSizes.lowerBound)
        case .reset: Self.defaultPointSize
        }
        guard next != pointSize else { return }
        defaults.set(next, forKey: Self.defaultsKey)
        pointSize = next
    }
}
