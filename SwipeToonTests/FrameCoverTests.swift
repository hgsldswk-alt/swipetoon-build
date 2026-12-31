import UIKit
import XCTest
@testable import SwipeToon

final class FrameCoverTests: XCTestCase {
    private func shot(_ width: CGFloat) -> UIImage {
        let size = CGSize(width: width, height: 16)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: size, format: format).image { context in
            UIColor.black.setFill()
            context.fill(CGRect(origin: .zero, size: size))
        }
    }

    @MainActor
    private func savedReel(_ frames: [UIImage]) async throws -> (Reel, URL) {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        addTeardownBlock { try FileManager.default.removeItem(at: folder) }
        let reel = Reel(frames: frames, folder: folder)
        reel.coverLast = true
        await reel.waitForSave()
        XCTAssertFalse(reel.saveFailed)
        return (reel, folder)
    }

    @MainActor
    private func reopen(_ reel: Reel, from folder: URL) async -> Reel {
        await reel.waitForSave()
        XCTAssertFalse(reel.saveFailed)
        let loaded = Reel.load(from: folder)
        XCTAssertFalse(loaded.readFailed)
        XCTAssertEqual(loaded.coverLast, reel.coverLast)
        XCTAssertEqual(loaded.frames.count, reel.frames.count)
        return loaded
    }

    @MainActor
    func testMovingTheLastShotPromotesItsNeighbourToCoverAfterReload() async throws {
        let b = shot(24), c = shot(32)
        let (reel, folder) = try await savedReel([shot(16), b, c])
        XCTAssertTrue(reel.pages.first === c)
        reel.move(2, by: -1)
        XCTAssertTrue(reel.pages.first === b)

        let loaded = await reopen(reel, from: folder)
        XCTAssertEqual(loaded.pages.first?.size, b.size)
        XCTAssertTrue(loaded.pages.first === loaded.frames.last)
    }

    @MainActor
    func testDeletingCoverFromFullPostRestoresTheNewCoverAtBothEnds() async throws {
        let frames = (0..<Reel.limit).map { shot(CGFloat(16 + $0)) }
        let (reel, folder) = try await savedReel(frames)
        let successor = frames[Reel.limit - 2]
        reel.remove(Reel.limit - 1)
        XCTAssertTrue(reel.pages.first === successor)

        let loaded = await reopen(reel, from: folder)
        XCTAssertEqual(loaded.frames.count, Reel.limit - 1)
        XCTAssertEqual(loaded.pages.count, Reel.limit)
        let cover = try XCTUnwrap(loaded.pages.first)
        XCTAssertEqual(cover.size, successor.size)
        XCTAssertTrue(cover === loaded.frames.last)
        XCTAssertTrue(cover === loaded.pages.last)
        XCTAssertEqual(loaded.frames.filter { $0 === cover }.count, 1)
    }

    @MainActor
    func testRemovingDuplicateCoverAfterReloadKeepsTheEarlierCopy() async throws {
        let b = shot(24), c = shot(32)
        let (reel, folder) = try await savedReel([shot(16), b, c])
        reel.duplicate(1)
        reel.move(2, by: 1)
        let loaded = await reopen(reel, from: folder)
        let cover = try XCTUnwrap(loaded.pages.first)
        XCTAssertEqual(cover.size, b.size)
        XCTAssertEqual(loaded.frames.filter { $0 === cover }.count, 2)

        let index = Reel.frame(forPage: 0, count: loaded.frames.count, coverLast: loaded.coverLast)
        XCTAssertEqual(index, 3)
        loaded.remove(index)
        XCTAssertEqual(loaded.frames.map(\.size.width), [16, 24, 32])
        let edited = await reopen(loaded, from: folder)
        XCTAssertEqual(edited.pages.first?.size, c.size)
        XCTAssertEqual(edited.frames.map(\.size.width), [16, 24, 32])
        XCTAssertEqual(edited.frames.filter { $0.size == b.size }.count, 1)
    }

    @MainActor
    func testTurningOffCoverInTheSameEditBatchAsAMovePersistsBothChanges() async throws {
        let b = shot(24)
        let (reel, folder) = try await savedReel([shot(16), b, shot(32)])
        let loaded = await reopen(reel, from: folder)
        XCTAssertTrue(loaded.coverLast)
        loaded.move(1, by: -1)
        loaded.coverLast = false

        let edited = await reopen(loaded, from: folder)
        XCTAssertFalse(edited.coverLast)
        XCTAssertEqual(edited.pages.count, 3)
        XCTAssertEqual(edited.pages.first?.size, b.size)
        XCTAssertTrue(edited.pages.first === edited.frames.first)
    }
}
