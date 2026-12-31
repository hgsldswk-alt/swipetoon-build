import ImageIO
import Photos
import UIKit
import UniformTypeIdentifiers

enum Export {
    enum SaveResult: Sendable {
        case saved, denied, encodingFailed
        case writeFailed(saved: Int, total: Int)
    }

    private static let album = Album()

    static func save(_ pages: [UIImage]) async -> SaveResult {
        await album.save(pages)
    }

    private actor Album {
        private var tail: Task<SaveResult, Never>?
        private var lastEnd: ContinuousClock.Instant?

        func save(_ pages: [UIImage]) async -> SaveResult {
            let previous = tail
            let batch = Task {
                _ = await previous?.value
                return await write(pages)
            }
            tail = batch
            return await batch.value
        }

        private func write(_ pages: [UIImage]) async -> SaveResult {
            let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
            guard status == .authorized || status == .limited else { return .denied }
            guard !pages.isEmpty else { return .encodingFailed }
            var encoded: [Data] = []
            for page in pages {
                let jpeg = autoreleasepool { page.jpegData(compressionQuality: 0.93) }
                guard let jpeg, !jpeg.isEmpty else { return .encodingFailed }
                encoded.append(jpeg)
            }

            var saved = 0
            do {
                let clock = ContinuousClock()
                if let lastEnd {
                    let earliest = lastEnd.advanced(by: .milliseconds(10 * encoded.count))
                    try await clock.sleep(until: earliest, tolerance: nil)
                }
                let now = Date()
                lastEnd = clock.now
                for (number, data) in encoded.enumerated() {
                    let date = now.addingTimeInterval(-Double(encoded.count - 1 - number) * 0.01)
                    try await PHPhotoLibrary.shared().performChanges {
                        let request = PHAssetCreationRequest.forAsset()
                        request.addResource(with: .photo, data: data, options: nil)
                        request.creationDate = date
                    }
                    saved += 1
                }
                return .saved
            } catch {
                let access = PHPhotoLibrary.authorizationStatus(for: .addOnly)
                if saved == 0 && (access == .denied || access == .restricted) { return .denied }
                return .writeFailed(saved: saved, total: encoded.count)
            }
        }
    }

    static func renderGIF(_ frames: [UIImage], fps: Double,
                          folder: URL = FileManager.default.temporaryDirectory) async -> URL? {
        await withTaskGroup(of: URL?.self) { group in
            group.addTask(priority: .utility) { gif(frames, fps: fps, folder: folder) }
            return await group.next() ?? nil
        }
    }

    static func gifDelay(frame: Int, fps: Double) -> Double {
        let rate = min(100, max(1, fps))
        let start = Double(frame) * 100
        let ticks = ((start + 100) / rate).rounded() - (start / rate).rounded()
        return max(1, ticks) / 100
    }

    static func gif(_ frames: [UIImage], fps: Double,
                    folder: URL = FileManager.default.temporaryDirectory) -> URL? {
        guard frames.count > 1, fps.isFinite, fps > 0, !Task.isCancelled else { return nil }
        let url = folder.appendingPathComponent("swipetoon-\(UUID().uuidString).gif")
        guard let file = CGImageDestinationCreateWithURL(url as CFURL, UTType.gif.identifier as CFString, frames.count, nil)
        else { return nil }
        var complete = false
        defer {
            if !complete {
                _ = CGImageDestinationFinalize(file)
                try? FileManager.default.removeItem(at: url)
            }
        }
        let loop = [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]] as CFDictionary
        CGImageDestinationSetProperties(file, loop)
        for (index, frame) in frames.enumerated() {
            guard !Task.isCancelled else { return nil }
            let added = autoreleasepool {
                guard let picture = frame.upright(side: 640)?.cgImage else { return false }
                let seconds = gifDelay(frame: index, fps: fps)
                let delay = [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: seconds]] as CFDictionary
                CGImageDestinationAddImage(file, picture, delay)
                return true
            }
            guard added else { return nil }
        }
        guard !Task.isCancelled, CGImageDestinationFinalize(file), !Task.isCancelled else { return nil }
        complete = true
        return url
    }
}
