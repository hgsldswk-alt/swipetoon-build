import SwiftUI

struct FlipDrag {
    private var horizontal: Bool?
    private var consumed: CGFloat = 0

    mutating func steps(for translation: CGSize, stride: CGFloat) -> Int {
        let x = translation.width, y = translation.height
        if horizontal == nil, max(abs(x), abs(y)) >= 6 { horizontal = abs(x) >= abs(y) }
        guard let horizontal, stride > 0 else { return 0 }
        let distance = -(horizontal ? x : y)
        let steps = Int((distance - consumed) / stride)
        consumed += CGFloat(steps) * stride
        return steps
    }
}

struct FlipBook: View {
    let artwork: HomeArtwork
    let width: CGFloat
    let inset: CGFloat
    let active: Bool
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var playback = PreviewPlayback.automatic
    @State private var page = 2
    @State private var outgoing: Int?
    @State private var forward = true
    @State private var drag = FlipDrag()
    @GestureState private var touching = false

    private var count: Int { artwork.frames.count }
    private var current: Int { min(page, count - 1) }
    private var hasStack: Bool { artwork.pages.count == count }
    private var visible: Bool { active && scenePhase == .active }
    private var playing: Bool { playback.isPlaying(reduceMotion: reduceMotion) }
    private var running: Bool { playing && visible && count > 1 }

    var body: some View {
        VStack(spacing: 0) {
            book
                .padding(.horizontal, inset)
            strip
        }
        .onChange(of: touching) { _, down in
            if !down { drag = FlipDrag() }
        }
        .onChange(of: reduceMotion) { _, _ in
            playback.resetRequest()
            outgoing = nil
        }
        .onChange(of: visible) { _, visible in
            if !visible {
                playback.resetRequest()
                outgoing = nil
            }
        }
        .task(id: running ? reduceMotion : nil) {
            while running && !Task.isCancelled {
                let delay: Duration = current == count - 1 ? .seconds(1.2) : .milliseconds(210)
                do { try await Task.sleep(for: delay) } catch { return }
                guard !Task.isCancelled, running else { return }
                advance(by: 1)
            }
        }
    }

