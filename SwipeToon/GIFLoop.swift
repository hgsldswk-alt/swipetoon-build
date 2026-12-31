enum GIFLoop {
    static func sequence<Frame>(_ frames: [Frame], roundTrip: Bool) -> [Frame] {
        guard roundTrip, frames.count > 2 else { return frames }
        var output = frames
        output.append(contentsOf: frames.dropFirst().dropLast().reversed())
        return output
    }
}

enum FrameEdit {
    case move(Int, by: Int)
    case duplicate(Int)
    case remove(Int)

    func selection(afterEditing frame: Int, newCount: Int) -> Int {
        let index: Int
        switch self {
        case .move(let source, let delta):
            let target = source + delta
            if frame == source { index = target }
            else if frame == target { index = source }
            else { index = frame }
        case .duplicate(let source): index = frame > source ? frame + 1 : frame
        case .remove(let source): index = frame > source ? frame - 1 : frame
        }
        return max(0, min(index, newCount - 1))
    }
}
