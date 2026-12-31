import SwiftUI
import UIKit

struct Stroke: Equatable, Codable {
    var points: [CGPoint]
    var pen: Int
    var width: CGFloat

    var color: UIColor { penColors.indices.contains(pen) ? penColors[pen] : penColors[0] }
}

enum Draft {
    static var home: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("draft.json")
    }

    static func load(from url: URL = Draft.home) throws -> [[Stroke]]? {
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return nil
        }
        let sheets = try JSONDecoder().decode([[Stroke]].self, from: data)
        guard (1...Reel.limit).contains(sheets.count) else { throw CocoaError(.fileReadCorruptFile) }
        return sheets
    }

    static func save(_ sheets: [[Stroke]], to url: URL = Draft.home) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(sheets).write(to: url, options: .atomic)
    }
}

let penColors: [UIColor] = [UIColor(red: 0.17, green: 0.13, blue: 0.21, alpha: 1), .systemRed, .systemOrange,
                            .systemGreen, .systemBlue, .systemPink].map {
    $0.resolvedColor(with: UITraitCollection(userInterfaceStyle: .light))
}

struct DrawView: View {
    private enum Exit { case back, finish }

    let done: ([UIImage]) -> Void
    private let keeps: Bool
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @State private var sheets: [[Stroke]] = []
    @State private var index = 0
    @State private var readFailed = false
    @State private var unsaved = false
    @State private var pendingExit: Exit?
    @GestureState private var drawing = false
    @State private var live: (page: Int, stroke: Stroke)?
    @State private var color = 0
    @State private var thick = false
    @State private var clearing = false

    init(demo: Bool = false, done: @escaping ([UIImage]) -> Void) {
        self.done = done
        keeps = !demo
    }

    private var drawn: [[Stroke]] { sheets.filter { !$0.isEmpty } }
    private var protectExit: Bool { unsaved }