    private var book: some View {
        let rim = RoundedRectangle(cornerRadius: width * 0.05, style: .continuous)
        let border = width * 0.012
        let margin = width * 0.04
        return ZStack(alignment: .bottomLeading) {
            printStack(at: current)
                .clipShape(rim)
                .overlay(rim.strokeBorder(.white, lineWidth: border))
                .shadow(color: Color.brown.opacity(0.24), radius: width * 0.035, y: width * 0.022)
                .overlay {
                    if visible, !reduceMotion, let old = outgoing {
                        let innerRim = rim.inset(by: border)
                        TurningPrint(sheet: printStack(at: old).clipShape(innerRim), width: width, forward: forward) {
                            if outgoing == old { outgoing = nil }
                        }
                        .id(old)
                        .overlay {
                            printStack(at: current)
                                .clipShape(PrintOutline.thumb)
                                .clipShape(innerRim)
                        }
                        .allowsHitTesting(false)
                    }
                }
                .contentShape(rim)
                .highPriorityGesture(pageGesture)
                .accessibilityElement(children: .ignore)
                .accessibilityIdentifier("flipBook")
                .accessibilityLabel(Text("柴犬跳跃手翻书"))
                .accessibilityValue(Text("第\(current + 1)张，共\(count)张"))
                .accessibilityHint(Text("左右或上下划动翻页"))
                .accessibilityAdjustableAction { direction in
                    playback = .paused
                    switch direction {
                    case .increment: advance(by: 1)
                    case .decrement: advance(by: -1)
                    @unknown default: break
                    }
                }

            Text(verbatim: "\(current + 1)/\(count)")
                .font(.system(size: max(14, width * 0.043), weight: .semibold).monospacedDigit())
                .foregroundStyle(klein)
                .padding(.horizontal, 6).padding(.vertical, 3)
                .background(.white.opacity(0.82), in: Capsule())
                .padding(margin)
                .allowsHitTesting(false)
                .accessibilityIdentifier("pageNumber")
        }
        .overlay(alignment: .bottomTrailing) {
            let diameter = max(48, width * 0.142)
            Button {
                playback.toggle(reduceMotion: reduceMotion)
                outgoing = nil
            } label: {
                Text("自动划")
                    .font(.system(size: diameter * 0.235, weight: .bold))
                    .lineLimit(1).minimumScaleFactor(0.68)
                    .padding(.horizontal, 6)
                    .frame(width: diameter, height: diameter)
                    .foregroundStyle(playing ? Color.white : klein)
                    .background(playing ? klein : Color.white, in: Circle())
                    .overlay(Circle().strokeBorder(playing ? Color.white : klein, lineWidth: 2.5))
                    .shadow(color: .black.opacity(0.2), radius: 5, y: 3)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(playing ? .isSelected : [])
            .accessibilityIdentifier("autoFlip")
            .padding(margin)
        }
    }

    private func printStack(at index: Int) -> some View {
        let image = hasStack ? artwork.pages[index] : artwork.frames[index]
        return Image(uiImage: image).resizable().scaledToFill()
            .frame(width: width, height: width * 0.75)
    }

    private var pageGesture: some Gesture {
        DragGesture(minimumDistance: 0)
            .updating($touching) { _, down, _ in down = true }
            .onChanged { value in
                if playback != .paused {
                    playback = .paused
                    outgoing = nil
                }
                let steps = drag.steps(for: value.translation, stride: max(20, width / 11))
                if steps != 0 { advance(by: steps) }
            }
            .onEnded { _ in drag = FlipDrag() }
    }

    private var strip: some View {
        let side = min(88, max(48, width * 0.17))
        return ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: side * 0.11) {
                    ForEach(artwork.thumbnails.indices, id: \.self) { index in
                        Button {
                            playback = .paused
                            advance(by: index - current)
                        } label: {
                            thumbnail(index, side: side)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(Text("第\(index + 1)张，共\(count)张"))
                        .accessibilityAddTraits(index == current ? .isSelected : [])
                        .accessibilityIdentifier("sample-\(index)")
                        .id(index)
                    }
                }
                .padding(.top, width * 0.053)
                .padding(.bottom, width * 0.047)
            }
            .contentMargins(.horizontal, inset, for: .scrollContent)
            .accessibilityIdentifier("sampleStrip")
            .simultaneousGesture(DragGesture(minimumDistance: 0).onChanged { _ in playback = .paused })
            .onChange(of: current) { _, index in
                proxy.scrollTo(index)
            }
        }
    }

    private func thumbnail(_ index: Int, side: CGFloat) -> some View {
        let selected = current == index
        let edge = RoundedRectangle(cornerRadius: side * 0.16, style: .continuous)
        let picture = side * 0.88
        let focusX: CGFloat = 0.5
        let focusY: CGFloat = 0.58
        let zoom: CGFloat = 1.35
        return Image(uiImage: artwork.thumbnails[index])
            .resizable().scaledToFill()
            .frame(width: picture, height: picture)
            .scaleEffect(zoom)
            .offset(x: (0.5 - focusX) * picture * 1.5 * zoom,
                    y: (0.5 - focusY) * picture * zoom)
            .clipShape(RoundedRectangle(cornerRadius: side * 0.11, style: .continuous))
            .frame(width: side, height: side)
            .background(.white, in: edge)
            .overlay(edge.strokeBorder(selected ? sun : .clear, lineWidth: 3))
            .shadow(color: .brown.opacity(0.22), radius: 4, y: 3)
            .contentShape(edge)
    }

    private func advance(by step: Int) {
        guard count > 1 else { return }
        let next = PreviewPlayback.index(from: current, by: step, count: count)
        guard next != current else { return }
        outgoing = visible && !reduceMotion && hasStack ? current : nil
        forward = step > 0
        page = next
    }
}
