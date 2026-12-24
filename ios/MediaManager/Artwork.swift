import SwiftUI

/// A poster or cover that takes the width it is given, or a stand-in when there isn't one.
struct Artwork: View {
    let id: String?
    let title: String
    let symbol: String
    /// 2:3 for posters, 1 for a square audiobook cover.
    var aspect: CGFloat = 2.0 / 3
    var radius: CGFloat = 10

    private var image: PlatformImage? { id.flatMap { Pictures.shared[$0] } }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        // A cover that isn't the frame's shape shows whole, over a blurred copy of itself. Each has an overlay of its own:
        // in one, the copy that fills the frame, larger than it, would set the size the whole one is fitted to.
        let fits = image.map { abs($0.size.width / $0.size.height - aspect) <= 0.02 } ?? true
        Rectangle().fill(.quaternary)
            .aspectRatio(aspect, contentMode: .fit)
            .overlay {
                if let image, !fits {
                    Image(platform: image).resizable().scaledToFill().blur(radius: 20, opaque: true).transition(.opacity)
                }
            }
            .overlay {
                if let image {
                    Image(platform: image).resizable().aspectRatio(contentMode: fits ? .fill : .fit).transition(.opacity)
                } else {
                    GeometryReader { space in
                        VStack(spacing: 6) {
                            Image(systemName: symbol).font(.system(size: space.size.width * 0.2, weight: .light))
                            if space.size.width >= 90 {
                                Text(title).font(.system(size: space.size.width * 0.09, weight: .semibold, design: .serif))
                                    .multilineTextAlignment(.center).lineLimit(4)
                            }
                        }
                        .foregroundStyle(.secondary)
                        .padding(10)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                    .transition(.opacity)
                }
            }
            .clipShape(shape)
            .overlay { shape.strokeBorder(.primary.opacity(0.08), lineWidth: 0.5) }
            .animation(Motion.appear, value: image != nil)
            .accessibilityHidden(true)
            .task(id: id) { if let id { await Pictures.shared.load(id) } }
    }
}
