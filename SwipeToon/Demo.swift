import UIKit

enum Demo: String {
    case home, editor, draw, motion

    static func fromArguments(_ arguments: [String] = ProcessInfo.processInfo.arguments) -> Demo? {
        guard let flag = arguments.firstIndex(of: "-demo"), arguments.indices.contains(flag + 1) else { return nil }
        return Demo(rawValue: arguments[flag + 1])
    }

    var path: [Screen] {
        switch self {
        case .home: return []
        case .editor: return [.editor]
        case .draw: return [.draw]
        case .motion: return [.motion]
        }
    }

    static let sample: [UIImage] = (0..<12).compactMap { preparedImage("sample\($0)") }

    static let sheets: [[Stroke]] = [CGFloat(0.44), 0.56, 0.68].map { y in
        [Stroke(points: [CGPoint(x: 0.19, y: y), CGPoint(x: 0.81, y: y - 0.12)], pen: 4, width: 0.04),
         Stroke(points: [CGPoint(x: 0.26, y: y + 0.10), CGPoint(x: 0.74, y: y + 0.01)], pen: 2, width: 0.014)]
    }
}

private func preparedImage(_ name: String) -> UIImage? {
    guard let image = UIImage(named: name) else { return nil }
    return image.preparingForDisplay() ?? image
}

struct HomeArtwork {
    let frames = Demo.sample
    let pages = (0..<12).compactMap { preparedImage("flip_\($0)") }
    let video = preparedImage("tile_video")
    let draw = preparedImage("tile_draw")
    let single = preparedImage("tile_single")
    let photos = preparedImage("tile_photos")
    let thumbnails: [UIImage]

    private init() {
        thumbnails = frames.map {
            $0.preparingThumbnail(of: CGSize(width: 540, height: 360)) ?? $0
        }
    }

    static func preload() async -> HomeArtwork {
        await Task.detached(priority: .userInitiated) { HomeArtwork() }.value
    }
}
