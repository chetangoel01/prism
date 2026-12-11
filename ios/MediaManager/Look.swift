import SwiftUI

nonisolated func fileSize(_ bytes: Int) -> String { bytes.formatted(.byteCount(style: .file, spellsOutZero: false)) }
nonisolated func speed(_ bytes: Int) -> String { fileSize(bytes) + "/s" }

/// "1 hr 52 min".
nonisolated func length(_ seconds: Double) -> String {
    Duration.seconds(max(seconds, 60)).formatted(.units(allowed: [.hours, .minutes], width: .abbreviated))
}

/// Where to resume, if the person stopped part way. Jellyfin keeps no point near either end.
nonisolated func resumePoint(_ viewing: Viewing?) -> Double? {
    guard let viewing, viewing.position > 0, !viewing.played else { return nil }
    return viewing.position
}

/// "chi" as Chinese. Radarr's codes are three letters; an unknown one stays as it is.
nonisolated func languageNames(_ codes: [String]) -> String {
    codes.filter { $0 != "und" }
        .map { Locale.current.localizedString(forLanguageCode: $0) ?? $0.uppercased() }
        .joined(separator: ", ")
}

/// A shelf's title, which opens the whole list when there is one, as Apple's TV app does.
struct ShelfHeader<Destination: View>: View {
    let title: String
    /// What a tap does when it opens another tab rather than a page.
    var action: (() -> Void)?
    @ViewBuilder var destination: () -> Destination

    var body: some View {
        if let action {
            Button(action: action) { opens }.buttonStyle(.plain)
        } else if Destination.self == EmptyView.self {
            Text(title).font(.title2.bold())
                .lineLimit(1)
                .minimumScaleFactor(0.75)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal)
        } else {
            NavigationLink(destination: destination) { opens }.buttonStyle(.plain)
        }
    }

    private var opens: some View {
        HStack(spacing: 4) {
            Text(title).font(.title2.bold()).lineLimit(1).minimumScaleFactor(0.75)
            Image(systemName: "chevron.forward").font(.title3.weight(.semibold)).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal)
    }
}

extension ShelfHeader where Destination == EmptyView {
    init(_ title: String, action: (() -> Void)? = nil) { self.init(title: title, action: action) { EmptyView() } }
}

/// A row of posters or covers that scrolls sideways, each lined up with the page's margin.
struct Shelf<Content: View>: View {
    var spacing: CGFloat = 12
    /// The page's margin: wider on the iPad's tabs.
    var margin: CGFloat = 16
    @ViewBuilder var content: () -> Content

    var body: some View {
        ScrollView(.horizontal) {
            LazyHStack(alignment: .top, spacing: spacing) { content() }
                .scrollTargetLayout()
        }
        .scrollIndicators(.hidden)
        .scrollTargetBehavior(.viewAligned)
        .contentMargins(.horizontal, margin, for: .scrollContent)
    }
}

/// How far through something is, as a thin bar.
struct Progress: View {
    let fraction: Double
    var tint: Color = .primary

    var body: some View {
        Capsule().fill(.quaternary)
            .overlay(alignment: .leading) {
                GeometryReader { space in
                    Capsule().fill(tint.opacity(0.85)).frame(width: max(3, space.size.width * min(max(fraction, 0), 1)))
                }
            }
            .frame(height: 3)
            .accessibilityElement()
            .accessibilityValue(fraction.formatted(.percent.precision(.fractionLength(0))))
    }
}

/// A poster with its title under it, for grids and shelves.
struct PosterCell: View {
    let picture: String?
    let title: String
    let subtitle: String
    let symbol: String
    var progress: Double?
    var badge: String = ""
    var aspect: CGFloat = 2.0 / 3

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Artwork(id: picture, title: title, symbol: symbol, aspect: aspect)
                .overlay(alignment: .topTrailing) {
                    if !badge.isEmpty {
                        Text(badge).font(.caption2.weight(.bold)).padding(.horizontal, 5).padding(.vertical, 2)
                            .background(.ultraThinMaterial, in: .rect(cornerRadius: 4, style: .continuous))
                            .padding(6)
                    }
                }
            if let progress { Progress(fraction: progress).padding(.horizontal, 2) }
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.subheadline).lineLimit(1)
                if !subtitle.isEmpty {
                    Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }
        }
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
    }
}

