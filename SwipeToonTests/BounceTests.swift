import UIKit
import XCTest
@testable import SwipeToon

final class BounceTests: XCTestCase {
    func testFourFramesShowCrouchRiseApexAndTouchdown() {
        let poses = (0..<4).map { Motion.bounce.pose($0, of: 4) }
        XCTAssertEqual(poses[0].dy, 0)
        XCTAssertLessThan(poses[0].sy, 1)
        XCTAssertGreaterThan(poses[0].sx, 1)
        XCTAssertLessThan(poses[1].dy, 0)
        XCTAssertGreaterThan(poses[1].sy, 1)
        XCTAssertLessThan(poses[2].dy, poses[1].dy)
        XCTAssertEqual(poses[2].sy, 1)
        XCTAssertEqual(poses[3].dy, 0)
        XCTAssertLessThan(poses[3].sy, 1)
        XCTAssertGreaterThan(poses[3].sy, poses[0].sy)

        let shadows = poses.map { Motion.contactShadow(for: $0.dy) }
        XCTAssertGreaterThan(shadows[0].width, shadows[1].width)
        XCTAssertGreaterThan(shadows[1].width, shadows[2].width)
        XCTAssertGreaterThan(shadows[0].opacity, shadows[1].opacity)
        XCTAssertGreaterThan(shadows[1].opacity, shadows[2].opacity)
        XCTAssertGreaterThan(shadows[2].opacity, 0)
        XCTAssertEqual(shadows[0].opacity, shadows[3].opacity)
    }

    func testEveryFrameCountHasOneArcAndFitsTheCanvas() {
        for count in 4...Reel.limit {
            let poses = (0..<count).map { Motion.bounce.pose($0, of: count) }
            let peak = count / 2
            XCTAssertEqual(poses[0].dy, 0)
            XCTAssertEqual(poses[count - 1].dy, 0)
            XCTAssertEqual(poses[peak].dy, -0.14, accuracy: 0.0001)
            XCTAssertEqual(poses.filter { $0.dy == poses[peak].dy }.count, 1)
            for (index, pose) in poses.enumerated() {
                XCTAssertLessThanOrEqual(0.66 * pose.sy - pose.dy, 0.86)
                XCTAssertLessThanOrEqual(0.76 * pose.sx, 1)
                guard index > 0 else { continue }
                if index <= peak {
                    XCTAssertLessThanOrEqual(pose.dy, poses[index - 1].dy)
                } else {
                    XCTAssertGreaterThan(pose.dy, poses[index - 1].dy)
                }
            }
        }
    }

    func testRenderedShadowStaysOnTheFloorBehindTheSubject() throws {
        let size = CGSize(width: 256, height: 256)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let white = UIGraphicsImageRenderer(size: size, format: format).image { context in
            UIColor.white.setFill()
            context.fill(CGRect(origin: .zero, size: size))
        }
        let frames = Animator.frames(subject: white, backdrop: .white, motion: .bounce, count: 4)
        guard frames.count == 4 else { return XCTFail("Incomplete bounce") }
        let floor = Int(Animator.canvas.height * 0.86)
        let ground = try frames.map { try brightness($0, row: floor + 3) }
        XCTAssertLessThan(ground[0], ground[1])
        XCTAssertLessThan(ground[1], ground[2])
        XCTAssertLessThan(ground[2], 255)
        XCTAssertEqual(ground[0], ground[3])
        XCTAssertGreaterThanOrEqual(try brightness(frames[0], row: floor - 3), 250)
    }

    private func brightness(_ image: UIImage, row: Int) throws -> UInt8 {
        let source = try XCTUnwrap(image.cgImage)
        let rect = CGRect(x: CGFloat(source.width / 2), y: CGFloat(row), width: 1, height: 1)
        let pixel = try XCTUnwrap(source.cropping(to: rect))
        var value: UInt8 = 0
        try withUnsafeMutableBytes(of: &value) { bytes in
            let context = try XCTUnwrap(CGContext(data: bytes.baseAddress, width: 1, height: 1,
                                                   bitsPerComponent: 8, bytesPerRow: 1,
                                                   space: CGColorSpaceCreateDeviceGray(),
                                                   bitmapInfo: CGImageAlphaInfo.none.rawValue))
            context.draw(pixel, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        }
        return value
    }
}
