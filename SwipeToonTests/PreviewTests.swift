import SwiftUI
import XCTest
@testable import SwipeToon

final class PreviewTests: XCTestCase {
    func testReduceMotionRequiresAnExplicitRequestEachSession() {
        var playback = PreviewPlayback.automatic
        XCTAssertTrue(playback.isPlaying(reduceMotion: false))
        XCTAssertFalse(playback.isPlaying(reduceMotion: true))
        playback.toggle(reduceMotion: true)
        XCTAssertTrue(playback.isPlaying(reduceMotion: true))
        playback.resetRequest()
        XCTAssertFalse(playback.isPlaying(reduceMotion: true))

        playback.toggle(reduceMotion: true)
        playback.toggle(reduceMotion: true)
        XCTAssertFalse(playback.isPlaying(reduceMotion: true))
        playback.resetRequest()
        XCTAssertFalse(playback.isPlaying(reduceMotion: false))
        playback.toggle(reduceMotion: false)
        XCTAssertTrue(playback.isPlaying(reduceMotion: false))
        XCTAssertFalse(playback.isPlaying(reduceMotion: true))
    }

    func testManualStepsWrapInEitherDirection() {
        for count in 4...Reel.limit {
            let first = PreviewPlayback.index(from: count - 1, by: 1, count: count)
            XCTAssertEqual(first, 0)
            XCTAssertEqual(PreviewPlayback.index(from: first, by: -1, count: count), count - 1)
            XCTAssertEqual(PreviewPlayback.index(from: 2, by: -2 - 3 * count, count: count), 0)
            XCTAssertEqual(PreviewPlayback.index(from: 2, by: 1 + 3 * count, count: count), 3)
        }
        XCTAssertEqual(PreviewPlayback.index(from: 0, by: 1, count: 0), 0)
    }

    func testTurnLiftsFromRestBeforeReleasingAndMirrorsOnReverse() {
        func pose(_ progress: Double, forward: Bool = true) -> PrintTurnPose {
            PrintTurnPose(elapsed: progress * PrintTurnPose.duration, forward: forward)
        }
        let start = pose(0), lift = pose(0.2), turn = pose(0.55), edge = pose(0.85)
        XCTAssertEqual(start.tilt, 0)
        XCTAssertEqual(start.roll, 0)
        XCTAssertEqual(start.height, 0)
        XCTAssertEqual(start.opacity, 1)
        XCTAssertGreaterThan(lift.roll, 0)
        XCTAssertGreaterThan(lift.tilt, 0)
        XCTAssertGreaterThan(turn.tilt, lift.tilt)
        XCTAssertGreaterThan(edge.tilt, turn.tilt)
        XCTAssertGreaterThan(turn.height, lift.height)
        XCTAssertEqual(turn.opacity, 1)
        XCTAssertLessThan(edge.opacity, 1)
        XCTAssertGreaterThan(edge.opacity, 0)
        XCTAssertEqual(pose(1).opacity, 0, accuracy: 0.0001)
        XCTAssertEqual(pose(2).tilt, pose(1).tilt)
        XCTAssertEqual(pose(-1).tilt, start.tilt)
        let reverse = pose(0.55, forward: false)
        XCTAssertEqual(reverse.tilt, -turn.tilt)
        XCTAssertEqual(reverse.roll, -turn.roll)
        XCTAssertEqual(reverse.height, turn.height)
    }

    func testSheetAndThumbUseTheSameCropAtDifferentBookSizes() {
        for width in [CGFloat(280), 360, 560] {
            let bounds = CGRect(x: 7, y: 19, width: width, height: width * 0.75)
            let sheet = PrintOutline.sheet.path(in: bounds)
            let thumb = PrintOutline.thumb.path(in: bounds)
            func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
                let scale = bounds.height / 1195
                return CGPoint(x: bounds.midX + (x - 800) * scale, y: bounds.minY + y * scale)
            }
            XCTAssertTrue(sheet.contains(point(980, 380)))
            XCTAssertTrue(sheet.contains(point(1020, 725)))
            XCTAssertFalse(sheet.contains(point(1020, 750)))
            XCTAssertFalse(sheet.contains(point(410, 455)))
            XCTAssertFalse(sheet.contains(point(1360, 525)))
            XCTAssertTrue(thumb.contains(point(1360, 525)))
            XCTAssertFalse(thumb.contains(point(1190, 525)))
        }
    }
}
