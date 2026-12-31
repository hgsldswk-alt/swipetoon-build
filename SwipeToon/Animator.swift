import CoreImage
import ImageIO
import SwiftUI
import UIKit
import Vision

enum Motion: String, CaseIterable, Identifiable {
    case bounce, sway, shake, pop, spin

    private static let bounceHeight: CGFloat = 0.14

    var id: String { rawValue }

    var title: LocalizedStringKey {
        switch self {
        case .bounce: return "蹦一蹦"
        case .sway: return "歪歪头"
        case .shake: return "抖一抖"
        case .pop: return "放大"
        case .spin: return "转圈"
        }
    }

    func pose(_ step: Int, of count: Int) -> (dx: CGFloat, dy: CGFloat, turn: CGFloat, sx: CGFloat, sy: CGFloat) {
        let t = CGFloat(step) / CGFloat(max(1, count))
        let wave = sin(t * 2 * .pi)
        switch self {
        case .bounce:
            guard count >= 3 else { return (0, 0, 0, 1, 1) }
            let peak = count / 2
            let frame = min(count - 1, max(0, step))
            let distance: CGFloat
            let push: CGFloat
            let impact: CGFloat
            if frame <= peak {
                let rise = CGFloat(frame) / CGFloat(peak)
                push = min(1, rise * 4)
                impact = 0
                distance = min(1, (1 - rise) / 0.75)
            } else {
                push = 1
                distance = CGFloat(frame - peak) / CGFloat(count - 1 - peak)
                impact = max(0, 1 - (1 - distance) * 5)
            }
            let drop = distance * distance
            let lift = Self.bounceHeight * (1 - drop)
            let squash: CGFloat = 0.12 * (1 - push + impact)
            let stretch: CGFloat = 1 - squash + 0.06 * push * drop
            return (0, -lift, 0, 1 / stretch, stretch)
        case .sway:
            return (0, 0, wave * 0.2, 1, 1)
        case .shake:
            let cycles = max(1, min(3, (count - 1) / 2))
            return (sin(t * 2 * .pi * CGFloat(cycles)) * 0.035, 0, 0, 1, 1)
        case .pop:
            let grow = 1 + max(0, wave) * 0.2
            return (0, 0, 0, grow, grow)
        case .spin:
            return (0, 0, t * 2 * .pi, 1, 1)
        }
    }

    static func contactShadow(for dy: CGFloat) -> (width: CGFloat, opacity: CGFloat) {
        let height = min(1, max(0, -dy / bounceHeight))
        return (0.88 - 0.34 * height, 0.30 - 0.22 * height)
    }
}

enum Animator {
    static let canvas = CGSize(width: 1080, height: 1440)

    static func lift(_ image: UIImage) async -> UIImage? {
        let cutout = Cutout()
        return await withTaskCancellationHandler {
            cutout.perform(image)
        } onCancel: {
            cutout.cancel()
        }
    }

    private struct Cutout: @unchecked Sendable {
        private let request = VNGenerateForegroundInstanceMaskRequest()

        func cancel() { request.cancel() }

        func perform(_ image: UIImage) -> UIImage? {
            guard !Task.isCancelled, let source = image.cgImage else { return nil }
            let handler = VNImageRequestHandler(cgImage: source)
            do { try handler.perform([request]) } catch { return nil }
            guard !Task.isCancelled, let result = request.results?.first,
                  let buffer = try? result.generateMaskedImage(ofInstances: result.allInstances, from: handler,
                                                               croppedToInstancesExtent: true),
                  !Task.isCancelled else { return nil }
            let masked = CIImage(cvPixelBuffer: buffer)
            guard let out = CIContext().createCGImage(masked, from: masked.extent) else { return nil }
            return UIImage(cgImage: out)
        }
    }

