import CryptoKit
import Foundation

/// The secret that admits devices to a group.
///
/// Every device in a group uses the same code. Connections are encrypted with keys derived from it, and devices
/// that don't have it can't connect. Codes are always random: a short or memorable one could be guessed by
/// anyone who records a connection.
public struct GroupCode: Hashable, Sendable {
    private let secret: Data

    private static let byteCount = 16
    /// Crockford's base 32, which leaves out letters that are easily confused with digits.
    private static let alphabet = Array("0123456789ABCDEFGHJKMNPQRSTVWXYZ")

    /// Creates a new random code.
    public init() {
        secret = SymmetricKey(size: .bits128).withUnsafeBytes { Data($0) }
    }

    /// Reads a code typed or scanned by a person. Ignores case, spaces and dashes, and accepts common mix-ups
    /// such as the letter O for zero.
    ///
    /// Returns `nil` if the text isn't a valid code. A checksum catches most typing mistakes.
    public init?(_ text: String) {
        var bits: [Bool] = []
        for character in text.uppercased() where !character.isWhitespace && character != "-" {
            let normalized: Character =
                switch character {
                case "O": "0"
                case "I", "L": "1"
                default: character
                }
            guard let value = Self.alphabet.firstIndex(of: normalized) else { return nil }
            bits += (0..<5).reversed().map { value >> $0 & 1 == 1 }
        }
        // 128 bits of secret and 7 bits of checksum fill 27 characters exactly.
        guard bits.count == 135 else { return nil }
        let bytes = stride(from: 0, to: 128, by: 8).map { start in
            bits[start..<start + 8].reduce(UInt8(0)) { $0 << 1 | ($1 ? 1 : 0) }
        }
        let checksum = bits[128...].reduce(UInt8(0)) { $0 << 1 | ($1 ? 1 : 0) }
        secret = Data(bytes)
        guard checksum == Self.checksum(of: secret) else { return nil }
    }

    /// The code as text, for example `7N4C2-...`. Anyone who sees this can join the group.
    public var text: String {
        var bits: [Bool] = []
        for byte in secret { bits += (0..<8).reversed().map { byte >> $0 & 1 == 1 } }
        let checksum = Self.checksum(of: secret)
        bits += (0..<7).reversed().map { checksum >> $0 & 1 == 1 }
        let characters = stride(from: 0, to: bits.count, by: 5).map { start in
            Self.alphabet[bits[start..<start + 5].reduce(0) { $0 << 1 | ($1 ? 1 : 0) }]
        }
        return stride(from: 0, to: characters.count, by: 5)
            .map { String(characters[$0..<min($0 + 5, characters.count)]) }
            .joined(separator: "-")
    }

    private static func checksum(of secret: Data) -> UInt8 {
        Array(SHA256.hash(data: secret))[0] >> 1
    }

    /// The key that protects connections.
    var connectionKey: Data { derive("connection", bytes: 32) }

    /// Lets devices recognize others in their group before connecting. Doesn't reveal the code.
    var advertisedTag: String {
        derive("discovery", bytes: 8).map { String(format: "%02x", $0) }.joined()
    }

    private func derive(_ purpose: String, bytes: Int) -> Data {
        HKDF<SHA256>.deriveKey(
            inputKeyMaterial: SymmetricKey(data: secret),
            info: Data("FogMachine 5 \(purpose)".utf8),
            outputByteCount: bytes
        ).withUnsafeBytes { Data($0) }
    }
}

extension GroupCode: CustomStringConvertible, CustomDebugStringConvertible {
    /// Hides the secret, so that it doesn't end up in logs. Use ``text`` to show the code to a person.
    public var description: String { "GroupCode(\(advertisedTag))" }
    public var debugDescription: String { description }
}
