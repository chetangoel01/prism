import SwiftUI

/// The app's icon at the top of its first screens, light or dark with the device: drawn from the shapes and the colours of
/// AppIcon.icon, which iOS has no way to ask for. Shared by the Mac, iPhone and iPad.
struct AppMark: View {
    var size: CGFloat = 72
    @Environment(\.colorScheme) private var scheme

    /// Its three triangles, the one behind first: each by its corners before they are rounded, in the icon's 1,024 points.
    private static let fan: [(color: Color, corners: [CGPoint])] = [
        (Color(red: 0.46, green: 0.39, blue: 0.96), [CGPoint(x: 180, y: 291), CGPoint(x: 761, y: 205), CGPoint(x: 537, y: 748)]),
        (Color(red: 0.91, green: 0.36, blue: 0.49), [CGPoint(x: 266, y: 250), CGPoint(x: 843, y: 358), CGPoint(x: 455, y: 798)]),
        (Color(red: 0.95, green: 0.70, blue: 0.33), [CGPoint(x: 362, y: 239), CGPoint(x: 872, y: 529), CGPoint(x: 362, y: 819)]),
    ]

    var body: some View {
        let isDark = scheme == .dark
        let tile = RoundedRectangle(cornerRadius: size * 0.225, style: .continuous)
        let page = isDark ? [Color(red: 0.11, green: 0.13, blue: 0.28), Color(red: 0.03, green: 0.04, blue: 0.08)]
            : [Color(red: 0.97, green: 0.97, blue: 0.98), Color(red: 0.85, green: 0.855, blue: 0.9)]
        tile.fill(LinearGradient(colors: page, startPoint: .top, endPoint: .bottom))
            .overlay {
                ForEach(Self.fan.indices, id: \.self) { n in
                    triangle(Self.fan[n].corners)
                        .fill(Self.fan[n].color.opacity(0.94))
                        .shadow(color: .black.opacity(isDark ? 0.4 : 0.2), radius: size * 0.02, y: size * 0.012)
                }
            }
            .overlay { tile.strokeBorder(.white.opacity(isDark ? 0.14 : 0.9), lineWidth: 1) }
            .frame(width: size, height: size)
            .shadow(color: .black.opacity(isDark ? 0.5 : 0.22), radius: size * 0.14, y: size * 0.07)
            .accessibilityHidden(true)
    }

    private func triangle(_ corners: [CGPoint]) -> Path {
        Path { path in
            // From the middle of its last side, so the first corner is rounded as the others are.
            path.move(to: CGPoint(x: (corners[2].x + corners[0].x) / 2, y: (corners[2].y + corners[0].y) / 2))
            for n in 0..<3 { path.addArc(tangent1End: corners[n], tangent2End: corners[(n + 1) % 3], radius: 74) }
            path.closeSubpath()
        }
        .applying(CGAffineTransform(scaleX: size / 1024, y: size / 1024))
    }
}

/// What Prism says about itself, and the credit each site it shows details or pictures from asks for: on the iPhone's
/// and iPad's Settings → About Prism, and the Mac's About Prism window.
enum About {
    static let privacyPolicy = URL(string: "https://github.com/chetangoel01/prism/blob/main/PRIVACY.md")!
    static let support = URL(string: "https://github.com/chetangoel01/prism/blob/main/SUPPORT.md")!
    static let sourceCode = URL(string: "https://github.com/chetangoel01/prism")!

    /// PRIVACY.md in one sentence.
    static let promise = "Prism has no accounts, analytics or tracking, and sends nothing to its makers. It talks to "
        + "your own server, and loads pictures from the sites below."

    /// "Version 0.1 (1)", from the app's Info.plist.
    static var version: String {
        let info = Bundle.main.infoDictionary ?? [:]
        let short = info["CFBundleShortVersionString"] as? String ?? "?"
        return "Version \(short) (\(info["CFBundleVersion"] as? String ?? "?"))"
    }

    struct Credit: Identifiable {
        let name: String
        let what: String
        let site: URL
        /// The sentence the site asks apps to show, word for word.
        var notice: String?
        var id: String { name }
    }

    static let credits = [
        Credit(name: "TMDB", what: "Movie and show details, posters and backdrops.",
               site: URL(string: "https://www.themoviedb.org")!,
               notice: "This product uses the TMDB API but is not endorsed or certified by TMDB."),
        Credit(name: "TheTVDB", what: "Show and episode pictures.", site: URL(string: "https://thetvdb.com")!),
        Credit(name: "Hardcover", what: "Book details, covers and ratings.", site: URL(string: "https://hardcover.app")!),
        Credit(name: "Open Library", what: "Book covers.", site: URL(string: "https://openlibrary.org")!),
    ]

    /// TMDB's own logo, unchanged (ios/MediaManager/TMDB.png, from themoviedb.org/about/logos-attribution), which its
    /// terms ask to show beside the notice, smaller than the app's own mark.
    static var tmdbLogo: Image? {
        #if canImport(UIKit)
        UIImage(named: "TMDB").map { Image(uiImage: $0) }
        #else
        NSImage(named: "TMDB").map { Image(nsImage: $0) }
        #endif
    }
}
