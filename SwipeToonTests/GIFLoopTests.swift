import ImageIO
import UIKit
import XCTest
@testable import SwipeToon

final class GIFLoopTests: XCTestCase {
    func testEditingOnTheReturnLegKeepsTheVisibleOccurrence() {
        let visible = GIFLoop.sequence([0, 1, 2, 3], roundTrip: true)[4]
        let edits: [(FrameEdit, [String], Int)] = [
            (.duplicate(3), ["A", "B", "C", "D", "D"], 2),
            (.duplicate(0), ["A", "A", "B", "C", "D"], 3),
            (.move(3, by: -1), ["A", "B", "D", "C"], 3),
            (.move(2, by: -1), ["A", "C", "B", "D"], 1),
            (.remove(0), ["B", "C", "D"], 1)
        ]
        for (edit, frames, expected) in edits {
            let kept = edit.selection(afterEditing: visible, newCount: frames.count)
            XCTAssertEqual(kept, expected)
            for cover in [false, true] {
                let page = Reel.page(forFrame: kept, count: frames.count, coverLast: cover)
                XCTAssertEqual(Reel.pages(frames, coverLast: cover)[page], "C")
            }
        }
        XCTAssertEqual(FrameEdit.remove(2).selection(afterEditing: 2, newCount: 3), 2)
        XCTAssertEqual(FrameEdit.remove(3).selection(afterEditing: 3, newCount: 3), 2)
    }

    func testShortClipsAndIntentionalHolds() {
        for n in 0...2 {
            let input = Array(0..<n)
            XCTAssertEqual(GIFLoop.sequence(input, roundTrip: true), input)
        }
        let held = [0, 1, 1, 2]
        XCTAssertEqual(GIFLoop.sequence(held, roundTrip: false), held)
        XCTAssertEqual(GIFLoop.sequence(held, roundTrip: true), [0, 1, 1, 2, 1, 1])
    }

    func testEveryPreviewPositionCanReturnToTheSameShotWithEitherCover() {
        for n in 3...Reel.limit {
            let frames = Array(0..<n)
            let order = GIFLoop.sequence(frames, roundTrip: true)
            XCTAssertEqual(order.count, 2 * n - 2)
            XCTAssertEqual(order.first, 0)
            XCTAssertEqual(order[n - 1], n - 1)
            for (a, b) in zip(order, Array(order.dropFirst()) + [0]) { XCTAssertEqual(abs(a - b), 1) }
            for last in [false, true] {
                let pages = Reel.pages(frames, coverLast: last)
                for frame in order {
                    let page = Reel.page(forFrame: frame, count: n, coverLast: last)
                    XCTAssertEqual(pages[page], frame)
                }
            }
        }
    }

    private func encode(_ colors: [UIColor]) throws -> CGImageSource {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        addTeardownBlock { try FileManager.default.removeItem(at: folder) }
        let size = CGSize(width: 16, height: 12)
        let renderer = UIGraphicsImageRenderer(size: size)
        let frames = colors.map { color in
            renderer.image { context in
                color.setFill()
                context.fill(CGRect(origin: .zero, size: size))
            }
        }
        let url = try XCTUnwrap(Export.gif(GIFLoop.sequence(frames, roundTrip: true), fps: 8, folder: folder))
        return try XCTUnwrap(CGImageSourceCreateWithURL(url as CFURL, nil))
    }

    func testRenderedGIFTurnsAroundWithoutRepeatingEndpoints() throws {
        let gif = try encode([.red, .green, .blue, .white])
        let expected = [[255,0,0], [0,255,0], [0,0,255], [255,255,255], [0,0,255], [0,255,0]]
        XCTAssertEqual(CGImageSourceGetCount(gif), expected.count)
        for (index, pixel) in expected.enumerated() {
            let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(gif, index, nil))
            var rgba = [UInt8](repeating: 0, count: 4)
            try rgba.withUnsafeMutableBytes { buffer in
                let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
                let info = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
                let context = try XCTUnwrap(CGContext(data: buffer.baseAddress, width: 1, height: 1,
                    bitsPerComponent: 8, bytesPerRow: 4, space: space, bitmapInfo: info))
                context.draw(image, in: CGRect(x: 0, y: 0, width: 1, height: 1))
            }
            for channel in 0..<3 { XCTAssertLessThan(abs(Int(rgba[channel]) - pixel[channel]), 12) }
        }
    }

    func testFullRollReturnsAllTheWayAtTheSelectedRate() throws {
        let gif = try encode((0..<18).map { UIColor(white: CGFloat($0) / 17, alpha: 1) })
        XCTAssertEqual(CGImageSourceGetCount(gif), 34)
        var elapsed = 0.0
        for index in 0..<34 {
            let meta = try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(gif, index, nil) as? [String: Any])
            let fields = try XCTUnwrap(meta[kCGImagePropertyGIFDictionary as String] as? [String: Any])
            let delay = fields[kCGImagePropertyGIFUnclampedDelayTime as String] ?? fields[kCGImagePropertyGIFDelayTime as String]
            elapsed += try XCTUnwrap(delay as? NSNumber).doubleValue
            XCTAssertEqual(elapsed, Double(index + 1) / 8, accuracy: 0.00501)
        }
        XCTAssertEqual(elapsed, 4.25, accuracy: 0.0001)
    }
}
