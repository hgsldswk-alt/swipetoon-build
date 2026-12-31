import SwiftUI

@main
struct SwipeToonApp: App {
    private let demo = Demo.fromArguments()
    @State private var launch: (artwork: HomeArtwork, reel: Reel)?

    var body: some Scene {
        WindowGroup {
            Group {
                if let launch {
                    HomeView(artwork: launch.artwork, reel: launch.reel, demo: demo)
                } else {
                    ProgressView()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(paper.ignoresSafeArea())
                        .task {
                            let artwork = await HomeArtwork.preload()
                            guard !Task.isCancelled else { return }
                            let reel: Reel
                            if demo == nil {
                                reel = await Reel.openLastSet()
                            } else {
                                reel = Reel(frames: artwork.frames)
                            }
                            if !Task.isCancelled { launch = (artwork, reel) }
                        }
                }
            }
            .tint(ink)
        }
    }
}
