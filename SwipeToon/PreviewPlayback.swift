enum PreviewPlayback {
    case automatic, paused, requested

    func isPlaying(reduceMotion: Bool) -> Bool {
        switch self {
        case .automatic: return !reduceMotion
        case .paused: return false
        case .requested: return true
        }
    }

    mutating func toggle(reduceMotion: Bool) {
        if isPlaying(reduceMotion: reduceMotion) {
            self = .paused
        } else {
            self = reduceMotion ? .requested : .automatic
        }
    }

    mutating func resetRequest() {
        if self == .requested { self = .automatic }
    }

    static func index(from current: Int, by step: Int, count: Int) -> Int {
        guard count > 1 else { return 0 }
        return ((current + step % count) % count + count) % count
    }
}
