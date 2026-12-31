import SwiftUI

struct EditorView: View {
    @Bindable var reel: Reel
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var page = 0
    @State private var playing = false
    @State private var roundTrip = false
    @State private var loopStep = 0
    @State private var saving = false
    @State private var receipt: (key: PostKey, result: Export.SaveResult)?
    @State private var gif: (key: GIFKey, url: URL?)?
    @State private var retry = 0

    private struct PostKey: Equatable {
        let reel: ObjectIdentifier
        let version: Int
        let coverLast: Bool
    }

    private struct GIFKey: Equatable {
        let reel: ObjectIdentifier
        let version: Int
        let fps: Double
        let roundTrip: Bool
        let retry: Int
    }

    private var postKey: PostKey {
        PostKey(reel: ObjectIdentifier(reel), version: reel.version, coverLast: reel.coverLast)
    }

    private var gifKey: GIFKey {
        GIFKey(reel: ObjectIdentifier(reel), version: reel.version, fps: reel.fps,
               roundTrip: usesReturnPath, retry: retry)
    }

    private var usesReturnPath: Bool { roundTrip && reel.frames.count > 2 }

    private var current: Int {
        if playing && usesReturnPath {
            let order = GIFLoop.sequence(Array(reel.frames.indices), roundTrip: true)
            if order.indices.contains(loopStep) { return order[loopStep] }
        }
        return Reel.frame(forPage: page, count: reel.frames.count, coverLast: reel.coverLast)
    }

    private var cover: Binding<Bool> {
        Binding(get: { reel.coverLast }, set: { value in
            let selected = current
            reel.coverLast = value
            page = Reel.page(forFrame: selected, count: reel.frames.count, coverLast: value)
        })
    }

    var body: some View {
        VStack(spacing: 0) {
            GeometryReader { bounds in
                ScrollView {
                    VStack(spacing: 12) {
                        preview
                            .frame(maxHeight: max(200, bounds.size.height - 260))
                        frameStrip
                        playback
                    }
                    .padding(.horizontal, 18)
                    .padding(.vertical, 12)
                    .frame(maxWidth: 640, minHeight: bounds.size.height)
                    .frame(maxWidth: .infinity)
                }
                .scrollBounceBehavior(.basedOnSize)
            }
            exportControls
                .padding(.horizontal, 18)
                .padding(.vertical, 12)
                .frame(maxWidth: 640)
        }
        .background(paper)
        .navigationTitle("划一划看看")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        .toolbarBackground(paper, for: .navigationBar)
        .navigationBarBackButtonHidden(saving)
        .task(id: playing) {
            while playing && !Task.isCancelled {
                do { try await Task.sleep(nanoseconds: UInt64(1_000_000_000 / reel.fps)) }
                catch { return }
                guard playing, !Task.isCancelled else { return }
                if usesReturnPath {
                    loopStep = (loopStep + 1) % GIFLoop.sequence(reel.frames, roundTrip: true).count
                } else {
                    page = (page + 1) % max(1, reel.pages.count)
                }
            }
        }
        .task(id: gifKey) { [key = gifKey] in
            await prepareGIF(key)
        }
        .onDisappear(perform: discardGIF)
        .onChange(of: postKey) { _, _ in
            receipt = nil
            if roundTrip {
                playing = false
                loopStep = 0
                if reel.frames.count < 3 { roundTrip = false }
            }
            page = min(page, max(0, reel.pages.count - 1))
        }
    }

    @ViewBuilder private var preview: some View {
        if playing && usesReturnPath {
            Pager(pages: GIFLoop.sequence(reel.frames, roundTrip: true), page: $loopStep, instantPaging: true)
        } else {
            Pager(pages: reel.pages, page: $page)
        }
    }

    private func stopPlayback() {
        if playing && usesReturnPath {
            page = Reel.page(forFrame: current, count: reel.frames.count, coverLast: reel.coverLast)
        }
        playing = false
    }

    private func editFrame(_ edit: FrameEdit) {
        guard !saving else { return }
        let keep = playing && usesReturnPath
        let selected = current
        let version = reel.version
        stopPlayback()
        switch edit {
        case .move(let index, let delta): reel.move(index, by: delta)
        case .duplicate(let index): reel.duplicate(index)
        case .remove(let index): reel.remove(index)
        }
        guard keep, version != reel.version else { return }
        let frame = edit.selection(afterEditing: selected, newCount: reel.frames.count)
        page = Reel.page(forFrame: frame, count: reel.frames.count, coverLast: reel.coverLast)
    }

