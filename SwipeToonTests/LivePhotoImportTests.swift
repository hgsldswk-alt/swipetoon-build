import Photos
import UIKit
import XCTest
@testable import SwipeToon

final class LivePhotoImportTests: XCTestCase {
    private func folder() -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    func testCurrentMotionWinsOverOriginalAndAdjustmentBase() {
        XCTAssertEqual(LivePhotoFrames.videoIndex(in: [.photo, .pairedVideo]), 1)
        XCTAssertEqual(LivePhotoFrames.videoIndex(in: [.pairedVideo, .photo, .fullSizePairedVideo]), 2)
        XCTAssertNil(LivePhotoFrames.videoIndex(in: [.photo, .adjustmentBasePairedVideo, .video]))
        XCTAssertNil(LivePhotoFrames.videoIndex(in: []))
    }

    @MainActor
    func testOneSecondClipProducesTenOrderedFramesAndReopens() async throws {
        let source = try XCTUnwrap(Bundle(for: LivePhotoImportTests.self).url(forResource: "SwipeSample", withExtension: "mov"))
        var copy: URL?
        let frames = try await LivePhotoFrames.extract { url in
            copy = url
            try FileManager.default.copyItem(at: source, to: url)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: try XCTUnwrap(copy).path))
        XCTAssertEqual(frames.count, 10)
        let indices = frames.map { frame -> Int in
            let signature = Loop.signature(frame)
            var index = 0
            for bit in 0..<4 where signature[2 + bit * 4] > 128 { index |= 1 << bit }
            return index
        }
        XCTAssertEqual(indices, [0, 1, 2, 3, 4, 6, 7, 8, 9, 10])
        let root = folder(), reel = Reel(folder: root)
        reel.fps = 6
        reel.coverLast = true
        try await reel.installImport(frames)
        let reopened = Reel.load(from: root)
        XCTAssertEqual(reopened.frames.count, 10)
        XCTAssertTrue(reopened.coverLast)
        XCTAssertEqual(reopened.fps, 6)
        XCTAssertEqual(reopened.pages.count, 11)
    }

    func testPartialWriteAndInvalidClipAlwaysRemoveTemporaryMovie() async throws {
        var urls: [URL] = []
        for failWrite in [true, false] {
            do {
                _ = try await LivePhotoFrames.extract { url in
                    urls.append(url)
                    try Data([0, 1, 2]).write(to: url)
                    if failWrite { throw CocoaError(.fileWriteOutOfSpace) }
                }
                XCTFail("A broken clip must not produce a set")
            } catch {
                if failWrite { XCTAssertEqual((error as? CocoaError)?.code, .fileWriteOutOfSpace) }
            }
        }
        XCTAssertEqual(Set(urls).count, 2)
        XCTAssertTrue(urls.allSatisfy { !FileManager.default.fileExists(atPath: $0.path) })
    }

    func testCancellationDuringProviderWriteCleansUpAfterCompletion() async throws {
        let child = Task { () throws -> URL in
            var pendingURL: URL?
            do {
                _ = try await LivePhotoFrames.extract { url in
                    pendingURL = url
                    withUnsafeCurrentTask { $0?.cancel() }
                    try Data([0, 1]).write(to: url)
                }
                XCTFail("A cancelled write must not proceed to extraction")
            } catch is CancellationError { }
            return try XCTUnwrap(pendingURL)
        }
        let url = try await child.value
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
    }

    @MainActor
    func testBadFrameAndLatePickerResultCannotReplaceEarlierWork() async throws {
        let root = folder(), reel = Reel(folder: root)
        let sample = Demo.sample
        guard sample.count >= 4 else { return XCTFail("No demo assets") }
        reel.replace(with: [sample[0], sample[1]])
        await reel.waitForSave()
        let manifest = root.appendingPathComponent("reel.json")
        let bytes = try Data(contentsOf: manifest)
        let files = try FileManager.default.contentsOfDirectory(atPath: root.path).sorted()
        let version = reel.version
        for stale in [false, true] {
            var checks = 0
            do {
                try await reel.installImport([sample[2], stale ? sample[3] : UIImage()]) {
                    checks += 1
                    return !stale || checks == 1
                }
                XCTFail("Unexpected commit")
            } catch {
                XCTAssertEqual(error is CancellationError, stale)
                if stale { XCTAssertEqual(checks, 2) }
            }
            XCTAssertEqual(reel.version, version)
            XCTAssertTrue(reel.frames.first === sample[0])
            XCTAssertTrue(reel.frames.last === sample[1])
            XCTAssertFalse(reel.saveFailed)
            XCTAssertEqual(try Data(contentsOf: manifest), bytes)
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.path).sorted(), files)
        }
        try await reel.installImport([sample[2], sample[3]])
        XCTAssertTrue(reel.frames.first === sample[2])
        XCTAssertNotEqual(try Data(contentsOf: manifest), bytes)
    }

    @MainActor
    func testUnavailableDestinationPreservesInMemorySet() async throws {
        let blocked = folder()
        try Data([0]).write(to: blocked)
        let sample = Demo.sample
        guard sample.count >= 4 else { return XCTFail("No demo assets") }
        let reel = Reel(frames: [sample[0], sample[1]], folder: blocked)
        do {
            try await reel.installImport([sample[2], sample[3]])
            XCTFail("Unexpected write")
        } catch {
            XCTAssertTrue(reel.frames.first === sample[0])
            XCTAssertEqual(reel.version, 0)
            XCTAssertEqual(try Data(contentsOf: blocked), Data([0]))
        }
    }
}
