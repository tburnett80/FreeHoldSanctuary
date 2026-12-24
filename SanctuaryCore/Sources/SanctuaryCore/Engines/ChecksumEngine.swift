import Foundation

public protocol ChecksumEngine: Sendable {
    func checksum(of file: URL) async throws -> FileChecksum
}

public struct DefaultChecksumEngine: ChecksumEngine {
    private let files: any LocalFileAccessor
    private let makeSha256: MakeSha256

    public init(files: any LocalFileAccessor, makeSha256: @escaping MakeSha256) {
        self.files = files
        self.makeSha256 = makeSha256
    }

    public func checksum(of file: URL) async throws -> FileChecksum {
        var hasher = makeSha256()
        var size: Int64 = 0
        try files.read(file) { chunk in
            try Task.checkCancellation()
            hasher.update(chunk)
            size += Int64(chunk.count)
        }
        return FileChecksum(sizeBytes: size, sha256: hasher.digest())
    }
}
