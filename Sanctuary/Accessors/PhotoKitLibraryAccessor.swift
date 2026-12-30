import Foundation
import Photos
import SanctuaryCore
import UIKit
import UniformTypeIdentifiers

/// The iPhone's photo library. Only originals are read, not edited versions.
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
            let resources = all.compactMap(Self.resource)
            if !resources.isEmpty {
                items.append(
                    PhotoItem(
                        id: asset.localIdentifier, takenAt: asset.creationDate, changedAt: asset.modificationDate,
                        resources: resources,
                        // An edit and a RAW file are further resources. A burst stands for shots not listed here.
                        hasUnsavedParts: resources.count != all.count || asset.representsBurst))
            }
        }
        return items
    }

    func export(_ resource: PhotoResource, ofItem id: String, to destination: URL) async throws {
        guard let asset = PHAsset.fetchAssets(withLocalIdentifiers: [id], options: nil).firstObject,
            let original = PHAssetResource.assetResources(for: asset)
                .first(where: { Self.resource($0)?.kind == resource.kind })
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
                        }
                    request.addResource(with: type, fileURL: resource.url, options: options)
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

    private static func resource(_ original: PHAssetResource) -> PhotoResource? {
        let kind: PhotoResource.Kind
        switch original.type {
        case .photo: kind = .photo
        case .video: kind = .video
        case .pairedVideo: kind = .pairedVideo
        default: return nil
        }
        return PhotoResource(
            kind: kind, name: original.originalFilename,
            contentType: UTType(original.uniformTypeIdentifier)?.preferredMIMEType ?? "application/octet-stream")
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
