import SwiftUI

/// Sizes for a 1920 by 1080 point screen, as tvOS lays every TV out.
enum TVLook {
    static let width: CGFloat = 1920
    static let margin: CGFloat = 80
    static let poster: CGFloat = 250
    static let wide: CGFloat = 480
    static let gap: CGFloat = 48
}

/// A row of cards under its title, scrolling sideways, as Apple's TV app has them.
struct Shelf<Content: View>: View {
    let title: String
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            Text(title).font(.title3.bold()).padding(.horizontal, TVLook.margin)
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: TVLook.gap) { content }
                    .padding(.horizontal, TVLook.margin)
                    .padding(.vertical, 30)
            }
            .scrollClipDisabled()
        }
        .focusSection()
    }
}

/// A poster that lifts when focused, with its title under it.
struct PosterCard: View {
    let picture: String?
    let title: String
    var subtitle = ""
    var symbol = "film"

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Artwork(id: picture, title: title, symbol: symbol, radius: 12)
                .hoverEffect(.highlight)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.caption).lineLimit(1)
                if !subtitle.isEmpty { Text(subtitle).font(.caption2).foregroundStyle(.secondary).lineLimit(1) }
            }
        }
        .frame(width: TVLook.poster)
    }
}

/// A 16:9 picture that lifts when focused: a backdrop or an episode's still, with how far along it is.
struct WideCard: View {
    let picture: String?
    let title: String
    var subtitle = ""
    var progress: Double?
    var width = TVLook.wide

    private var image: UIImage? { picture.flatMap { Pictures.shared[$0] } }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            ZStack(alignment: .bottom) {
                Rectangle().fill(.quaternary)
                if let image { Image(uiImage: image).resizable().scaledToFill().transition(.opacity) }
                if let progress {
                    ZStack(alignment: .leading) {
                        Capsule().fill(.white.opacity(0.35))
                        Capsule().fill(.white).frame(width: max(width * 0.86 * min(progress, 1), 8))
                    }
                    .frame(width: width * 0.86, height: 6)
                    .padding(.bottom, 16)
                    .shadow(radius: 4)
                }
            }
            .frame(width: width, height: width * 9 / 16)
            .clipShape(.rect(cornerRadius: 12, style: .continuous))
            .hoverEffect(.highlight)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.caption).lineLimit(1)
                if !subtitle.isEmpty { Text(subtitle).font(.caption2).foregroundStyle(.secondary).lineLimit(2) }
            }
        }
        .frame(width: width, alignment: .leading)
        .animation(.easeOut(duration: 0.2), value: image != nil)
        .task(id: picture) { if let picture { await Pictures.shared.load(picture) } }
    }
}

/// A backdrop from edge to edge behind the top of a page, darker to the left for the words over it, and fading into
/// the page below.
struct Backdrop: View {
    let backdrop: String?

    private var wide: String? { backdrop.map { "wide:" + $0 } }
    private var image: UIImage? { wide.flatMap { Pictures.shared[$0] } }

    var body: some View {
        ZStack {
            if let image {
                Image(uiImage: image).resizable().scaledToFill().transition(.opacity)
            }
            LinearGradient(colors: [.black.opacity(0.8), .black.opacity(0.3), .clear], startPoint: .leading, endPoint: .trailing)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipped()
        .mask { LinearGradient(stops: [.init(color: .black, location: 0.55), .init(color: .clear, location: 1)], startPoint: .top, endPoint: .bottom) }
        .animation(.easeOut(duration: 0.3), value: image != nil)
        .task(id: wide) { if let wide { await Pictures.shared.load(wide) } }
    }
}

/// A title's logo where it has one, else its name, large.
struct TitleMark: View {
    let logo: String?
    let title: String

    var body: some View {
        if let image = logo.flatMap({ Pictures.shared[$0] }) {
            Image(uiImage: image).resizable().scaledToFit().frame(maxWidth: 640, maxHeight: 220, alignment: .bottomLeading)
        } else {
            Text(title).font(.system(size: 76, weight: .bold)).lineLimit(2).minimumScaleFactor(0.6)
                .task(id: logo) { if let logo { await Pictures.shared.load(logo) } }
        }
    }
}

/// "2024 · Drama · 2 hr 6 min · 4K Dolby Vision".
func facts(_ parts: [String]) -> String { parts.filter { !$0.isEmpty }.joined(separator: " · ") }

extension View {
    /// Opens a movie's or a show's page from any card that names one.
    func libraryDestinations() -> some View {
        navigationDestination(for: Library.Movie.self) { MoviePage(movie: $0).screenWide() }
            .navigationDestination(for: Library.Show.self) { ShowPage(show: $0).screenWide() }
    }

    /// A page opened in a tab: as wide as the screen. Beside the sidebar, tvOS otherwise draws a page opened in some
    /// tabs only as wide as its content asks, against the right edge, with the tab's own background left of it.
    func screenWide() -> some View {
        frame(minWidth: TVLook.width, maxWidth: .infinity)
    }
}
