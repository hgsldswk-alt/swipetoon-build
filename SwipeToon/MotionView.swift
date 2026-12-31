import SwiftUI
import UIKit

private struct MotionRender: Equatable {
    let motion: Motion
    let count: Int

    func images(subject: UIImage, backdrop: UIColor) async -> [UIImage] {
        Animator.frames(subject: subject, backdrop: backdrop, motion: motion, count: count)
    }
}

struct MotionView: View {
    let source: UIImage?
    let done: ([UIImage]) -> Void
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @State private var playback = PreviewPlayback.automatic
    @State private var motion = Motion.bounce
    @State private var count = 8
    @State private var subject: UIImage?
    @State private var backdrop = UIColor.white
    @State private var frames: [UIImage] = []
    @State private var page = 0
    @State private var rendered: MotionRender?

    private var selection: MotionRender? {
        subject == nil ? nil : MotionRender(motion: motion, count: count)
    }

    private var ready: Bool { !frames.isEmpty && rendered == selection }
    private var playing: Bool { playback.isPlaying(reduceMotion: reduceMotion) }
    private var running: Bool { ready && frames.count > 1 && playing && scenePhase == .active }

    var body: some View {
        VStack(spacing: 12) {
            preview.frame(maxHeight: .infinity)
            previewControls
            motionPicker
            Stepper("一共\(count)张", value: $count, in: 4...Reel.limit)
                .font(.headline.monospacedDigit())
                .foregroundStyle(ink)
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
                .paperCard()
            Button {
                done(frames)
            } label: {
                Text("用这组").frame(maxWidth: .infinity)
            }
            .paperButton(primary: true)
            .disabled(!ready)
            .accessibilityIdentifier("useFrames")
        }
        .frame(maxWidth: 580)
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(paper)
        .navigationTitle("一张图动起来")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        .toolbarBackground(paper, for: .navigationBar)
        .task { await prepare() }
        .task(id: selection) { [selection] in
            guard !Task.isCancelled, let selection, let subject, selection != rendered else { return }
            playback.resetRequest()
            let images = await selection.images(subject: subject, backdrop: backdrop)
            guard !Task.isCancelled, selection == self.selection else { return }
            page = 0
            frames = images
            rendered = selection
        }
        .onChange(of: reduceMotion) { _, _ in playback.resetRequest() }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { playback.resetRequest() }
        }
        .task(id: running ? reduceMotion : nil) {
            while running && !Task.isCancelled {
                do { try await Task.sleep(for: .milliseconds(125)) } catch { return }
                guard !Task.isCancelled, running else { return }
                page = PreviewPlayback.index(from: page, by: 1, count: frames.count)
            }
        }
    }

    @ViewBuilder private var preview: some View {
        if frames.isEmpty {
            Color.clear
                .aspectRatio(3.0 / 4.0, contentMode: .fit)
                .paperCard(radius: 20)
                .overlay {
                    ProgressView("正在抠出主角").tint(ink).foregroundStyle(ink)
                }
        } else {
            Pager(pages: frames, page: $page, instantPaging: reduceMotion)
                .simultaneousGesture(DragGesture(minimumDistance: 6)
                    .onChanged { _ in playback = .paused }
                    .onEnded { value in
                        let delta = value.translation
                        guard reduceMotion, abs(delta.width) > max(20, abs(delta.height)) else { return }
                        step(by: delta.width < 0 ? 1 : -1)
                    })
        }
    }

    private var previewControls: some View {
        HStack(spacing: 8) {
            stepButton(by: -1)
            Button {
                playback.toggle(reduceMotion: reduceMotion)
            } label: {
                Label(playing ? LocalizedStringKey("停下") : LocalizedStringKey("自动划"),
                      systemImage: playing ? "pause.fill" : "play.fill")
                    .labelStyle(.iconOnly)
                    .frame(width: 44, height: 44)
                    .foregroundStyle(.white)
                    .background(klein, in: Circle())
            }
            .accessibilityIdentifier("motionPlay")
            .accessibilityAddTraits(playing ? .isSelected : [])
            stepButton(by: 1)
        }
        .font(.headline)
        .buttonStyle(.plain)
        .disabled(!ready)
    }

    private func stepButton(by direction: Int) -> some View {
        let total = ready ? frames.count : count
        let destination = PreviewPlayback.index(from: page, by: direction, count: total)
        return Button {
            step(by: direction)
        } label: {
            Image(systemName: direction < 0 ? "chevron.left" : "chevron.right")
                .foregroundStyle(ink)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .accessibilityLabel(Text("第\(destination + 1)张，共\(total)张"))
        .accessibilityIdentifier(direction < 0 ? "motionPrevious" : "motionNext")
    }

    private func step(by direction: Int) {
        playback = .paused
        page = PreviewPlayback.index(from: page, by: direction, count: frames.count)
    }

    private var motionPicker: some View {
        Group {
            if typeSize > .xLarge {
                ScrollView(.horizontal, showsIndicators: false) { choices }
            } else {
                choices
            }
        }
        .padding(4)
        .paperCard()
    }

    private var choices: some View {
        HStack(spacing: 4) {
            ForEach(Motion.allCases) { item in
                Button {
                    motion = item
                } label: {
                    Text(item.title)
                        .font(.subheadline.bold())
                        .lineLimit(1).minimumScaleFactor(0.72)
                        .padding(.horizontal, typeSize > .xLarge ? 12 : 2)
                        .padding(.vertical, 6)
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .foregroundStyle(item == motion ? klein : ink)
                        .background(item == motion ? sun : Color.clear, in: RoundedRectangle(cornerRadius: 14))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(item == motion ? .isSelected : [])
                .accessibilityIdentifier("motion-\(item.rawValue)")
            }
        }
    }

    private func prepare() async {
        guard !Task.isCancelled, let source, subject == nil else { return }
        let lifted = await Animator.lift(source)
        guard !Task.isCancelled else { return }
        let color = Animator.backdrop(for: source)
        guard !Task.isCancelled else { return }
        backdrop = color
        subject = lifted ?? source
    }
}
