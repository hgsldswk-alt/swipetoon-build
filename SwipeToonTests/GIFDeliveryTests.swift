import ImageIO
import UIKit
import UniformTypeIdentifiers
import XCTest
@testable import SwipeToon

final class GIFDeliveryTests: XCTestCase {
    private let black = [0, 0, 0], white = [255, 255, 255]
    private let red = [255, 0, 0], green = [0, 255, 0], blue = [0, 0, 255]

    private func card(_ color: UIColor, size: CGSize = CGSize(width: 96, height: 64)) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(size: size, format: format).image { context in
            color.setFill()
            context.fill(CGRect(origin: .zero, size: size))
            let corner = CGRect(x: 0, y: 0, width: size.width / 2, height: size.height / 2)
            UIColor.black.setFill()
            context.fill(corner)
            UIColor.white.setFill()
            context.fill(corner.offsetBy(dx: 0, dy: corner.height))
        }
    }

    private func tracked(_ url: URL?) -> URL? {
        if let url {
            addTeardownBlock { try FileManager.default.removeItem(at: url) }
        }
        return url
    }

    private func scratch() throws -> URL {
        let files = FileManager.default
        let folder = files.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try files.createDirectory(at: folder, withIntermediateDirectories: false)
        addTeardownBlock { try FileManager.default.removeItem(at: folder) }
        return folder
    }

    private func openGIF(_ output: URL?) throws -> CGImageSource {
        let url = try XCTUnwrap(tracked(output))
        let source = try XCTUnwrap(CGImageSourceCreateWithURL(url as CFURL, nil))
        XCTAssertEqual(try XCTUnwrap(CGImageSourceGetType(source)) as String, UTType.gif.identifier)
        return source
    }

    private func checkFrame(_ source: CGImageSource, _ index: Int, width: Int, height: Int,
                            quadrants: [[Int]]) throws {
        let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, index, nil), "Frame \(index)")
        XCTAssertEqual(image.width, width, "Frame \(index)")
        XCTAssertEqual(image.height, height, "Frame \(index)")

        let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let info = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
        for (corner, expected) in quadrants.enumerated() {
            let x = image.width * (corner.isMultiple(of: 2) ? 1 : 3) / 4
            let y = image.height * (corner < 2 ? 1 : 3) / 4
            let rect = CGRect(x: CGFloat(x), y: CGFloat(y), width: 1, height: 1)
            let pixel = try XCTUnwrap(image.cropping(to: rect))
            var rgba = [UInt8](repeating: 0, count: 4)
            try rgba.withUnsafeMutableBytes { bytes in
                let context = try XCTUnwrap(CGContext(data: bytes.baseAddress, width: 1, height: 1,
                    bitsPerComponent: 8, bytesPerRow: 4, space: space, bitmapInfo: info))
                context.draw(pixel, in: CGRect(x: 0, y: 0, width: 1, height: 1))
            }
            for (channel, value) in (expected + [255]).enumerated() {
                XCTAssertLessThanOrEqual(abs(Int(rgba[channel]) - value), 32,
                                         "Frame \(index), quadrant \(corner), RGBA \(rgba)")
            }
        }
    }

    func testGIFKeepsOrderMirrorAndSmallPixelSize() throws {
        let first = card(.blue)
        let mirrored = UIImage(cgImage: try XCTUnwrap(card(.red).cgImage), scale: 1, orientation: .upMirrored)
        let source = try openGIF(Export.gif([first, mirrored, card(.green), first], fps: 8))
        try checkFrame(source, 0, width: 96, height: 64, quadrants: [black, blue, white, blue])
        try checkFrame(source, 1, width: 96, height: 64, quadrants: [red, black, red, white])
        try checkFrame(source, 2, width: 96, height: 64, quadrants: [black, green, white, green])
        try checkFrame(source, 3, width: 96, height: 64, quadrants: [black, blue, white, blue])
    }

    func testRenderGIFRotatesBothWaysAndFitsLongEdge() async throws {
        let raw = try XCTUnwrap(card(.green, size: CGSize(width: 960, height: 540)).cgImage)
        let right = UIImage(cgImage: raw, scale: 1, orientation: .right)
        let left = UIImage(cgImage: raw, scale: 1, orientation: .left)
        let output = await Export.renderGIF([right, left], fps: 8)
        let source = try openGIF(output)
        try checkFrame(source, 0, width: 360, height: 640, quadrants: [white, black, green, green])
        try checkFrame(source, 1, width: 360, height: 640, quadrants: [green, green, black, white])
    }

    private func gifProperties(_ properties: CFDictionary?) throws -> [String: Any] {
        let root = try XCTUnwrap(properties as? [String: Any])
        return try XCTUnwrap(root[kCGImagePropertyGIFDictionary as String] as? [String: Any])
    }

    private func checkTiming(_ source: CGImageSource, fps: Double, inputCount: Int, path: String) throws {
        let label = "\(path) at \(fps) fps"
        let global = try gifProperties(CGImageSourceCopyProperties(source, nil))
        let loop = try XCTUnwrap(global[kCGImagePropertyGIFLoopCount as String] as? NSNumber, label)
        XCTAssertEqual(loop.intValue, 0, label)
        XCTAssertEqual(CGImageSourceGetCount(source), inputCount, label)

        var duration = 0.0
        for index in 0..<CGImageSourceGetCount(source) {
            let frame = try gifProperties(CGImageSourceCopyPropertiesAtIndex(source, index, nil))
            let raw = frame[kCGImagePropertyGIFUnclampedDelayTime as String]
                ?? frame[kCGImagePropertyGIFDelayTime as String]
            let seconds = try XCTUnwrap(raw as? NSNumber, "\(label), frame \(index)").doubleValue
            XCTAssertEqual(seconds, 1 / fps, accuracy: 0.01, "\(label), frame \(index)")
            duration += seconds
            XCTAssertEqual(duration, Double(index + 1) / fps, accuracy: 0.0050001,
                           "\(label), time through frame \(index)")
        }
        XCTAssertEqual(duration, Double(inputCount) / fps, accuracy: 0.0050001, "One cycle of \(label)")
    }

    func testFrameDelaysCycleDurationAndInfiniteLoopAtNormalRates() async throws {
        let colors = [card(.red), card(.blue), card(.green)]
        let frames = (0..<18).map { colors[$0 % colors.count] }
        for fps in [3.0, 7.5, 8.0, 15.0] {
            let source = try openGIF(Export.gif(frames, fps: fps))
            try checkTiming(source, fps: fps, inputCount: frames.count, path: "gif")
            let rendered = await Export.renderGIF(frames, fps: fps)
            try checkTiming(openGIF(rendered), fps: fps, inputCount: frames.count, path: "renderGIF")
        }
    }

    func testEveryEditorSpeedStaysWithinHalfATickAtEveryPage() {
        for speed in 3...15 {
            let fps = Double(speed)
            var duration = 0.0
            for i in 0..<Reel.limit {
                let seconds = Export.gifDelay(frame: i, fps: fps)
                XCTAssertEqual(seconds * 100, (seconds * 100).rounded(), accuracy: 1e-8)
                XCTAssertGreaterThan(seconds, 0)
                duration += seconds
                XCTAssertEqual(duration, Double(i + 1) / fps, accuracy: 0.0050001)
            }
        }
        XCTAssertEqual(Export.gifDelay(frame: 0, fps: .leastNonzeroMagnitude), 1)
        XCTAssertEqual(Export.gifDelay(frame: 0, fps: .greatestFiniteMagnitude), 0.01)
    }

    func testRejectsShortInputAndNonpositiveOrNonfiniteRates() throws {
        let frames = [card(.red), card(.blue)]
        let folder = try scratch()
        XCTAssertNil(Export.gif([], fps: 8, folder: folder))
        XCTAssertNil(Export.gif([frames[0]], fps: 8, folder: folder))
        for fps in [0.0, -1.0, Double.nan, Double.infinity, -Double.infinity] {
            XCTAssertNil(Export.gif(frames, fps: fps, folder: folder), "Unexpected output at \(fps) fps")
        }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), [])
    }

    func testInvalidMiddleFrameLeavesNoPartialGIFAndPreservesPriorExport() throws {
        let first = card(.red), last = card(.green)
        let folder = try scratch()
        let prior = try XCTUnwrap(Export.gif([first, last], fps: 8, folder: folder))
        let data = try Data(contentsOf: prior)
        XCTAssertNil(Export.gif([first, UIImage(), last], fps: 8, folder: folder))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), [prior.lastPathComponent])
        XCTAssertEqual(try Data(contentsOf: prior), data)
    }

    func testPreCancelledRenderProducesNoTemporaryGIF() async throws {
        let frames = [card(.green), card(.blue)]
        let folder = try scratch()
        let child = Task { () -> URL? in
            withUnsafeCurrentTask { $0?.cancel() }
            XCTAssertTrue(Task.isCancelled)
            return await Export.renderGIF(frames, fps: 8, folder: folder)
        }
        let result = await child.value
        XCTAssertNil(result)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), [])

        let retry = await Export.renderGIF(frames, fps: 8)
        let source = try openGIF(retry)
        try checkFrame(source, 0, width: 96, height: 64, quadrants: [black, green, white, green])
        try checkFrame(source, 1, width: 96, height: 64, quadrants: [black, blue, white, blue])
    }
}
