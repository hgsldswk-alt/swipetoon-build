import Photos
import PhotosUI
import SwiftUI
import UIKit

enum LivePhotoFrames {
    enum Failure: Error { case missingMotion, tooShort }

    static func videoIndex(in types: [PHAssetResourceType]) -> Int? {
        types.firstIndex(of: .fullSizePairedVideo) ?? types.firstIndex(of: .pairedVideo)
    }

    static func load(_ item: PhotosPickerItem) async throws -> [UIImage] {
        try Task.checkCancellation()
        guard let live = try await item.loadTransferable(type: PHLivePhoto.self) else {
            throw Failure.missingMotion
        }
        try Task.checkCancellation()
        let resources = PHAssetResource.assetResources(for: live)
        guard let index = videoIndex(in: resources.map(\.type)) else { throw Failure.missingMotion }
        let resource = resources[index]
        return try await extract { url in
            let options = PHAssetResourceRequestOptions()
            options.isNetworkAccessAllowed = true
            try await PHAssetResourceManager.default().writeData(for: resource, toFile: url, options: options)
        }
    }

    static func extract(write: (URL) async throws -> Void) async throws -> [UIImage] {
        let file = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString).appendingPathExtension("mov")
        defer { try? FileManager.default.removeItem(at: file) }
        try Task.checkCancellation()
        try await write(file)
        try Task.checkCancellation()
        let frames = try await VideoFrames.extract(url: file, count: 10, sampleRate: 12)
        try Task.checkCancellation()
        guard frames.count >= 2 else { throw Failure.tooShort }
        return frames
    }
}
