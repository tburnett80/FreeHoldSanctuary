import Foundation
import Photos
import SanctuaryCore
import UIKit
import UniformTypeIdentifiers

/// The iPhone's photo library. Of an edited item both the original and the edited version are read.
struct PhotoKitLibraryAccessor: PhotoLibraryAccessor {
    func access() -> PhotoAccess {
        Self.access(PHPhotoLibrary.authorizationStatus(for: .readWrite))
    }

    func requestAccess() async -> PhotoAccess {
        Self.access(await PHPhotoLibrary.requestAuthorization(for: .readWrite))
    }

    func items() async throws -> [PhotoItem] {
        Self.items(in: PHAsset.fetchAssets(with: nil))
    }

    func items(ids: [String]) async throws -> [PhotoItem] {
        Self.items(in: PHAsset.fetchAssets(withLocalIdentifiers: ids, options: nil))
    }

    private static func items(in assets: PHFetchResult<PHAsset>) -> [PhotoItem] {
        var items: [PhotoItem] = []
        assets.enumerateObjects { asset, _, _ in
            let all = PHAssetResource.assetResources(for: asset)
            let resources = all.compactMap { Self.resource($0, among: all) }
                .sorted { $0.kind.original == nil && $1.kind.original != nil }
            // The note of how it was edited is left out: the edited version itself is kept.
            let notes = resources.contains { $0.kind.original != nil }
                ? all.count { $0.type == .adjustmentData } : 0
            if !resources.isEmpty {
                items.append(
                    PhotoItem(
                        id: asset.localIdentifier, takenAt: asset.creationDate, changedAt: asset.modificationDate,
                        resources: resources,
                        // An edit and a RAW file are further resources. A burst stands for shots not listed here.
                        hasUnsavedParts: resources.count + notes != all.count || asset.representsBurst,
                        hasAdjustments: asset.hasAdjustments))
            }
        }
        return items
    }

    func export(_ resource: PhotoResource, ofItem id: String, to destination: URL) async throws {
        guard let asset = PHAsset.fetchAssets(withLocalIdentifiers: [id], options: nil).firstObject,
            let original = PHAssetResource.assetResources(for: asset)
                .first(where: { Self.kind($0.type) == resource.kind })
        else {
            throw SanctuaryError.photoUnavailable
        }
        let options = PHAssetResourceRequestOptions()
        // With "Optimize iPhone Storage" the original may be only in iCloud.
        options.isNetworkAccessAllowed = true
        do {
            try await PHAssetResourceManager.default().writeData(for: original, toFile: destination, options: options)
        } catch {
            throw SanctuaryError.photoUnavailable
        }
    }

    func add(_ resources: [RestoredResource], takenAt: Date?) async throws -> String? {
        // The change block runs before the call returns, and is the only writer.
        nonisolated(unsafe) var made: String?
        // Photos takes an edited version only with a note of who edited it. With it, "Revert" gives the original back.
        // Photos refuses the note as data, so it goes in a file.
        var note: URL?
        if resources.contains(where: { $0.kind.original != nil }) {
            let file = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).plist")
            try PropertyListSerialization.data(
                fromPropertyList: [
                    "adjustmentFormatIdentifier": Bundle.main.bundleIdentifier ?? "FreeHoldSanctuary",
                    "adjustmentFormatVersion": "1", "adjustmentData": Data("restored".utf8),
                    "adjustmentRenderTypes": 0,
                ] as [String: Any], format: .binary, options: 0
            ).write(to: file)
            note = file
        }
        let noteFile = note
        defer { noteFile.map { try? FileManager.default.removeItem(at: $0) } }
        do {
            try await PHPhotoLibrary.shared().performChanges {
                let request = PHAssetCreationRequest.forAsset()
                request.creationDate = takenAt
                made = request.placeholderForCreatedAsset?.localIdentifier
                for resource in resources {
                    let options = PHAssetResourceCreationOptions()
                    options.originalFilename = resource.name
                    let type: PHAssetResourceType =
                        switch resource.kind {
                        case .photo: .photo
                        case .video: .video
                        case .pairedVideo: .pairedVideo
                        case .editedPhoto: .fullSizePhoto
                        case .editedVideo: .fullSizeVideo
                        case .editedPairedVideo: .fullSizePairedVideo
                        }
                    request.addResource(with: type, fileURL: resource.url, options: options)
                }
                if let noteFile {
                    request.addResource(with: .adjustmentData, fileURL: noteFile, options: nil)
                }
            }
        } catch {
            throw SanctuaryError.photoUnavailable
        }
        return made
    }

    func thumbnail(ofItem id: String) async -> Data? {
        guard let asset = PHAsset.fetchAssets(withLocalIdentifiers: [id], options: nil).firstObject else {
            return nil
        }
        let options = PHImageRequestOptions()
        // One answer, and nothing fetched from iCloud just for a small picture.
        options.deliveryMode = .highQualityFormat
        options.resizeMode = .fast
        return await withCheckedContinuation { continuation in
            PHImageManager.default().requestImage(
                for: asset, targetSize: CGSize(width: 320, height: 320), contentMode: .aspectFill, options: options
            ) { image, _ in
                continuation.resume(returning: image?.jpegData(compressionQuality: 0.7))
            }
        }
    }

    func remove(ids: [String]) async throws {
        let assets = PHAsset.fetchAssets(withLocalIdentifiers: ids, options: nil)
        do {
            try await PHPhotoLibrary.shared().performChanges {
                PHAssetChangeRequest.deleteAssets(assets)
            }
        } catch let error as PHPhotosError where error.code == .userCancelled {
            throw CancellationError()
        } catch {
            throw SanctuaryError.photoUnavailable
        }
    }

    private static func kind(_ type: PHAssetResourceType) -> PhotoResource.Kind? {
        switch type {
        case .photo: .photo
        case .video: .video
        case .pairedVideo: .pairedVideo
        case .fullSizePhoto: .editedPhoto
        case .fullSizeVideo: .editedVideo
        case .fullSizePairedVideo: .editedPairedVideo
        default: nil
        }
    }

    private static func resource(_ found: PHAssetResource, among all: [PHAssetResource]) -> PhotoResource? {
        guard let kind = kind(found.type) else { return nil }
        var name = found.originalFilename
        // Photos calls every edited version "FullSizeRender", which says nothing in a list.
        if let original = kind.original, let source = all.first(where: { Self.kind($0.type) == original }) {
            name = "\((source.originalFilename as NSString).deletingPathExtension) (edited)."
                + (found.originalFilename as NSString).pathExtension
        }
        return PhotoResource(
            kind: kind, name: name,
            contentType: UTType(found.uniformTypeIdentifier)?.preferredMIMEType ?? "application/octet-stream")
    }

    private static func access(_ status: PHAuthorizationStatus) -> PhotoAccess {
        switch status {
        case .authorized: .full
        case .limited: .limited
        case .notDetermined: .notAsked
        default: .denied
        }
    }
}