    var body: some View {
        Group {
            if readFailed {
                VStack(spacing: 12) {
                    Text("草稿读不出来，原稿已保留").foregroundStyle(ink)
                    Button("重试", action: load).paperButton(primary: true)
                }
                .padding(20)
                .paperCard()
            } else if sheets.isEmpty {
                ProgressView().onAppear(perform: load)
            } else {
                board
            }
        }
        .frame(maxWidth: 580, maxHeight: .infinity)
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity)
        .background(paper)
        .navigationTitle("自己画几张")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        .toolbarBackground(paper, for: .navigationBar)
        .navigationBarBackButtonHidden(protectExit)
        .toolbar {
            if protectExit {
                ToolbarItem(placement: .topBarLeading) {
                    Button { requestExit(.back) } label: { Label("返回", systemImage: "chevron.backward") }
                }
            }
        }
        .alert("离开画板后，未保存的改动会丢失", isPresented: Binding(
            get: { pendingExit != nil }, set: { if !$0 { pendingExit = nil } }
        ), presenting: pendingExit) { exit in
            Button("重试", action: save)
            Button("仍然离开", role: .destructive) { leave(exit) }
            Button("取消", role: .cancel) {}
        }
        .onChange(of: drawing) { _, active in if !active { finishStroke() } }
        .onChange(of: scenePhase) { _, phase in if phase != .active { finishStroke() } }
        .onDisappear(perform: finishStroke)
    }

    private var board: some View {
        VStack(spacing: 12) {
            if unsaved {
                HStack {
                    Text("草稿未保存").foregroundStyle(.red)
                    Button("重试", action: save).paperButton().disabled(live != nil)
                }
            }
            sheetControls.disabled(live != nil)
            sheet.frame(maxHeight: .infinity)
            palette
            actions.disabled(live != nil)
        }
        .confirmationDialog("清空重画？", isPresented: $clearing, titleVisibility: .visible) {
            Button("清空", role: .destructive) {
                index = 0
                sheets = [[]]
                save()
            }
        }
    }

    private var sheetControls: some View {
        HStack(spacing: 0) {
            Button { index -= 1 } label: {
                Image(systemName: "chevron.left").frame(width: 44, height: 44)
            }
            .disabled(index == 0)
            Text("第\(index + 1)张，共\(sheets.count)张")
                .font(.subheadline.bold().monospacedDigit())
                .foregroundStyle(ink)
                .lineLimit(1).minimumScaleFactor(0.7)
                .frame(maxWidth: .infinity)
            Button { index += 1 } label: {
                Image(systemName: "chevron.right").frame(width: 44, height: 44)
            }
            .disabled(index >= sheets.count - 1)
            Divider().frame(height: 22)
            Button {
                _ = sheets[index].popLast()
                save()
            } label: {
                Label("撤销", systemImage: "arrow.uturn.backward").frame(width: 44, height: 44)
            }
            .disabled(sheets[index].isEmpty)
            Button { clearing = true } label: {
                Label("清空", systemImage: "trash").frame(width: 44, height: 44)
            }
            .disabled(sheets.count == 1 && sheets[0].isEmpty)
        }
        .labelStyle(.iconOnly)
        .font(.headline)
        .tint(ink)
        .padding(4)
        .paperCard()
    }

    private var sheet: some View {
        GeometryReader { geo in
            Canvas { context, size in
                if index > 0 { for stroke in sheets[index - 1] { paint(stroke, context, size, 0.18) } }
                for stroke in sheets[index] { paint(stroke, context, size, 1) }
                if let live, live.page == index { paint(live.stroke, context, size, 1) }
            }
            .background(Color.white)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .updating($drawing) { _, active, _ in active = true }
                .onChanged { value in
                    guard scenePhase == .active, geo.size.width > 0 else { return }
                    let point = CGPoint(x: value.location.x / geo.size.width, y: value.location.y / geo.size.width)
                    if live == nil {
                        live = (index, Stroke(points: [point], pen: color, width: thick ? 0.04 : 0.014))
                    } else {
                        live?.stroke.points.append(point)
                    }
                }
                .onEnded { _ in finishStroke() })
        }
        .aspectRatio(3.0 / 4.0, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: 16))
        .padding(4)
        .paperCard(radius: 20)
        .accessibilityIdentifier("sheet")
    }

    private var palette: some View {
        HStack(spacing: 0) {
            ForEach(penColors.indices, id: \.self) { number in
                Button { color = number } label: {
                    Circle()
                        .fill(Color(uiColor: penColors[number]))
                        .frame(width: 26, height: 26)
                        .padding(3)
                        .background(.white, in: Circle())
                        .overlay(Circle().stroke(color == number ? sun : Color.clear, lineWidth: 3))
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel(Text(verbatim: penColors[number].accessibilityName))
                .accessibilityAddTraits(color == number ? .isSelected : [])
            }
            Button { thick.toggle() } label: {
                Image(systemName: thick ? "circle.fill" : "circlebadge.fill")
                    .font(.title3)
                    .foregroundStyle(thick ? klein : ink)
                    .frame(width: 34, height: 34)
                    .background(thick ? sun : paper, in: Circle())
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityAddTraits(thick ? .isSelected : [])
        }
        .buttonStyle(.plain)
        .padding(4)
        .paperCard()
    }

    private var actions: some View {
        HStack(spacing: 8) {
            Button { add(copy: false) } label: {
                Text("空白一张").frame(maxWidth: .infinity)
            }
            .paperButton()
            .disabled(sheets.count >= Reel.limit)
            Button { add(copy: true) } label: {
                Text("照抄一张").frame(maxWidth: .infinity)
            }
            .paperButton()
            .disabled(sheets.count >= Reel.limit && (sheets[index].isEmpty || !sheets.contains(where: \.isEmpty)))
            .accessibilityIdentifier("copySheet")
            Button("做好了") { requestExit(.finish) }
                .paperButton(primary: true)
                .disabled(drawn.count < 2)
                .accessibilityIdentifier("done")
        }
    }

    private func load() {
        do {
            sheets = keeps ? (try Draft.load() ?? [[]]) : Demo.sheets
            index = sheets.count - 1
            readFailed = false
        } catch {
            readFailed = true
        }
    }

    private func save() {
        guard keeps, !readFailed, !sheets.isEmpty else { return }
        do {
            try Draft.save(sheets)
            unsaved = false
        } catch {
            unsaved = true
        }
    }

    private func finishStroke() {
        guard let line = live else { return }
        live = nil
        sheets[line.page].append(line.stroke)
        save()
    }

    private func requestExit(_ exit: Exit) {
        finishStroke()
        if unsaved { pendingExit = exit } else { leave(exit) }
    }

    private func leave(_ exit: Exit) {
        switch exit {
        case .back: dismiss()
        case .finish: done(drawn.map { SheetArt.render($0) })
        }
    }

    private func add(copy: Bool) {
        if sheets.count >= Reel.limit {
            guard copy, !sheets[index].isEmpty, let blank = sheets.firstIndex(where: \.isEmpty) else { return }
            sheets.remove(at: blank)
            if blank < index { index -= 1 }
        }
        sheets.insert(copy ? sheets[index] : [], at: index + 1)
        index += 1
        save()
    }

    private func paint(_ stroke: Stroke, _ context: GraphicsContext, _ size: CGSize, _ alpha: Double) {
        let points = stroke.points.map { CGPoint(x: $0.x * size.width, y: $0.y * size.width) }
        guard let first = points.first else { return }
        var path = Path()
        path.move(to: first)
        for point in points.dropFirst() { path.addLine(to: point) }
        if points.count == 1 { path.addLine(to: CGPoint(x: first.x + 0.1, y: first.y)) }
        context.stroke(path, with: .color(Color(uiColor: stroke.color).opacity(alpha)),
                       style: StrokeStyle(lineWidth: stroke.width * size.width, lineCap: .round, lineJoin: .round))
    }
}

enum SheetArt {
    static func render(_ strokes: [Stroke], width: CGFloat = 1080) -> UIImage {
        let size = CGSize(width: width, height: width * 4 / 3)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(size: size, format: format).image { context in
            UIColor.white.setFill()
            context.fill(CGRect(origin: .zero, size: size))
            for stroke in strokes {
                let points = stroke.points.map { CGPoint(x: $0.x * width, y: $0.y * width) }
                guard let first = points.first else { continue }
                let path = UIBezierPath()
                path.move(to: first)
                for point in points.dropFirst() { path.addLine(to: point) }
                if points.count == 1 { path.addLine(to: CGPoint(x: first.x + 0.5, y: first.y)) }
                path.lineWidth = stroke.width * width
                path.lineCapStyle = .round
                path.lineJoinStyle = .round
                stroke.color.setStroke()
                path.stroke()
            }
        }
    }
}
