import SwiftUI

nonisolated func fileSize(_ bytes: Int) -> String { bytes.formatted(.byteCount(style: .file, spellsOutZero: false)) }
nonisolated func speed(_ bytes: Int) -> String { fileSize(bytes) + "/s" }

/// "1 hr 52 min", to the nearest minute and at least one. What is left of something is `timeLeft`.
nonisolated func length(_ seconds: Double) -> String { runtime(max(1, Int((seconds / 60).rounded()))) }

/// Where to resume, if the person stopped part way. Jellyfin keeps no point near either end.
nonisolated func resumePoint(_ viewing: Viewing?) -> Double? {
    guard let viewing, viewing.position > 0, !viewing.played else { return nil }
    return viewing.position
}

nonisolated extension Color {
    /// Words about a problem: a request declined, a download that failed. Orange, but much darker in light, to read on
    /// white. A sign, a dot or a swipe button is plain orange.
    static let amber = Color(UIColor { traits in
        traits.userInterfaceStyle == .dark ? .systemOrange : UIColor(red: 0.59, green: 0.31, blue: 0, alpha: 1)
    })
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
                .pageMargins()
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
        .pageMargins()
    }
}

extension ShelfHeader where Destination == EmptyView {
    init(_ title: String, action: (() -> Void)? = nil) { self.init(title: title, action: action) { EmptyView() } }
}

/// A row of posters or covers that scrolls sideways, each lined up with the page's margin.
struct Shelf<Content: View>: View {
    var spacing: CGFloat = 12
    /// Where it isn't the page's own (`pageMargin`): wider on the iPad's tabs.
    var margin: CGFloat?
    @ViewBuilder var content: () -> Content
    @Environment(\.pageMargin) private var pageMargin

    var body: some View {
        ScrollView(.horizontal) {
            LazyHStack(alignment: .top, spacing: spacing) { content() }
                .scrollTargetLayout()
        }
        .scrollIndicators(.hidden)
        .scrollTargetBehavior(.viewAligned)
        .contentMargins(.horizontal, margin ?? pageMargin, for: .scrollContent)
        .environment(\.isInRow, true)
    }
}

extension EnvironmentValues {
    /// Inside a row that scrolls sideways (Shelf), rather than a grid.
    @Entry var isInRow = false
    /// How far a page keeps from the sides (`followsSystemMargin`).
    @Entry var pageMargin: CGFloat = 16
}

extension View {
    /// Keeps this from the sides by the page's margin, or on one of the iPad's pages by theirs.
    func pageMargins(pad: Bool = false) -> some View { modifier(PageMargins(isPad: pad)) }

    /// The margin for the pages in here is the system's own, which is wider on a Plus or a Pro Max, so that a page lines
    /// up with the name, the search field and the buttons in its bar.
    func followsSystemMargin() -> some View { modifier(SystemMargin()) }
}

private struct PageMargins: ViewModifier {
    let isPad: Bool
    @Environment(\.pageMargin) private var margin

    func body(content: Content) -> some View { content.padding(.horizontal, isPad ? PadLook.page : margin) }
}

private struct SystemMargin: ViewModifier {
    @State private var margin: CGFloat = 16

    func body(content: Content) -> some View {
        content
            .environment(\.pageMargin, margin)
            // Read again when the phone turns or the window changes its size.
            .onGeometryChange(for: CGSize.self) { $0.size } action: { _ in
                let window = UIApplication.shared.connectedScenes.lazy.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first
                margin = window?.rootViewController?.systemMinimumLayoutMargins.leading ?? 16
            }
    }
}

/// The name under a poster, on a second line where it needs one, and the line under it. In a row every poster keeps the
/// room for all of them, whatever it says: a lazy row is as tall as its first, and shrinks the poster of a taller one.
struct PosterWords: View {
    let title: String
    let note: String
    /// One under a wide picture, which has the room.
    var titleLines = 2
    var titleFont = Font.subheadline
    var noteFont = Font.caption
    var spacing: CGFloat = 1
    @Environment(\.isInRow) private var isInRow
    @Environment(\.dynamicTypeSize) private var size

    var body: some View {
        if isInRow {
            // Larger text needs a second line for the note too.
            let noteLines = size > .xLarge ? 2 : 1
            ZStack(alignment: .topLeading) {
                VStack(alignment: .leading, spacing: spacing) {
                    Text(verbatim: " ").font(titleFont).lineLimit(titleLines, reservesSpace: true)
                    Text(verbatim: " ").font(noteFont).lineLimit(noteLines, reservesSpace: true)
                }
                .hidden()
                .accessibilityHidden(true)
                words(noteLines)
            }
        } else {
            words(2)
        }
    }

