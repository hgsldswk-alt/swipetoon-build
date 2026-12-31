import SwiftUI

struct Pager: View {
    let pages: [UIImage]
    @Binding var page: Int
    var instantPaging = false

    private var shape: CGFloat {
        guard let first = pages.first, first.size.height > 0 else { return 0.75 }
        return first.size.width / first.size.height
    }

    private func bounded(_ index: Int) -> Int { max(0, min(index, pages.count - 1)) }

    @ViewBuilder private var pictures: some View {
        if instantPaging, !pages.isEmpty {
            Image(uiImage: pages[bounded(page)]).resizable().scaledToFit()
        } else {
            TabView(selection: Binding(get: { bounded(page) }, set: { page = bounded($0) })) {
                ForEach(pages.indices, id: \.self) { number in
                    Image(uiImage: pages[number]).resizable().scaledToFit().tag(number)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
        }
    }

    var body: some View {
        pictures
            .aspectRatio(shape, contentMode: .fit)
            .background(Color.white)
            .clipShape(RoundedRectangle(cornerRadius: 15, style: .continuous))
            .overlay(alignment: .bottomLeading) {
                if pages.count > 1 {
                    Text(verbatim: "\(bounded(page) + 1)/\(pages.count)")
                        .font(.subheadline.bold().monospacedDigit())
                        .foregroundStyle(klein)
                        .padding(.horizontal, 10).padding(.vertical, 5)
                        .background(.white.opacity(0.94), in: Capsule())
                        .padding(10)
                        .allowsHitTesting(false)
                        .accessibilityIdentifier("pageNumber")
                }
            }
            .padding(4)
            .paperCard(radius: 19)
    }
}
