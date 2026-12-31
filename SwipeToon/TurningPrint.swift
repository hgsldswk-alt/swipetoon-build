import Foundation
import SwiftUI

enum PrintOutline: Shape {
    case sheet, thumb

    func path(in rect: CGRect) -> Path {
        var path = Path()
        if self == .sheet {
            path.move(to: CGPoint(x: 334, y: 125))
            path.addCurve(to: CGPoint(x: 1130, y: 0), control1: CGPoint(x: 599, y: 139),
                          control2: CGPoint(x: 865, y: 74))
            path.addLine(to: CGPoint(x: 1258, y: 0))
            path.addLine(to: CGPoint(x: 1452, y: 458))
        } else {
            path.move(to: CGPoint(x: 1452, y: 458))
        }

        path.addCurve(to: CGPoint(x: 1340, y: 444), control1: CGPoint(x: 1414, y: 453),
                      control2: CGPoint(x: 1374, y: 444))
        path.addCurve(to: CGPoint(x: 1236, y: 526), control1: CGPoint(x: 1296, y: 440),
                      control2: CGPoint(x: 1233, y: 467))
        path.addCurve(to: CGPoint(x: 1400, y: 670), control1: CGPoint(x: 1236, y: 587),
                      control2: CGPoint(x: 1300, y: 635))
        if self == .sheet {
            path.addCurve(to: CGPoint(x: 749, y: 690), control1: CGPoint(x: 1183, y: 737),
                          control2: CGPoint(x: 966, y: 759))
            path.addCurve(to: CGPoint(x: 334, y: 125), control1: CGPoint(x: 519, y: 502),
                          control2: CGPoint(x: 422, y: 313))
        } else {
            path.addCurve(to: CGPoint(x: 1600, y: 707), control1: CGPoint(x: 1460, y: 687),
                          control2: CGPoint(x: 1530, y: 691))
            path.addLine(to: CGPoint(x: 1600, y: 482))
            path.addCurve(to: CGPoint(x: 1452, y: 458), control1: CGPoint(x: 1550, y: 470),
                          control2: CGPoint(x: 1500, y: 465))
        }
        path.closeSubpath()
        let scale = max(rect.width / 1600, rect.height / 1195)
        return path.applying(CGAffineTransform(a: scale, b: 0, c: 0, d: scale,
                                              tx: rect.midX - 800 * scale, ty: rect.midY - 597.5 * scale))
    }
}

struct PrintTurnPose {
    static let duration: TimeInterval = 0.19
    let tilt: Double
    let roll: Double
    let height: CGFloat
    let opacity: Double

    init(elapsed: TimeInterval, forward: Bool) {
        let t = min(1, max(0, elapsed / Self.duration))
        let direction: Double = forward ? 1 : -1
        let lift = 1 - pow(1 - min(1, t / 0.4), 2)
        let turn = t * t * (3 - 2 * t)
        let release = max(0, (t - 0.65) / 0.35)
        roll = direction * (4 * lift + 3 * turn)
        tilt = direction * (10 * lift + 78 * turn)
        height = CGFloat(sin(abs(tilt) * .pi / 180))
        opacity = 1 - release * release * (3 - 2 * release)
    }
}

struct TurningPrint<Sheet: View>: View {
    let sheet: Sheet
    let width: CGFloat
    let forward: Bool
    let finished: () -> Void
    @State private var start: Date?

    var body: some View {
        TimelineView(.animation) { tick in
            let elapsed = start.map { tick.date.timeIntervalSince($0) } ?? 0
            let pose = PrintTurnPose(elapsed: elapsed, forward: forward)
            let grip = UnitPoint(x: 0.83, y: 0.46)
            sheet
                .clipShape(PrintOutline.sheet)
                .rotation3DEffect(.degrees(pose.tilt), axis: (x: 0.42, y: 1, z: 0),
                                  anchor: grip, perspective: 0.48)
                .rotationEffect(.degrees(pose.roll), anchor: grip)
                .shadow(color: .black.opacity(0.24 * Double(pose.height)),
                        radius: width * 0.028 * pose.height, y: width * 0.035 * pose.height)
                .opacity(pose.opacity)
        }
        .task {
            start = Date()
            do { try await Task.sleep(for: .seconds(PrintTurnPose.duration)) } catch { return }
            if !Task.isCancelled { finished() }
        }
    }
}
