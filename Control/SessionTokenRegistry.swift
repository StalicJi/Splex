import Foundation
import Security

/// 為每個終端機發放隨機 token，並把 CLI 帶來的 token 反查回 SessionID。
@MainActor
final class SessionTokenRegistry {
    private static let tokenByteCount = 32

    private let isLive: (SessionID) -> Bool
    private let randomBytes: (Int) -> [UInt8]?
    private var tokens: [SessionID: String] = [:]

    var count: Int { tokens.count }

    init(
        isLive: @escaping (SessionID) -> Bool,
        randomBytes: @escaping (Int) -> [UInt8]? = SessionTokenRegistry.secureRandomBytes
    ) {
        self.isLive = isLive
        self.randomBytes = randomBytes
    }

    nonisolated static func secureRandomBytes(_ count: Int) -> [UInt8]? {
        var bytes = [UInt8](repeating: 0, count: count)
        let status = SecRandomCopyBytes(kSecRandomDefault, count, &bytes)
        return status == errSecSuccess ? bytes : nil
    }

    /// 亂數取得失敗時回傳 nil（不發放 token）。重啟的 session 會換新的 SessionID，
    /// 所以順便清掉已結束 session 的舊 token，避免表一直長大。
    func issue(for sessionID: SessionID) -> String? {
        guard let bytes = randomBytes(Self.tokenByteCount), bytes.count == Self.tokenByteCount else { return nil }
        let token = bytes.map { String(format: "%02x", $0) }.joined()
        tokens = tokens.filter { isLive($0.key) }
        tokens[sessionID] = token
        return token
    }

    func sessionID(for token: String) -> SessionID? {
        let candidate = Array(token.utf8)
        var match: SessionID?
        // 每個 token 都比較到底，不在第一個符合時提早離開，避免洩漏比對進度。
        for (sessionID, stored) in tokens where Self.constantTimeEquals(Array(stored.utf8), candidate) {
            match = sessionID
        }
        guard let match, isLive(match) else { return nil }
        return match
    }

    private nonisolated static func constantTimeEquals(_ lhs: [UInt8], _ rhs: [UInt8]) -> Bool {
        guard lhs.count == rhs.count else { return false }
        var difference: UInt8 = 0
        for index in lhs.indices { difference |= lhs[index] ^ rhs[index] }
        return difference == 0
    }
}
