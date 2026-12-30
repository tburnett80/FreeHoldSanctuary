import Foundation
import Testing

@testable import SanctuaryCore

#if canImport(CryptoKit)
/// Thousands of damaged files. None may crash the reader, and none may give other content than what was sealed.
@Suite struct AgeDamageTests {
    /// The same damage on every run, so a failure can be looked into.
    private struct Seeded: RandomNumberGenerator {
        var state: UInt64 = 20_261_230
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var value = state
            value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
            value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB
            return value ^ (value >> 31)
        }
    }

    private func damaged(_ file: Data, _ random: inout Seeded) -> Data {
        var file = file
        let at = Int.random(in: 0..<file.count, using: &random)
        // Where the header is, which is where most of the parsing is, is hit more often than its share.
        let place = Bool.random(using: &random) ? at : at % min(file.count, 200)
        switch Int.random(in: 0..<6, using: &random) {
        case 0: file[place] ^= 1 << Int.random(in: 0..<8, using: &random)
        case 1: file.removeSubrange(place...)
        case 2: file.remove(at: place)
        case 3: file.insert(UInt8.random(in: .min ... .max, using: &random), at: place)
        case 4: file += Data((0..<Int.random(in: 1...40, using: &random)).map { _ in UInt8(10) })
        default: file.replaceSubrange(place..<min(place + 32, file.count), with: file.suffix(32))
        }
        return file
    }

    @Test(arguments: [(0, 700), (1_000, 1_500), (65_536, 200), (131_072, 100)])
    func damagedFile_IsRefused(size: Int, tries: Int) throws {
        let crypto = CryptoKitPrimitives()
        let identity = AgeIdentity.random()
        let content = Data((0..<size).map { UInt8(truncatingIfNeeded: $0) })
        var encryptor = try AgeEncryptor(recipient: identity.recipient(crypto), crypto: crypto)
        var sealed = Data()
        try encryptor.update(content) { sealed.append($0) }
        try encryptor.finish { sealed.append($0) }

        var random = Seeded()
        var accepted = 0
        for _ in 0..<tries {
            let file = damaged(sealed, &random)
            guard file != sealed else { continue }
            var decryptor = AgeDecryptor(identity: identity, crypto: crypto)
            var opened = Data()
            do {
                let step = Int.random(in: 1...70_000, using: &random)
                for start in stride(from: 0, to: file.count, by: step) {
                    try decryptor.update(Data(file.dropFirst(start).prefix(step))) { opened.append($0) }
                }
                try decryptor.finish { opened.append($0) }
                accepted += 1
            } catch {}
        }
        #expect(accepted == 0)
    }
}
#endif
