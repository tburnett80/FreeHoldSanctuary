import Foundation
import Testing

@testable import SanctuaryCore

#if canImport(CryptoKit)
/// The official `age` test vectors (see `Tests/Fixtures/cctv/README.md`). Each is a small text header, an empty line
/// and an encrypted file. What the header expects to succeed must, with that content, and everything else must fail.
@Suite struct AgeVectorTests {
    private static let folder = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .appending(path: "Fixtures/cctv/vectors")
    private static let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path))?.sorted() ?? []

    @Test func vectors_AreThere() {
        #expect(Self.names.count == 92)
    }

    @Test(arguments: names) func vector_EndsAsItShould(name: String) throws {
        let data = try Data(contentsOf: Self.folder.appending(path: name))
        let end = try #require(data.range(of: Data("\n\n".utf8)))
        var fields: [String: [String]] = [:]
        for line in String(decoding: data[..<end.lowerBound], as: UTF8.self).split(separator: "\n") {
            let parts = line.split(separator: ":", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            if parts.count == 2 { fields[parts[0], default: []].append(parts[1]) }
        }
        var file = Data(data[end.upperBound...])
        if fields["compressed"] != nil {
            // Without the two bytes that say it is zlib, which this reader does not take.
            file = try (Data(file.dropFirst(2)) as NSData).decompressed(using: .zlib) as Data
        }

        let opened = Result { try open(file, fields) }

        if fields["expect"] == ["success"] {
            var hash = CryptoKitSha256()
            hash.update(try opened.get())
            #expect(hash.digest().hex == fields["payload"]?.first)
        } else {
            #expect(throws: (any Error).self) { _ = try opened.get() }
        }
    }

    private func open(_ file: Data, _ fields: [String: [String]]) throws -> Data {
        let crypto = CryptoKitPrimitives()
        if let password = fields["passphrase"]?.first {
            return try DefaultKeyBackupEngine(crypto: crypto).open(file, password: password)
        }
        // Some vectors fail before any key matters, and name none.
        let identity = fields["identity"]?.first.flatMap { AgeIdentity($0) } ?? AgeIdentity.random()
        var decryptor = AgeDecryptor(identity: identity, crypto: crypto)
        var opened = Data()
        // In pieces of an odd size, as a file arrives.
        for start in stride(from: 0, to: file.count, by: 1_000) {
            try decryptor.update(Data(file.dropFirst(start).prefix(1_000))) { opened.append($0) }
        }
        try decryptor.finish { opened.append($0) }
        return opened
    }
}
#endif
