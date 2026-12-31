import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

enum Screen: Hashable {
    case editor, draw, motion
}

final class Movie: Transferable {
    let url: URL

    private init(url: URL) { self.url = url }

    deinit { try? FileManager.default.removeItem(at: url) }

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(contentType: .movie) { movie in
            SentTransferredFile(movie.url)
        } importing: { received in
            let copy = FileManager.default.temporaryDirectory
                .appendingPathComponent(UUID().uuidString)
                .appendingPathExtension(received.file.pathExtension)
            do {
                try Task.checkCancellation()
                try FileManager.default.copyItem(at: received.file, to: copy)
                try Task.checkCancellation()
                return Movie(url: copy)
            } catch {
                try? FileManager.default.removeItem(at: copy)
                throw error
            }
        }
    }
}

private enum Selection {
    case video(PhotosPickerItem)
    case live(PhotosPickerItem)
    case single(PhotosPickerItem)
    case photos([PhotosPickerItem])

    enum Output {
        case frames([UIImage])
        case subject(UIImage)
    }

    enum Failure: Error {
        case video, live, stillOnly, single, tooFew, photo(Int), save

        var message: LocalizedStringKey {
            switch self {
            case .video: return "这段视频读不出来，换一段试试"
            case .live: return "实况片段没能载入。请在相册中播放完整后重试，或换一张"
            case .stillOnly: return "这张照片没有足够的动态画面。换一张实况照片，或用「一张图动起来」"
            case .save: return "无法确认新的一组是否已保存。请先核对作品，再决定是否重新导入。"
            case .single: return "这张图读不出来，换一张试试"
            case .tooFew: return "至少要选两张"
            case .photo(let number): return "第\(number)张照片读不出来，请换掉这张再选"
            }
        }
    }

    func load() async throws -> Output {
        try Task.checkCancellation()
        switch self {
        case .video(let item):
            guard let movie = try? await item.loadTransferable(type: Movie.self) else { throw Failure.video }
            defer { try? FileManager.default.removeItem(at: movie.url) }
            try Task.checkCancellation()
            guard let frames = try? await VideoFrames.extract(url: movie.url, count: 10),
                  frames.count > 1 else { throw Failure.video }
            return .frames(frames)
        case .live(let item):
            do {
                return .frames(try await LivePhotoFrames.load(item))
            } catch is LivePhotoFrames.Failure {
                throw Failure.stillOnly
            } catch {
                throw Failure.live
            }
        case .single(let item):
            guard let image = await Self.photo(item, single: true, canvas: nil) else { throw Failure.single }
            return .subject(image)
        case .photos(let items):
            guard items.count >= 2 else { throw Failure.tooFew }
            var frames: [UIImage] = []
            for (index, item) in items.enumerated() {
                try Task.checkCancellation()
                guard let frame = await Self.photo(item, single: false, canvas: frames.first?.size) else {
                    throw Failure.photo(index + 1)
                }
                frames.append(frame)
            }
            return .frames(frames)
        }
    }

    private static func photo(_ item: PhotosPickerItem, single: Bool, canvas: CGSize?) async -> UIImage? {
        guard let data = try? await item.loadTransferable(type: Data.self), !Task.isCancelled else { return nil }
        return autoreleasepool {
            guard let image = UIImage.thumbnail(data: data) else { return nil }
            return single ? image.upright(side: 1440) : image.postFrame(canvas: canvas)
        }
    }
}

struct HomeView: View {
    private let reel: Reel
    @State private var path: [Screen]
    @State private var subject: UIImage?
    @State private var video: PhotosPickerItem?
    @State private var livePhoto: PhotosPickerItem?
    @State private var single: PhotosPickerItem?
    @State private var photos: [PhotosPickerItem] = []
    @State private var importID: UUID?
    @State private var importTask: Task<Void, Never>?
    @State private var trouble: LocalizedStringKey?
    private let artwork: HomeArtwork
    private let demo: Demo?

