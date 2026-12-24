import CoreTransferable
import Foundation
import SanctuaryCore
import UniformTypeIdentifiers

/// A photo or video from the picker, copied as a file so a large video never has to fit in memory.
struct PickedFile: Transferable {
    let file: FileToUpload

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .movie) { try Self(copying: $0) }
        FileRepresentation(importedContentType: .image) { try Self(copying: $0) }
    }

    /// The system removes its own file as soon as this returns.
    private init(copying received: ReceivedTransferredFile) throws {
        let copy = try AppSetup.localFiles.newFile()
        do {
            try FileManager.default.copyItem(at: received.file, to: copy)
        } catch {
            AppSetup.localFiles.remove(copy)
            throw SanctuaryError.deviceStorage
        }
        let type = UTType(filenameExtension: received.file.pathExtension)
        file = FileToUpload(
            url: copy,
            name: received.file.lastPathComponent,
            contentType: type?.preferredMIMEType ?? "application/octet-stream")
    }
}