    private var frameStrip: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(Array(reel.frames.enumerated()), id: \.offset) { number, frame in
                        thumbnail(number, frame).id(number)
                    }
                }
                .padding(.vertical, 7)
            }
            .onChange(of: current) { _, index in
                proxy.scrollTo(index)
            }
        }
    }

    private var playback: some View {
        let layout = typeSize >= .xxLarge
            ? AnyLayout(VStackLayout(spacing: 8))
            : AnyLayout(HStackLayout(spacing: 14))
        return VStack(spacing: 10) {
            layout {
                Button {
                    if playing { stopPlayback() }
                    else { loopStep = 0; playing = true }
                } label: {
                    Label(playing ? LocalizedStringKey("停下") : LocalizedStringKey("自动划"),
                          systemImage: playing ? "pause.fill" : "play.fill")
                }
                .paperButton(primary: true)
                .accessibilityIdentifier("play")
                VStack(alignment: .leading, spacing: 0) {
                    Text("每秒\(Int(reel.fps))张")
                        .font(.footnote.bold().monospacedDigit())
                        .accessibilityHidden(true)
                    Slider(value: $reel.fps, in: 3...15, step: 1)
                        .tint(ink)
                        .accessibilityValue(Text("每秒\(Int(reel.fps))张"))
                }
            }
            Divider()
            Toggle("封面用最后一张", isOn: cover)
                .font(.subheadline.weight(.semibold))
                .tint(klein)
                .disabled(saving)
            if reel.frames.count > 2 {
                Divider()
                Toggle(isOn: Binding(get: { roundTrip }, set: { enabled in
                    stopPlayback()
                    loopStep = 0
                    roundTrip = enabled
                })) {
                    VStack(alignment: .leading, spacing: 4) {
                        Label("动图往返播放", systemImage: "arrow.left.arrow.right")
                            .font(.subheadline.weight(.semibold))
                        Text("点「自动划」预览往返，相册仍按发帖顺序保存。")
                            .font(.footnote).fixedSize(horizontal: false, vertical: true)
                    }
                }
                .frame(minHeight: 44)
                .tint(klein)
                .disabled(saving)
                .accessibilityIdentifier("gif-round-trip")
            }
        }
        .foregroundStyle(ink)
        .padding(14)
        .paperCard()
    }

    private var exportControls: some View {
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(spacing: 10))
            : AnyLayout(HStackLayout(spacing: 10))
        return VStack(spacing: 10) {
            if let receipt, receipt.key == postKey {
                Text(message(for: receipt.result))
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(ink)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
                    .paperCard(radius: 14)
            }
            if let gif, gif.key == gifKey, gif.url == nil {
                Button("动图生成失败，点此重试") { retry += 1 }
                    .font(.subheadline.bold())
                    .foregroundStyle(ink)
                    .frame(minHeight: 44)
            }
            layout {
                Button(action: save) {
                    HStack(spacing: 8) {
                        if saving {
                            ProgressView().tint(.white)
                        } else {
                            Image(systemName: "square.and.arrow.down")
                        }
                        Text("存进相册发帖")
                    }
                    .frame(maxWidth: .infinity)
                }
                .paperButton(primary: true)
                .disabled(saving || reel.frames.count < 2)
                .accessibilityIdentifier("save")
                if let gif, gif.key == gifKey, let url = gif.url {
                    ShareLink(item: url) { Label("动图", systemImage: "square.and.arrow.up") }
                        .paperButton()
                        .accessibilityIdentifier(gif.key.roundTrip ? "gif-share-return" : "gif-share-forward")
                } else if reel.frames.count > 1, gif?.key != gifKey {
                    ProgressView()
                        .tint(ink)
                        .frame(width: 76, height: 44)
                        .paperCard()
                        .accessibilityLabel(Text("动图"))
                }
            }
        }
    }

    private func save() {
        guard !saving, reel.frames.count > 1 else { return }
        let key = postKey
        let pages = reel.pages
        saving = true
        receipt = nil
        Task { @MainActor in
            let result = await Export.save(pages)
            saving = false
            if postKey == key { receipt = (key, result) }
        }
    }

    private func message(for result: Export.SaveResult) -> LocalizedStringKey {
        switch result {
        case .saved: return "已按顺序存好，请看清相册排序，从封面开始选"
        case .denied: return "没存进相册，请到设置里允许添加照片"
        case .encodingFailed: return "图片编码失败，未存入相册"
        case .writeFailed(let count, let total):
            if count == 0 { return "相册写入失败，一张也没存入" }
            return "只存入了前\(count)张，共\(total)张。重试会重复保存"
        }
    }

    @MainActor private func prepareGIF(_ key: GIFKey) async {
        guard !Task.isCancelled, key == gifKey else { return }
        discardGIF()
        guard reel.frames.count > 1 else { return }
        let frames = GIFLoop.sequence(reel.frames, roundTrip: key.roundTrip)
        let url = await Export.renderGIF(frames, fps: key.fps)
        guard !Task.isCancelled, key == gifKey else {
            if let url { try? FileManager.default.removeItem(at: url) }
            return
        }
        gif = (key, url)
    }

    private func discardGIF() {
        if let url = gif?.url { try? FileManager.default.removeItem(at: url) }
        gif = nil
    }

    private func thumbnail(_ number: Int, _ frame: UIImage) -> some View {
        let selected = current == number
        let rim = RoundedRectangle(cornerRadius: 12, style: .continuous)
        return Button {
            playing = false
            page = Reel.page(forFrame: number, count: reel.frames.count, coverLast: reel.coverLast)
        } label: {
            Image(uiImage: frame)
                .resizable()
                .scaledToFill()
                .frame(width: 54, height: 54)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(alignment: .bottomTrailing) {
                    Text(verbatim: "\(number + 1)")
                        .font(.system(size: 11, weight: .bold).monospacedDigit())
                        .foregroundStyle(klein)
                        .frame(width: 20, height: 20)
                        .background(selected ? sun : Color.white.opacity(0.94), in: Circle())
                        .padding(2)
                }
                .padding(4)
                .background(.white, in: rim)
                .overlay(rim.strokeBorder(selected ? klein : .clear, lineWidth: 2.5))
                .shadow(color: .black.opacity(0.12), radius: 3, y: 2)
                .contentShape(rim)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text("第\(number + 1)张，共\(reel.frames.count)张"))
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("frame\(number)")
        .contextMenu {
            Button("往前挪") { editFrame(.move(number, by: -1)) }
                .disabled(saving || number == 0)
            Button("往后挪") { editFrame(.move(number, by: 1)) }
                .disabled(saving || number + 1 >= reel.frames.count)
            Button("复制一张") { editFrame(.duplicate(number)) }
                .disabled(saving || reel.frames.count >= Reel.limit)
            Button("删掉", role: .destructive) { editFrame(.remove(number)) }
                .disabled(saving || reel.frames.count <= 1)
        }
    }
}