    @MainActor init(artwork: HomeArtwork, reel: Reel, demo: Demo?) {
        self.artwork = artwork
        self.demo = demo
        self.reel = reel
        _path = State(initialValue: demo?.path ?? [])
        _subject = State(initialValue: demo == .motion ? artwork.frames.first : nil)
    }

    var body: some View {
        NavigationStack(path: $path) {
            GeometryReader { bounds in
                home(in: bounds.size)
            }
            .background(paper.ignoresSafeArea())
            .disabled(importID != nil)
            .navigationTitle("划图动画")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(for: Screen.self) { screen in
                switch screen {
                case .editor:
                    EditorView(reel: reel)
                case .draw:
                    DrawView(demo: demo == .draw) { use($0) }
                case .motion:
                    MotionView(source: subject) { use($0) }
                }
            }
            .overlay {
                if importID != nil {
                    VStack(spacing: 14) {
                        ProgressView().controlSize(.large)
                        if livePhoto != nil {
                            Text("正在从实况照片挑帧").font(.subheadline).foregroundStyle(ink)
                        }
                        Button("取消", action: cancelImport).paperButton()
                    }
                    .padding(24).paperCard(radius: 22)
                }
            }
            .alert(trouble ?? "", isPresented: Binding(get: { trouble != nil }, set: { if !$0 { trouble = nil } })) {
                Button("好") {}
            }
            .onChange(of: video) { _, item in
                if let item { startImport(.video(item)) }
            }
            .onChange(of: livePhoto) { _, item in
                if let item { startImport(.live(item)) }
            }
            .onChange(of: single) { _, item in
                if let item { startImport(.single(item)) }
            }
            .onChange(of: photos) { _, items in
                if !items.isEmpty { startImport(.photos(items)) }
            }
            .onDisappear(perform: cancelImport)
        }
        .safeAreaInset(edge: .bottom) {
            if reel.saveFailed {
                HStack {
                    Text("无法确认改动是否已保存。请留在当前页面重试。")
                    Button("重试") { reel.retrySave() }.paperButton()
                }
                .font(.footnote).foregroundStyle(ink).padding(12).background(card)
            } else if reel.readFailed && path.isEmpty {
                Text("上一组没能完整读取，请勿删除原文件。")
                    .font(.footnote).foregroundStyle(ink).padding(12).background(card)
            }
        }
    }

