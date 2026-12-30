import Foundation
import Testing

@testable import SanctuaryCore

#if canImport(CryptoKit)
import CryptoKit

private let trialMegabytes = ProcessInfo.processInfo.environment["SANCTUARY_TRIAL_MB"].flatMap(Int.init)

/// How fast a large video is encrypted and decrypted, and how much memory that takes. Run on its own, optimised:
/// SANCTUARY_TRIAL_MB=2048 swift test -c release -Xswiftc -enable-testing --filter EncryptionTrial
@Suite(.enabled(if: trialMegabytes != nil)) struct EncryptionTrial {
    @Test func largeVideo_EncryptedAndDecrypted() throws {
        let folder = TemporaryFolder()
        let files = DiskLocalFileAccessor(root: folder.url)
        let vault = Vault(
            identity: .random(), crypto: CryptoKitPrimitives(), files: files, makeSha256: { CryptoKitSha256() })
        let url = try files.newFile()
        var hash = SHA256()
        var generator = SystemRandomNumberGenerator()
        let block = Data((0..<(1 << 20) / 8).flatMap { _ in withUnsafeBytes(of: generator.next()) { Array($0) } })
        try files.write(url) { write in
            for _ in 0..<trialMegabytes! {
                hash.update(data: block)
                try write(block)
            }
        }
        let checksum = FileChecksum(sizeBytes: Int64(trialMegabytes!) << 20, sha256: Data(hash.finalize()))
        let before = peakMegabytes()

        var sealed: Vault.Sealed?
        let encrypting = try ContinuousClock().measure {
            sealed = try vault.seal(
                FileToUpload(url: url, name: "trial.mov", contentType: "video/quicktime"), checksum: checksum)
        }
        let record = RemoteFile(
            id: UUID(), name: "trial.mov", contentType: "video/quicktime", sizeBytes: sealed!.checksum.sizeBytes,
            sha256: sealed!.checksum.sha256, uploadedAt: Date(), contentTag: sealed!.file.contentTag)
        files.remove(url)
        let decrypting = try ContinuousClock().measure {
            _ = try vault.open(sealed!.file.url, of: record)
        }

        func rate(_ time: Duration) -> Int {
            Int(Double(trialMegabytes!) / (Double(time.components.seconds) + Double(time.components.attoseconds) / 1e18))
        }
        print(
            "TRIAL \(trialMegabytes!) MB: encrypt \(rate(encrypting)) MB/s, decrypt \(rate(decrypting)) MB/s, "
                + "peak memory \(before) MB before and \(peakMegabytes()) MB after")
    }

    private func peakMegabytes() -> Int {
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        return Int(usage.ru_maxrss) >> 20
    }
}
#endif
