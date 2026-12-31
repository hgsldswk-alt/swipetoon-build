import ImageIO
import UIKit
import XCTest
@testable import SwipeToon

final class SwipeToonTests: XCTestCase {
    private func picture(_ grey: CGFloat) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: CGSize(width: 90, height: 120), format: format).image { context in
            UIColor(white: grey, alpha: 1).setFill()
            context.fill(CGRect(x: 0, y: 0, width: 90, height: 120))
        }
    }

    func testCoverGoesFirstAndThePostStaysWithinTheLimit() {
        XCTAssertEqual(Reel.pages([1, 2, 3], coverLast: false), [1, 2, 3])
        XCTAssertEqual(Reel.pages([1, 2, 3], coverLast: true), [3, 1, 2, 3])
        XCTAssertEqual(Reel.pages(Array(0..<30), coverLast: false).count, Reel.limit)
        XCTAssertEqual(Reel.pages(Array(0..<18), coverLast: true).count, Reel.limit)
    }

    func testThumbnailMapsToItsActualPageEvenWithEighteenFramesAndACover() {
        for count in 1...Reel.limit {
            let frames = Array(0..<count)
            for cover in [true, false] {
                let pages = Reel.pages(frames, coverLast: cover)
                for frame in frames {
                    let page = Reel.page(forFrame: frame, count: count, coverLast: cover)
                    guard pages.indices.contains(page) else {
                        XCTFail("Frame \(frame) mapped outside \(pages)")
                        continue
                    }
                    XCTAssertEqual(pages[page], frame)
                    XCTAssertEqual(Reel.frame(forPage: page, count: count, coverLast: cover), frame)
                }
                for (page, frame) in pages.enumerated() {
                    XCTAssertEqual(Reel.frame(forPage: page, count: count, coverLast: cover), frame)
                }
            }
        }
        XCTAssertEqual(Reel.page(forFrame: 17, count: 18, coverLast: true), 0)
        let last = Reel.frame(forPage: 3, count: 3, coverLast: true)
        XCTAssertEqual(Reel.page(forFrame: last, count: 3, coverLast: false), 2)
    }

    func testBestLoopAndEvenSpread() {
        let signatures = (0..<20).map { [UInt8](repeating: UInt8($0 % 5 * 40), count: 4) }
        let range = Loop.best(signatures)
        XCTAssertEqual(signatures[range.lowerBound], signatures[range.upperBound])
        XCTAssertEqual(range.count, 16)
        XCTAssertEqual(Loop.spread(Array(0..<12), count: 4), [0, 3, 6, 9])
    }

    func testMotionAfterAStillOpeningBeatsTheStillTitle() {
        let title = Array(repeating: [UInt8(0)], count: 36)
        let motion: [[UInt8]] = (0..<24).map { step in [UInt8((step % 6 + 1) * 30)] }
        let clip = title + motion
        let range = Loop.best(clip)
        XCTAssertGreaterThanOrEqual(range.lowerBound, title.count)
        XCTAssertTrue((12...36).contains(range.count))
        XCTAssertEqual(clip[range.lowerBound], clip[range.upperBound])
        XCTAssertEqual(Loop.best(title + title), 0...35)

        let subtle = title + (5...28).map { [UInt8($0)] }
        let selected = Loop.selectedIndices(subtle, count: 10)
        XCTAssertEqual(selected.count, 10)
        XCTAssertEqual(selected, Set(selected).sorted())
        XCTAssertGreaterThan(Set(selected.map { subtle[$0] }).count, 1)
    }

    func testShakeAlwaysMovesInBothDirections() {
        for count in 4...18 {
            let dx = (0..<count).map { Motion.shake.pose($0, of: count).dx * Animator.canvas.width }
            XCTAssertGreaterThan(dx.max() ?? 0, 1, "\(count) frames")
            XCTAssertLessThan(dx.min() ?? 0, -1, "\(count) frames")
        }
    }

    @MainActor func testReelIsKeptBetweenLaunches() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let reel = Reel(folder: folder)
        reel.replace(with: [picture(0.2), picture(0.5), picture(0.8)])
        await reel.waitForSave()
        let url = folder.appendingPathComponent("reel.json")
        let ids = try JSONDecoder().decode(ReelManifest.self, from: Data(contentsOf: url)).order
        guard ids.count == 3 else { return XCTFail("Incomplete initial order") }
        let files = ids.map { folder.appendingPathComponent($0.uuidString + ".jpg") }
        let bytes = try files.map { try Data(contentsOf: $0) }
        reel.move(2, by: -1)
        reel.move(1, by: -1)
        reel.duplicate(0)
        reel.remove(3)
        await reel.waitForSave()
        reel.coverLast = true
        await reel.waitForSave()
        XCTAssertTrue(Reel.load(from: folder).coverLast)
        reel.fps = 4
        await reel.waitForSave()
        XCTAssertFalse(reel.saveFailed)
        let manifest = try JSONDecoder().decode(ReelManifest.self, from: Data(contentsOf: url))
        XCTAssertEqual(manifest.order, [ids[2], ids[2], ids[0]])
        XCTAssertEqual(manifest.coverLast, true)
        XCTAssertEqual(manifest.fps, 4)
        XCTAssertEqual(try files.map { try Data(contentsOf: $0) }, bytes)
        let loaded = Reel.load(from: folder)
        guard loaded.frames.count == 3 else { return XCTFail("Incomplete restored set") }
        XCTAssertTrue(loaded.frames[0] === loaded.frames[1])
        XCTAssertGreaterThan(Loop.signature(loaded.frames[0])[0], Loop.signature(loaded.frames[2])[0])
        XCTAssertTrue(loaded.coverLast)
        XCTAssertEqual(loaded.fps, 4)
        XCTAssertEqual(loaded.pages.count, 4)

        loaded.replace(with: [picture(0.1), picture(0.9)])
        await loaded.waitForSave()
        XCTAssertTrue(files.allSatisfy { !FileManager.default.fileExists(atPath: $0.path) })
        XCTAssertEqual(Reel.load(from: folder).frames.count, 2)
    }

    @MainActor func testFailedReplacementPreservesTheLastCompleteSet() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let reel = Reel(folder: folder)
        reel.replace(with: [picture(0.2), picture(0.5)])
        await reel.waitForSave()
        let url = folder.appendingPathComponent("reel.json")
        let before = try Data(contentsOf: url)
        let names = try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted()
        reel.replace(with: [picture(0.7), UIImage()])
        await reel.waitForSave()
        XCTAssertTrue(reel.saveFailed)
        XCTAssertEqual(try Data(contentsOf: url), before)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted(), names)
        let restored = Reel.load(from: folder)
        XCTAssertEqual(restored.frames.count, 2)
        restored.remove(0)
        restored.remove(0)
        await restored.waitForSave()
        XCTAssertEqual(Reel.load(from: folder).frames.count, 1)
    }

    @MainActor func testSaveRetryAndMissingImageNeverLoadAPartialSet() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        try Data([0]).write(to: folder)
        let reel = Reel(folder: folder)
        reel.replace(with: [picture(0.2), picture(0.5)])
        await reel.waitForSave()
        XCTAssertTrue(reel.saveFailed)
        try FileManager.default.removeItem(at: folder)
        reel.retrySave()
        await reel.waitForSave()
        XCTAssertFalse(reel.saveFailed)
        let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
        try FileManager.default.removeItem(at: XCTUnwrap(files.first { $0.pathExtension == "jpg" }))
        let restored = Reel.load(from: folder)
        XCTAssertTrue(restored.readFailed)
        XCTAssertTrue(restored.frames.isEmpty)
    }

    func testEveryMovementGivesTheWantedPictures() {
        for motion in Motion.allCases {
            let frames = Animator.frames(subject: picture(0.3), backdrop: .white, motion: motion, count: 6)
            XCTAssertEqual(frames.count, 6)
            XCTAssertEqual(frames.first?.size, Animator.canvas)
        }
    }

    func testGIFHoldsEveryPicture() throws {
        let url = try XCTUnwrap(Export.gif([picture(0.1), picture(0.9), picture(0.5)], fps: 8))
        defer { try? FileManager.default.removeItem(at: url) }
        let other = try XCTUnwrap(Export.gif([picture(0.1), picture(0.9)], fps: 4))
        defer { try? FileManager.default.removeItem(at: other) }
        XCTAssertNotEqual(url, other)
        let source = try XCTUnwrap(CGImageSourceCreateWithURL(url as CFURL, nil))
        XCTAssertEqual(CGImageSourceGetCount(source), 3)
    }

    func testTransparentAndThinPhotosUseWhiteAndNonzeroPixels() throws {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = false
        let thin = UIGraphicsImageRenderer(size: CGSize(width: 1, height: 4000), format: format).image { _ in }
        XCTAssertEqual(thin.upright(side: 1440)?.size, CGSize(width: 1, height: 1440))
        let post = try XCTUnwrap(thin.postFrame(canvas: nil))
        XCTAssertEqual(post.upright(side: 640)?.size, CGSize(width: 1, height: 640))
        let source = try XCTUnwrap(post.cgImage)
        var pixels = [UInt8](repeating: 0, count: source.width * source.height)
        pixels.withUnsafeMutableBytes { bytes in
            let context = CGContext(data: bytes.baseAddress, width: source.width, height: source.height, bitsPerComponent: 8,
                                    bytesPerRow: source.width, space: CGColorSpaceCreateDeviceGray(),
                                    bitmapInfo: CGImageAlphaInfo.none.rawValue)
            context?.draw(source, in: CGRect(x: 0, y: 0, width: source.width, height: source.height))
        }
        XCTAssertTrue(pixels.allSatisfy { $0 >= 250 })
        XCTAssertNil(UIImage().upright(side: 640))
        XCTAssertNil(UIImage.thumbnail(data: Data()))
    }

    func testDrawingRendersAPostSizedPicture() {
        XCTAssertEqual(SheetArt.render(Demo.sheets[0]).size, CGSize(width: 1080, height: 1440))
    }

    func testDraftComesBackAfterLeaving() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".json")
        defer { try? FileManager.default.removeItem(at: url) }
        XCTAssertNil(try Draft.load(from: url))
        try Draft.save(Demo.sheets, to: url)
        XCTAssertEqual(try Draft.load(from: url), Demo.sheets)
        for invalid in ["[]", "{"] {
            let bytes = Data(invalid.utf8)
            try bytes.write(to: url)
            XCTAssertThrowsError(try Draft.load(from: url))
            XCTAssertEqual(try Data(contentsOf: url), bytes)
        }
    }

    func testExampleAnimationIsBundled() {
        XCTAssertEqual(Demo.sample.count, 12)
    }

    func testFlipDragLocksItsAxisAndCountsOnlyNewSteps() {
        var horizontal = FlipDrag()
        XCTAssertEqual(horizontal.steps(for: CGSize(width: 1, height: -4), stride: 24), 0)
        XCTAssertEqual(horizontal.steps(for: CGSize(width: -26, height: -7), stride: 24), 1)
        XCTAssertEqual(horizontal.steps(for: CGSize(width: -26, height: 80), stride: 24), 0)
        XCTAssertEqual(horizontal.steps(for: CGSize(width: -73, height: 80), stride: 24), 2)
        XCTAssertEqual(horizontal.steps(for: CGSize(width: -47, height: 80), stride: 24), -1)

        var vertical = FlipDrag()
        XCTAssertEqual(vertical.steps(for: CGSize(width: -3, height: 48), stride: 24), -2)
        XCTAssertEqual(vertical.steps(for: CGSize(width: 60, height: -24), stride: 24), 3)
    }

    func testHomeArtworkLoadsFromAppBundle() {
        let frames = (0..<12).map { "sample\($0)" }
        let artwork = (0..<12).map { "flip_\($0)" } + ["tile_video", "tile_draw", "tile_single", "tile_photos"]
        for name in frames + artwork {
            guard let image = UIImage(named: name, in: .main, compatibleWith: nil)?.cgImage else {
                XCTFail("Missing or unreadable image in app bundle: \(name)")
                continue
            }
            if frames.contains(name) {
                XCTAssertEqual(image.width, 1200, name)
                XCTAssertEqual(image.height, 800, name)
            }
        }
    }
}
