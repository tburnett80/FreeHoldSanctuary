import Foundation

/// scrypt (RFC 7914), which turns a password into a key slowly and with much memory, so that guessing passwords is
/// costly. `age` locks a file to a password with it, and CryptoKit does not have it.
enum Scrypt {
    /// `n` is the number of blocks kept in memory, a power of two. The memory used is 128 * `r` * `n` bytes.
    static func key(
        password: Data, salt: Data, n: Int, r: Int, p: Int, bytes: Int, crypto: any CryptoPrimitives
    ) -> Data {
        let blockBytes = 128 * r
        var blocks = [UInt8](pbkdf2(password, salt: salt, bytes: p * blockBytes, crypto))
        for part in 0..<p {
            mix(&blocks, at: part * blockBytes, n: n, r: r)
        }
        return pbkdf2(password, salt: Data(blocks), bytes: bytes, crypto)
    }

    /// PBKDF2 with HMAC-SHA-256 and one round, which is all scrypt asks of it.
    private static func pbkdf2(_ password: Data, salt: Data, bytes: Int, _ crypto: any CryptoPrimitives) -> Data {
        var key = Data(capacity: bytes + 32)
        var number: UInt32 = 1
        while key.count < bytes {
            key.append(crypto.authenticate(salt + withUnsafeBytes(of: number.bigEndian) { Data($0) }, key: password))
            number += 1
        }
        return Data(key.prefix(bytes))
    }

    /// ROMix: fills the memory with one version of the block after another, then reads them back in an order that
    /// depends on the block, so none of them can be left out.
    private static func mix(_ blocks: inout [UInt8], at start: Int, n: Int, r: Int) {
        let words = 32 * r
        var x = [UInt32](repeating: 0, count: words)
        for word in 0..<words {
            for byte in 0..<4 {
                x[word] |= UInt32(blocks[start + 4 * word + byte]) << (8 * byte)
            }
        }
        var y = [UInt32](repeating: 0, count: words)
        var memory = [UInt32](repeating: 0, count: words * n)
        memory.withUnsafeMutableBufferPointer { memory in
            x.withUnsafeMutableBufferPointer { x in
                y.withUnsafeMutableBufferPointer { y in
                    for index in 0..<n {
                        (memory.baseAddress! + index * words).update(from: x.baseAddress!, count: words)
                        blockMix(x.baseAddress!, into: y.baseAddress!, r: r)
                        x.baseAddress!.update(from: y.baseAddress!, count: words)
                    }
                    for _ in 0..<n {
                        let kept = memory.baseAddress! + Int(x[words - 16]) % n * words
                        var word = 0
                        while word < words {
                            x[word] ^= kept[word]
                            word &+= 1
                        }
                        blockMix(x.baseAddress!, into: y.baseAddress!, r: r)
                        x.baseAddress!.update(from: y.baseAddress!, count: words)
                    }
                }
            }
        }
        for word in 0..<words {
            for byte in 0..<4 {
                blocks[start + 4 * word + byte] = UInt8(truncatingIfNeeded: x[word] >> (8 * byte))
            }
        }
    }

    private static func blockMix(_ input: UnsafeMutablePointer<UInt32>, into output: UnsafeMutablePointer<UInt32>, r: Int) {
        var block = [UInt32](repeating: 0, count: 16)
        block.withUnsafeMutableBufferPointer { buffer in
            let block = buffer.baseAddress!
            block.update(from: input + (2 * r - 1) * 16, count: 16)
            var part = 0
            while part < 2 * r {
                var word = 0
                while word < 16 {
                    block[word] ^= input[part * 16 + word]
                    word &+= 1
                }
                salsa(block)
                // The even parts go to the first half, the odd ones to the second.
                (output + (part / 2 + (part % 2) * r) * 16).update(from: block, count: 16)
                part &+= 1
            }
        }
    }

    /// Salsa20/8.
    private static func salsa(_ block: UnsafeMutablePointer<UInt32>) {
        var x0 = block[0], x1 = block[1], x2 = block[2], x3 = block[3]
        var x4 = block[4], x5 = block[5], x6 = block[6], x7 = block[7]
        var x8 = block[8], x9 = block[9], x10 = block[10], x11 = block[11]
        var x12 = block[12], x13 = block[13], x14 = block[14], x15 = block[15]
        @inline(__always) func turn(_ value: UInt32, _ bits: UInt32) -> UInt32 {
            (value &<< bits) | (value &>> (32 &- bits))
        }
        var round = 0
        while round < 4 {
            x4 ^= turn(x0 &+ x12, 7); x8 ^= turn(x4 &+ x0, 9); x12 ^= turn(x8 &+ x4, 13); x0 ^= turn(x12 &+ x8, 18)
            x9 ^= turn(x5 &+ x1, 7); x13 ^= turn(x9 &+ x5, 9); x1 ^= turn(x13 &+ x9, 13); x5 ^= turn(x1 &+ x13, 18)
            x14 ^= turn(x10 &+ x6, 7); x2 ^= turn(x14 &+ x10, 9); x6 ^= turn(x2 &+ x14, 13); x10 ^= turn(x6 &+ x2, 18)
            x3 ^= turn(x15 &+ x11, 7); x7 ^= turn(x3 &+ x15, 9); x11 ^= turn(x7 &+ x3, 13); x15 ^= turn(x11 &+ x7, 18)
            x1 ^= turn(x0 &+ x3, 7); x2 ^= turn(x1 &+ x0, 9); x3 ^= turn(x2 &+ x1, 13); x0 ^= turn(x3 &+ x2, 18)
            x6 ^= turn(x5 &+ x4, 7); x7 ^= turn(x6 &+ x5, 9); x4 ^= turn(x7 &+ x6, 13); x5 ^= turn(x4 &+ x7, 18)
            x11 ^= turn(x10 &+ x9, 7); x8 ^= turn(x11 &+ x10, 9); x9 ^= turn(x8 &+ x11, 13); x10 ^= turn(x9 &+ x8, 18)
            x12 ^= turn(x15 &+ x14, 7); x13 ^= turn(x12 &+ x15, 9); x14 ^= turn(x13 &+ x12, 13); x15 ^= turn(x14 &+ x13, 18)
            round &+= 1
        }
        block[0] &+= x0; block[1] &+= x1; block[2] &+= x2; block[3] &+= x3
        block[4] &+= x4; block[5] &+= x5; block[6] &+= x6; block[7] &+= x7
        block[8] &+= x8; block[9] &+= x9; block[10] &+= x10; block[11] &+= x11
        block[12] &+= x12; block[13] &+= x13; block[14] &+= x14; block[15] &+= x15
    }
}