    static func backdrop(for image: UIImage) -> UIColor {
        var pixel: [UInt8] = [255, 255, 255, 255]
        if let source = image.cgImage {
            pixel.withUnsafeMutableBytes { bytes in
                let context = CGContext(data: bytes.baseAddress, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
                context?.draw(source, in: CGRect(x: 0, y: 0, width: 1, height: 1))
            }
        }
        func pale(_ value: UInt8) -> CGFloat { 0.3 * CGFloat(value) / 255 + 0.7 }
        return UIColor(red: pale(pixel[0]), green: pale(pixel[1]), blue: pale(pixel[2]), alpha: 1)
    }

    static func frames(subject: UIImage, backdrop: UIColor, motion: Motion, count: Int) -> [UIImage] {
        guard !Task.isCancelled, subject.size.isUsable, count > 0 else { return [] }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: canvas, format: format)
        let fit: CGFloat
        if motion == .spin {
            fit = min(canvas.width, canvas.height) * 0.95 / hypot(subject.size.width, subject.size.height)
        } else {
            fit = min(canvas.width * 0.76 / subject.size.width, canvas.height * 0.66 / subject.size.height)
        }
        let size = CGSize(width: subject.size.width * fit, height: subject.size.height * fit)
        guard size.isUsable else { return [] }
        let floor = canvas.height * 0.86
        let pivot = CGPoint(x: canvas.width / 2, y: motion == .spin ? canvas.height / 2 : floor)
        let top = motion == .spin ? -size.height / 2 : -size.height
        var images: [UIImage] = []
        for step in 0..<count {
            guard !Task.isCancelled else { return [] }
            let pose = motion.pose(step, of: count)
            let image = renderer.image { context in
                backdrop.setFill()
                context.fill(CGRect(origin: .zero, size: canvas))
                let drawing = context.cgContext
                if motion == .bounce {
                    drawContactShadow(in: drawing, center: pivot, width: size.width, dy: pose.dy)
                }
                drawing.translateBy(x: pivot.x + pose.dx * canvas.width, y: pivot.y + pose.dy * canvas.height)
                drawing.rotate(by: pose.turn)
                drawing.scaleBy(x: pose.sx, y: pose.sy)
                subject.draw(in: CGRect(x: -size.width / 2, y: top, width: size.width, height: size.height))
            }
            images.append(image)
        }
        return images
    }

    private static func drawContactShadow(in drawing: CGContext, center: CGPoint, width: CGFloat, dy: CGFloat) {
        let shadow = Motion.contactShadow(for: dy)
        let stops: [CGFloat] = [0, shadow.opacity, 0, shadow.opacity * 0.4, 0, 0]
        guard let gradient = CGGradient(colorSpace: CGColorSpaceCreateDeviceGray(), colorComponents: stops,
                                        locations: nil, count: 3) else { return }
        drawing.saveGState()
        drawing.translateBy(x: center.x, y: center.y)
        drawing.scaleBy(x: width * shadow.width / 2, y: canvas.height * 0.025)
        drawing.drawRadialGradient(gradient, startCenter: .zero, startRadius: 0,
                                   endCenter: .zero, endRadius: 1, options: [])
        drawing.restoreGState()
    }
}

private extension CGSize {
    var isUsable: Bool { width.isFinite && height.isFinite && width > 0 && height > 0 }

    func fitted(to side: CGFloat) -> CGSize? {
        guard isUsable, side.isFinite, side >= 1 else { return nil }
        let scale = min(1, side / max(width, height))
        return CGSize(width: max(1, (width * scale).rounded()), height: max(1, (height * scale).rounded()))
    }
}

extension UIImage {
    static func thumbnail(data: Data) -> UIImage? {
        let input = [kCGImageSourceShouldCache: false] as CFDictionary
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 1920,
            kCGImageSourceShouldCacheImmediately: true
        ]
        guard let source = CGImageSourceCreateWithData(data as CFData, input),
              CGImageSourceGetCount(source) > 0,
              let picture = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
              (1...1920).contains(picture.width), (1...1920).contains(picture.height) else { return nil }
        return UIImage(cgImage: picture)
    }

    func upright(side: CGFloat) -> UIImage? {
        guard let target = size.fitted(to: side) else { return nil }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: target, format: format).image { _ in draw(in: CGRect(origin: .zero, size: target)) }
    }

    func postFrame(canvas: CGSize?) -> UIImage? {
        guard size.isUsable, let target = canvas ?? size.fitted(to: 1440), target.isUsable,
              target.width >= 1, target.height >= 1 else { return nil }
        let scale = max(target.width / size.width, target.height / size.height)
        let drawn = CGSize(width: size.width * scale, height: size.height * scale)
        guard drawn.isUsable else { return nil }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(size: target, format: format).image { context in
            UIColor.white.setFill()
            context.fill(CGRect(origin: .zero, size: target))
            draw(in: CGRect(x: (target.width - drawn.width) / 2, y: (target.height - drawn.height) / 2,
                            width: drawn.width, height: drawn.height))
        }
    }
}
