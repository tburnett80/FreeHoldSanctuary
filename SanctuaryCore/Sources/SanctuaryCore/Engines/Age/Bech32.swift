import Foundation

/// The encoding of `age` keys (BIP 173, without its length limit).
enum Bech32 {
    private static let characters = Array("qpzry9x8gf2tvdw0s3jn54khce6mua7l")

    static func encode(_ data: Data, prefix: String) -> String {
        let values = regroup(Array(data), from: 8, to: 5, pads: true) ?? []
        let checksum = polymod(expand(prefix) + values + Array(repeating: 0, count: 6)) ^ 1
        let check = (0..<6).map { UInt8((checksum >> UInt32(5 * (5 - $0))) & 31) }
        return prefix + "1" + String((values + check).map { characters[Int($0)] })
    }

    /// Nil unless the text is intact, all in one case and has this prefix.
    static func decode(_ text: String, prefix: String) -> Data? {
        guard text == text.lowercased() || text == text.uppercased() else { return nil }
        let lower = text.lowercased()
        guard lower.hasPrefix(prefix + "1") else { return nil }
        var values: [UInt8] = []
        for character in lower.dropFirst(prefix.count + 1) {
            guard let value = characters.firstIndex(of: character) else { return nil }
            values.append(UInt8(value))
        }
        guard values.count >= 6, polymod(expand(prefix) + values) == 1,
            let bytes = regroup(Array(values.dropLast(6)), from: 5, to: 8, pads: false)
        else { return nil }
        return Data(bytes)
    }

    private static func expand(_ prefix: String) -> [UInt8] {
        prefix.utf8.map { $0 >> 5 } + [0] + prefix.utf8.map { $0 & 31 }
    }

    private static func polymod(_ values: [UInt8]) -> UInt32 {
        let generator: [UInt32] = [0x3b6a57b2, 0x26508e6d, 0x1ea119fa, 0x3d4233dd, 0x2a1462b3]
        var checksum: UInt32 = 1
        for value in values {
            let top = checksum >> 25
            checksum = (checksum & 0x1ffffff) << 5 ^ UInt32(value)
            for bit in 0..<5 where (top >> UInt32(bit)) & 1 == 1 {
                checksum ^= generator[bit]
            }
        }
        return checksum
    }

    private static func regroup(_ values: [UInt8], from: Int, to: Int, pads: Bool) -> [UInt8]? {
        var buffer = 0
        var bits = 0
        var result: [UInt8] = []
        let mask = (1 << to) - 1
        for value in values {
            buffer = (buffer << from | Int(value)) & 0xffffff
            bits += from
            while bits >= to {
                bits -= to
                result.append(UInt8((buffer >> bits) & mask))
            }
        }
        if pads {
            if bits > 0 {
                result.append(UInt8((buffer << (to - bits)) & mask))
            }
        } else if bits >= from || (buffer << (to - bits)) & mask != 0 {
            return nil
        }
        return result
    }
}