/// Columns of posters that fill the width, three on an iPhone held upright.
struct PosterGrid<Content: View>: View {
    var minimum: CGFloat = 104
    @ViewBuilder var content: () -> Content

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: minimum, maximum: 200), spacing: 12, alignment: .top)],
                  alignment: .leading, spacing: 22) { content() }
            .padding(.horizontal)
    }
}

/// What a screen shows when it has nothing, or when the server isn't answering.
struct EmptyScreen: View {
    let title: String
    let symbol: String
    let message: String
    var action: (String, () -> Void)?

    var body: some View {
        ContentUnavailableView {
            Label(title, systemImage: symbol)
        } description: {
            Text(message)
        } actions: {
            if let action { Button(action.0, action: action.1).buttonStyle(.glass) }
        }
    }
}

extension SearchFieldPlacement {
    /// Where Library and Books search: on iPad a field at the top, as the toolbar's magnifier would sit beside the
    /// Requests tab's own (the field takes the large title's place there), and where the system puts it on iPhone.
    static var shelf: SearchFieldPlacement {
        UIDevice.current.userInterfaceIdiom == .pad ? .navigationBarDrawer(displayMode: .always) : .automatic
    }
}

extension View {
    /// A Play button's label while the server is asked to start `playable`: the system's spinner in its place, at the
    /// same size, in the button's own text colour (`tint`). The player shows once the server answers (`Player.play`);
    /// meanwhile the other Play buttons are `.disabled(Player.shared.isBusy(besides:))`.
    func waitsToPlay(_ playable: Playable?, tint: Color = .black) -> some View {
        let isWaiting = Player.shared.isWaiting(for: playable)
        return opacity(isWaiting ? 0 : 1).overlay { if isWaiting { ProgressView().tint(tint) } }
    }

    /// A card or row whose tap plays `playable`, while that starts: the system's spinner over its picture, and the card
    /// disabled while another Play waits.
    func waitsToPlay(over playable: Playable) -> some View {
        overlay {
            if Player.shared.isWaiting(for: playable) {
                ProgressView().controlSize(.large).tint(.white).padding(12).background(.black.opacity(0.45), in: .circle)
            }
        }
        .disabled(Player.shared.isBusy(besides: playable))
    }

    /// The bar over a title's page on the phone, whose picture (`hasPicture`) runs up under it: nothing over the picture,
    /// then, once the header has scrolled under the bar, a solid bar with the title in it, so the words going under it
    /// don't show through, as they do through the edge effect. Goes on the page's ScrollView.
    func heroBar(_ title: String, hasPicture: Bool) -> some View { modifier(HeroBar(title: title, hasPicture: hasPicture)) }
}

private struct HeroBar: ViewModifier {
    let title: String
    let hasPicture: Bool
    @State private var isScrolled = false
    @Environment(\.horizontalSizeClass) private var sizeClass

    func body(content: Content) -> some View {
        content
            // Once the backdrop's title has gone under the bar, so the title never shows twice. The backdrop is 4:3, or
            // 16:9 at regular width, as HeroHeader draws it; a poster's header is about as tall.
            .onScrollGeometryChange(for: Bool.self) { geometry in
                let backdrop = min(geometry.containerSize.width * (sizeClass == .regular ? 9.0 / 16 : 3.0 / 4), 640)
                return geometry.contentOffset.y + geometry.contentInsets.top > backdrop - 40
            } action: { _, now in isScrolled = now }
            .ignoresSafeArea(edges: hasPicture ? .top : [])
            .navigationTitle(isScrolled ? title : "")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(Color(.systemBackground), for: .navigationBar)
            .toolbarBackgroundVisibility(isScrolled ? .visible : hasPicture ? .hidden : .automatic, for: .navigationBar)
            .scrollEdgeEffectHidden(isScrolled, for: .top)
    }
}