    private func words(_ noteLines: Int) -> some View {
        VStack(alignment: .leading, spacing: spacing) {
            Text(title).font(titleFont).lineLimit(titleLines)
            if !note.isEmpty { Facts(note).font(noteFont).foregroundStyle(.secondary).lineLimit(noteLines) }
        }
        .multilineTextAlignment(.leading)
    }
}

extension View {
    /// This wide in a row, and a quarter wider at the largest text sizes: two posters across an iPhone, with names that
    /// can be read.
    func posterWidth(_ width: CGFloat) -> some View { modifier(PosterWidth(width: width)) }
}

private struct PosterWidth: ViewModifier {
    let width: CGFloat
    @Environment(\.dynamicTypeSize) private var size

    func body(content: Content) -> some View { content.frame(width: size.isAccessibilitySize ? width * 1.25 : width) }
}

/// A row that opens some way along, and goes there when that changes: a season's, at the next episode.
private struct OpensAlong: ViewModifier {
    let start: CGFloat
    @State private var position: ScrollPosition
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(start: CGFloat) {
        self.start = start
        _position = State(initialValue: start > 0 ? ScrollPosition(x: start) : ScrollPosition(edge: .leading))
    }

    func body(content: Content) -> some View {
        content
            .scrollPosition($position)
            .onChange(of: start) { withAnimation(reduceMotion ? nil : Motion.layout) { position.scrollTo(x: start) } }
    }
}

extension View {
    /// Opens the row inside this far along, in points.
    func opens(along start: CGFloat) -> some View { modifier(OpensAlong(start: start)) }
}

/// How far through something is, as a thin bar. VoiceOver says its name and how far: "Listened, 28%".
struct Progress: View {
    let fraction: Double
    var tint: Color = .primary
    var name = "Progress"

    var body: some View {
        Capsule().fill(.quaternary)
            .overlay(alignment: .leading) {
                GeometryReader { space in
                    Capsule().fill(tint.opacity(0.85)).frame(width: max(3, space.size.width * min(max(fraction, 0), 1)))
                }
            }
            .frame(height: 3)
            .accessibilityElement()
            .accessibilityLabel(name)
            .accessibilityValue(fraction.formatted(.percent.precision(.fractionLength(0))))
    }
}

/// A poster with its title under it, for grids and shelves, and how far the person got across its foot.
struct PosterCell: View {
    let picture: String?
    let title: String
    let subtitle: String
    let symbol: String
    var progress: Double?
    var isWatched = false
    var badge: String = ""
    var aspect: CGFloat = 2.0 / 3

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Artwork(id: picture, title: title, symbol: symbol, aspect: aspect)
                .overlay(alignment: .bottom) { if let progress { PictureBar(fraction: progress, radius: 10) } }
                .overlay(alignment: .topTrailing) {
                    HStack(spacing: 4) {
                        if !badge.isEmpty {
                            Text(badge).font(.caption2.weight(.bold)).padding(.horizontal, 5).padding(.vertical, 2)
                                .background(.ultraThinMaterial, in: .rect(cornerRadius: 4, style: .continuous))
                        }
                        if isWatched { WatchedTick() }
                    }
                    .padding(6)
                }
            PosterWords(title: title, note: subtitle)
        }
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
    }
}

/// Columns of posters that fill the width: three on an iPhone held upright, and two at the largest text sizes, whose
/// names three would cut off.
struct PosterGrid<Content: View>: View {
    @ViewBuilder var content: () -> Content
    @Environment(\.dynamicTypeSize) private var size

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: size.isAccessibilitySize ? 150 : 104, maximum: 200), spacing: 12, alignment: .top)],
                  alignment: .leading, spacing: 22) { content() }
            .pageMargins()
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
            if !message.isEmpty { Text(message) }
        } actions: {
            if let action { Button(action.0, action: action.1).buttonStyle(.glass) }
        }
    }
}

extension EmptyScreen {
    /// A page whose service doesn't answer, with nothing kept from before, and the way to Settings, where it can be
    /// started again. The server says so in its reply, or in a refusal that begins with the service's name. Any other
    /// `failure` is about the server itself, and says nothing of the service.
    init(notAnswering product: String, failure: String?, store: Store) {
        let why = failure.flatMap { $0.hasPrefix(product) ? nil : $0 }
        self.init(title: why == nil ? "\(product) Isn’t Answering" : "Couldn’t Load", symbol: "exclamationmark.triangle",
                  message: why ?? "Check it in Settings.", action: ("Open Settings", { store.follow(.server) }))
    }
}

