import SwiftUI
import PhotoSlimCore

struct ThumbnailView: View {
    let id: String
    let side: CGFloat
    @EnvironmentObject var env: AppEnvironment
    @State private var image: CGImage?

    var body: some View {
        ZStack {
            Color(.gray).opacity(0.15)
            if let image { Image(decorative: image, scale: 1).resizable().scaledToFill() }
        }
        .frame(width: side, height: side)
        .clipped()
        .task(id: id) {
            image = await env.thumbnails.image(for: id, side: side * 3)
        }
    }
}
