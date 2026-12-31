import AVFoundation
import UIKit

enum VideoFrames {
    static func extract(url: URL, count: Int, sampleRate: CMTimeScale = 6) async throws -> [UIImage] {
        guard (1...30).contains(sampleRate) else { return [] }
        let asset = AVURLAsset(url: url)
        let seconds = try await asset.load(.duration).seconds
        guard seconds.isFinite, seconds > 0, count > 0 else { return [] }

        let preview = generator(for: asset, side: 128)
        let samples = Int(ceil(min(seconds, 30) * Double(sampleRate)))
        var times: [CMTime] = []
        var signatures: [[UInt8]] = []
        for number in 0..<samples {
            try Task.checkCancellation()
            let time = CMTime(value: Int64(number), timescale: sampleRate)
            guard let sample = try? await preview.image(at: time) else { continue }
            guard sample.actualTime.isNumeric else { continue }
            if let previous = times.last, CMTimeCompare(sample.actualTime, previous) <= 0 { continue }
            times.append(sample.actualTime)
            signatures.append(autoreleasepool { Loop.signature(UIImage(cgImage: sample.image)) })
        }

        try Task.checkCancellation()
        guard times.count > 1 else { return [] }
        let selected = Loop.selectedIndices(signatures, count: count)
        let output = generator(for: asset, side: 1440)
        output.requestedTimeToleranceBefore = .zero
        output.requestedTimeToleranceAfter = .zero
        var images: [UIImage] = []
        for index in selected {
            try Task.checkCancellation()
            let picture = try await output.image(at: times[index]).image
            images.append(UIImage(cgImage: picture))
        }
        try Task.checkCancellation()
        return images
    }

    private static func generator(for asset: AVAsset, side: CGFloat) -> AVAssetImageGenerator {
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: side, height: side)
        generator.requestedTimeToleranceBefore = CMTime(value: 1, timescale: 30)
        generator.requestedTimeToleranceAfter = CMTime(value: 1, timescale: 30)
        return generator
    }
}

enum Loop {
    static func signature(_ image: UIImage) -> [UInt8] {
        let side = 16
        var pixels = [UInt8](repeating: 0, count: side * side)
        guard let picture = image.cgImage else { return pixels }
        pixels.withUnsafeMutableBytes { bytes in
            let context = CGContext(data: bytes.baseAddress, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side,
                                    space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)
            context?.draw(picture, in: CGRect(x: 0, y: 0, width: side, height: side))
        }
        return pixels
    }

    static func difference(_ a: [UInt8], _ b: [UInt8]) -> Int {
        zip(a, b).reduce(0) { $0 + abs(Int($1.0) - Int($1.1)) }
    }

    static func best(_ signatures: [[UInt8]], atLeast: Int = 12) -> ClosedRange<Int> {
        let total = signatures.count
        let minimum = min(36, max(12, atLeast))
        guard total > minimum else { return 0...max(0, total - 1) }

        var cumulative = [0]
        for index in 1..<total {
            let delta = difference(signatures[index - 1], signatures[index])
            cumulative.append(cumulative[index - 1] + delta)
        }
        var windows: [(range: ClosedRange<Int>, mean: Double)] = []
        var peak = 0.0
        for start in 0...(total - minimum) {
            for length in minimum...min(36, total - start) {
                let end = start + length - 1
                let mean = Double(cumulative[end] - cumulative[start]) / Double(length - 1)
                peak = max(peak, mean)
                windows.append((start...end, mean))
            }
        }

        var found = 0...0
        var score = Int.max
        for (range, mean) in windows where mean >= peak * 0.25 {
            let gap = difference(signatures[range.lowerBound], signatures[range.upperBound])
            if gap < score || (gap == score && range.count > found.count) {
                score = gap
                found = range
            }
        }
        return found
    }

    static func selectedIndices(_ signatures: [[UInt8]], count: Int) -> [Int] {
        guard !signatures.isEmpty, count > 0 else { return [] }
        let window = best(signatures, atLeast: 12)
        var indices = spread(Array(window), count: count)
        let first = signatures[window.lowerBound]
        guard indices.count > 1, indices.dropFirst().allSatisfy({ signatures[$0] == first }) else { return indices }

        var strongest = window.lowerBound
        var largest = 0
        for index in window {
            let delta = difference(first, signatures[index])
            if delta > largest {
                strongest = index
                largest = delta
            }
        }
        if largest > 0, let slot = indices.indices.dropFirst().min(by: {
            abs(indices[$0] - strongest) < abs(indices[$1] - strongest)
        }) {
            indices[slot] = strongest
        }
        return indices
    }

    static func spread<T>(_ items: [T], count: Int) -> [T] {
        guard count > 0, items.count > count else { return items }
        return (0..<count).map { items[$0 * items.count / count] }
    }
}