extension Binding {
    /// Whether it holds `item`, for a question on the one row or card that asked it. The question closing lets it go.
    func holds<Item: Identifiable>(_ item: Item) -> Binding<Bool> where Value == Item? {
        Binding<Bool>(get: { wrappedValue?.id == item.id }, set: { if !$0 { wrappedValue = nil } })
    }
}

extension View {
    /// Inside a button's label: a symbol or a short word that takes a tap as far as Apple's 44 points each way, drawn no
    /// larger. A frame around the button instead would leave the taps to the symbol alone.
    func takesTaps(width: CGFloat = 44, height: CGFloat = 44) -> some View {
        frame(width: width, height: height).contentShape(.rect)
    }

    /// For a symbol with a set room, a button's circle or the start of a row: it grows with the text only as far as that
    /// holds it, not over the words beside it.
    func keepsToItsRoom() -> some View { dynamicTypeSize(...DynamicTypeSize.xxxLarge) }
}

/// The + on a poster or at a row's end that asks for its title at once: a circle 32 points across, and taps count as far
/// as 6 points outside it.
struct AddButton: View {
    /// What VoiceOver says: "Request Dune".
    let label: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "plus").font(.subheadline.weight(.bold)).keepsToItsRoom().takesTaps()
        }
        .buttonStyle(.plain)
        .padding(-6)
        .glassEffect(.regular.interactive(), in: .circle)
        .accessibilityLabel(label)
    }
}

/// An overview or a book's description on the iPhone: four lines (`lines`), with More for the rest.
struct Overview: View {
    let text: String
    var lines = 4

    var body: some View {
        FoldedText(text: text, lines: lines, tint: .accentColor).font(.body).frame(maxWidth: .infinity, alignment: .leading)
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

    /// What a page scrolls, as wide as the page with nothing in it too: a scroll view is as wide as what it scrolls, and
    /// so is the message laid over it, which then isn't there at all.
    func fillsPage() -> some View { frame(maxWidth: .infinity, alignment: .leading) }

    /// The bar over a title's page on the phone, whose picture (`hasPicture`) runs up under it: nothing over the picture,
    /// then, once the header has scrolled under the bar, a solid bar with the title in it, so the words going under it
    /// don't show through, as they do through the edge effect. Goes on the page's ScrollView.
    func heroBar(_ title: String, hasPicture: Bool) -> some View { modifier(HeroBar(title: title, hasPicture: hasPicture)) }

    /// The bar over a page that says its own name, whose foot is this far down it: the bar says the name only once the
    /// page's own has gone up under it, so it never shows twice. `solid`, the page's colour, keeps what goes under the
    /// bar from showing through behind its buttons, as on a title's page. Goes on the page's scroll view or list.
    func nameInBar(_ title: String, after foot: CGFloat, solid: Color? = nil) -> some View {
        modifier(NameInBar(title: title, foot: foot, solid: solid))
    }
}

extension TabContent {
    /// Downloads' mark while something on it needs the person: a red dot, as on the Mac's tabs, however many there are,
    /// which VoiceOver says. It is the system's own badge, with a space for its words. In the iPad's sidebar, where a
    /// badge is grey words at the row's end and a space is nothing, it is how many (`counted`).
    func needsYou(_ problems: [Problem], counted: Bool = false) -> some TabContent<TabValue> {
        let needs = problems.count(where: \.badges)
        return badge(needs > 0 ? Text(counted ? "\(needs)" : " ") : nil)
            .accessibilityValue(Text(needs == 1 ? "1 needs attention" : "\(needs) need attention"), isEnabled: needs > 0)
    }
}

private struct NameInBar: ViewModifier {
    let title: String
    let foot: CGFloat
    let solid: Color?
    @State private var isPast = false

    func body(content: Content) -> some View {
        let named = content
            .onScrollGeometryChange(for: Bool.self) { $0.contentOffset.y + $0.contentInsets.top > foot } action: { isPast = $1 }
            .navigationTitle(isPast ? title : "")
            .navigationBarTitleDisplayMode(.inline)
        if let solid {
            named
                .toolbarBackground(solid, for: .navigationBar)
                .toolbarBackgroundVisibility(isPast ? .visible : .automatic, for: .navigationBar)
                .scrollEdgeEffectHidden(isPast, for: .top)
        } else {
            named
        }
    }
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