    private func home(in size: CGSize) -> some View {
        let column = min(size.width, max(480, min(640, size.height * 0.58)))
        let inset = column * 102 / 1536
        let width = column - 2 * inset
        let gap = width * 0.04
        return ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 10) {
                        heading(width: width).fixedSize()
                        Spacer(minLength: 0)
                        livePicker.fixedSize()
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        heading(width: width)
                        livePicker
                    }
                }
                .foregroundStyle(ink)
                .padding(.horizontal, inset)
                .padding(.bottom, width * 0.065)

                if !artwork.frames.isEmpty {
                    FlipBook(artwork: artwork, width: width, inset: inset, active: path.isEmpty && importID == nil)
                }

                entryGrid(width: width, gap: gap)
                    .padding(.horizontal, inset)
                if !reel.frames.isEmpty, demo == nil {
                    NavigationLink(value: Screen.editor) {
                        Label("接着做上一组", systemImage: "clock.arrow.circlepath").frame(maxWidth: .infinity)
                    }
                    .paperButton()
                    .padding(.horizontal, inset)
                    .padding(.top, gap)
                }
            }
            .frame(width: column)
            .frame(maxWidth: .infinity)
            .padding(.top, min(32, max(12, (size.height - column * 1.6) * 0.24)))
            .padding(.bottom, 24)
        }
        .scrollBounceBehavior(.basedOnSize)
    }

    private func heading(width: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("划图动画")
                .font(.system(size: min(52, width * 0.114), weight: .heavy))
                .accessibilityAddTraits(.isHeader)
            Text("划得够快，就是动画")
                .font(.system(size: min(25, width * 0.06), weight: .semibold))
        }
        .lineLimit(1).minimumScaleFactor(0.75)
    }

    private var livePicker: some View {
        PhotosPicker(selection: $livePhoto, matching: .livePhotos, preferredItemEncoding: .current) {
            HStack(spacing: 6) {
                Image(systemName: "livephoto").accessibilityHidden(true)
                Text("实况照片")
            }
            .font(.subheadline.bold())
            .foregroundStyle(klein)
            .padding(.horizontal, 12).padding(.vertical, 8)
            .background(sun, in: Capsule())
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint("从一张实况照片自动挑出一组画面")
        .accessibilityIdentifier("livePhoto")
    }

    private func entryGrid(width: CGFloat, gap: CGFloat) -> some View {
        let tileWidth = (width - gap) / 2
        return VStack(spacing: gap) {
            HStack(spacing: gap) {
                PhotosPicker(selection: $video, matching: .videos) {
                    tile("视频做划图", artwork.video, width: tileWidth)
                }
                .accessibilityIdentifier("video")
                NavigationLink(value: Screen.draw) {
                    tile("自己画几张", artwork.draw, width: tileWidth)
                }
                .accessibilityIdentifier("draw")
            }
            HStack(spacing: gap) {
                PhotosPicker(selection: $single, matching: .images) {
                    tile("一张图动起来", artwork.single, width: tileWidth)
                }
                .accessibilityIdentifier("single")
                PhotosPicker(selection: $photos, maxSelectionCount: Reel.limit, selectionBehavior: .ordered, matching: .images) {
                    tile("照片拼划图", artwork.photos, width: tileWidth)
                }
                .accessibilityIdentifier("photos")
            }
        }
        .buttonStyle(.plain)
    }

    private func tile(_ title: LocalizedStringKey, _ icon: UIImage?, width: CGFloat) -> some View {
        let height = max(88, width * 0.57)
        return Text(title)
            .font(.system(size: min(22, max(15, width * 0.098)), weight: .bold))
            .foregroundStyle(ink)
            .lineLimit(1).minimumScaleFactor(0.72)
            .padding(.horizontal, width * 0.085)
            .padding(.top, height * 0.13)
            .frame(width: width, height: height, alignment: .topLeading)
            .overlay(alignment: .bottomTrailing) {
                if let icon {
                    Image(uiImage: icon).resizable().scaledToFit()
                        .frame(width: width * 0.36, height: height * 0.54, alignment: .bottomTrailing)
                        .shadow(color: .black.opacity(0.09), radius: 3, y: 3)
                        .padding(.trailing, width * 0.065)
                        .padding(.bottom, height * 0.1)
                        .accessibilityHidden(true)
                }
            }
            .paperCard(radius: min(24, width * 0.09))
            .contentShape(Rectangle())
    }

    private func use(_ frames: [UIImage]) {
        reel.replace(with: frames)
        path = [.editor]
    }

    private func startImport(_ selection: Selection) {
        guard path.isEmpty else { return }
        importTask?.cancel()
        let id = UUID()
        importID = id
        importTask = Task { @MainActor in
            defer { finishImport(id) }
            do {
                let output = try await selection.load()
                guard !Task.isCancelled, importID == id, path.isEmpty else { return }
                switch output {
                case .frames(let frames):
                    do {
                        try await reel.installImport(frames) { importID == id && path.isEmpty }
                    }
                    catch { throw Selection.Failure.save }
                    guard !Task.isCancelled, importID == id, path.isEmpty else { return }
                    path = [.editor]
                case .subject(let image):
                    subject = image
                    path = [.motion]
                }
            } catch {
                guard !Task.isCancelled, importID == id else { return }
                if path.isEmpty, let failure = error as? Selection.Failure { trouble = failure.message }
            }
        }
    }

    private func cancelImport() {
        guard let id = importID else { return }
        importTask?.cancel()
        finishImport(id)
    }

    private func finishImport(_ id: UUID) {
        guard importID == id else { return }
        importID = nil
        importTask = nil
        video = nil
        livePhoto = nil
        single = nil
        photos = []
    }
}
