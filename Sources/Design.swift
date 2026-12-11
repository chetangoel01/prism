import SwiftUI

/// The look every screen shares. Change a size or a motion here, not in a screen.
enum Look {
    /// Around a screen's content: 56 points, down to 28 in a narrow window.
    static var page: CGFloat { MainWindow.shared.margin }
    /// Between posters and cards.
    static let gap: CGFloat = 20
    /// Between sections.
    static let section: CGFloat = 40
    /// A poster on a shelf, and the narrowest one in a grid.
    static let poster: CGFloat = 144
    /// Between rows of posters.
    static let rowGap: CGFloat = 28
    static let cardRadius: CGFloat = 14
    /// The smallest the main window gets: the tabs and the server's capsule still fit in its toolbar.
    static let minWidth: CGFloat = 900
    static let minHeight: CGFloat = 520
    /// A surface over the page, such as a popover: white in light, a little lighter than the page in dark.
    static let raised = Color(nsColor: NSColor(name: "raised") { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? NSColor(srgbRed: 0.13, green: 0.13, blue: 0.14, alpha: 1) : .white
    })
    /// For a problem, and nothing else: a request declined, a download that failed. Darker in light, to read on white.
    static let amber = Color(nsColor: NSColor(name: "amber") { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? .systemOrange : NSColor(srgbRed: 0.72, green: 0.42, blue: 0, alpha: 1)
    })
    /// Behind every screen, and what a hero fades into at its foot: white, or nearly black.
    static let pageColor = Color(nsColor: NSColor(name: "page") { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? NSColor(srgbRed: 0.082, green: 0.082, blue: 0.086, alpha: 1) : .white
    })
}

/// The main window's width, and its page margin, which follows it: 56 points, down to 28 in a window about 900 wide.
@Observable final class MainWindow {
    static let shared = MainWindow()
    private(set) var width: CGFloat = 1280
    private(set) var margin: CGFloat = 56
    /// The toolbar's tabs, as wide as the system draws them, and the server's capsule with its words.
    var tabs: CGFloat = 540
    var server: CGFloat = 80

    static func margin(for width: CGFloat) -> CGFloat { min(max(28 + (width - 900) * 0.1, 28), 56).rounded() }
    func fit(_ width: CGFloat) {
        self.width = width
        margin = Self.margin(for: width)
    }
}

extension EnvironmentValues {
    /// True inside a `PosterGrid`, where a poster takes the width of its column.
    @Entry var postersFill = false
}

/// Rows of posters that fill the width: the posters grow until one more fits in a row.
struct PosterGrid<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: Look.poster), spacing: Look.gap, alignment: .top)], spacing: Look.rowGap) {
            content
        }
        .environment(\.postersFill, true)
    }
}

extension EnvironmentValues {
    /// False in a screen that is kept but is not the one on show.
    @Entry var isOnShow = true
}

extension View {
    /// Runs `action` when the screen comes on show, and again when `id` changes while it is. Stops it when the screen leaves.
    func whileOnShow<ID: Equatable>(id: ID, _ action: @escaping @MainActor () async -> Void) -> some View {
        modifier(WhileOnShow(id: id, action: action))
    }
}

private struct WhileOnShow<ID: Equatable>: ViewModifier {
    let id: ID
    let action: @MainActor () async -> Void
    @Environment(\.isOnShow) private var isOnShow

    private struct Run: Equatable { let id: ID, isOnShow: Bool }

    func body(content: Content) -> some View {
        content.task(id: Run(id: id, isOnShow: isOnShow)) { if isOnShow { await action() } }
    }
}

/// Motion is quick and never bounces. Scale and movement stop under Reduce Motion; fades stay.
/// Nothing animates in answer to a key press.
enum Motion {
    static let press = Animation.easeOut(duration: 0.12)
    static let hover = Animation.smooth(duration: 0.2)
    static let layout = Animation.smooth(duration: 0.3)
    static let appear = Animation.easeOut(duration: 0.2)
    static let progress = Animation.linear(duration: 0.4)
}

/// Shrinks a little the moment it is pressed.
struct Pressable: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.97 : 1)
            .opacity(configuration.isPressed ? 0.8 : 1)
            .animation(Motion.press, value: configuration.isPressed)
    }
}

/// The one main action in a place: a white capsule with black text, on a picture or on the page. `onPage`, on a page
/// with no picture behind it: black in light, white in dark.
struct PrimaryButton: ButtonStyle {
    var onPage = false
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 15, weight: .semibold))
            .foregroundStyle(onPage ? Look.pageColor : .black)
            .padding(.horizontal, 22)
            .frame(height: 44)
            .background(onPage ? Color(nsColor: .textColor) : .white, in: .capsule)     // Solid, where .primary is 85%.
            .shadow(color: .black.opacity(0.12), radius: 6, y: 2)
            .contentShape(.capsule)
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.97 : 1)
            .opacity(isEnabled ? (configuration.isPressed ? 0.85 : 1) : 0.4)
            .animation(Motion.press, value: configuration.isPressed)
    }
}

/// The one secondary action beside the main one: a glass capsule, or a glass circle for a symbol alone. Smaller in a
/// row of a list, such as a download's.
struct GlassButton: ButtonStyle {
    var round = false
    var height: CGFloat = 44
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: height < 44 ? 13 : 15, weight: .semibold))
            .padding(.horizontal, round ? 0 : height / 2)
            .frame(width: round ? height : nil, height: height)
            .contentShape(.capsule)
            .glassEffect(.regular.interactive(), in: .capsule)
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.97 : 1)
            .opacity(isEnabled ? 1 : 0.4)
            .animation(Motion.press, value: configuration.isPressed)
    }
}

/// The white circle in the middle of a poster or a card under the pointer: Play in the library, + in Discover.
struct HoverCircle: View {
    let title, symbol: String
    /// What it plays, for its spinner while that starts.
    var playable: Playable?
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 17, weight: .bold))
                .foregroundStyle(.black)
                .waitsToPlay(playable)
                .frame(width: 46, height: 46)
                .background(.white, in: .circle)
                .shadow(color: .black.opacity(0.25), radius: 8, y: 3)
                .contentShape(.circle)
        }
        .buttonStyle(Pressable())
        .disabled(playable != nil && Player.shared.isBusy(besides: playable))
        .help(title)
        .accessibilityLabel(title)
    }
}

extension View {
    /// A Play button's label while the server is asked to start `playable`: the system's spinner in its place, at the
    /// same size, on the button's white. The player opens once the server answers (`Player.play`); meanwhile the
    /// other Play buttons are `.disabled(Player.shared.isBusy(besides:))`.
    func waitsToPlay(_ playable: Playable?) -> some View {
        let isWaiting = Player.shared.isWaiting(for: playable)
        return opacity(isWaiting ? 0 : 1).overlay {
            if isWaiting { ProgressView().controlSize(.small).environment(\.colorScheme, .light) }
        }
    }
}

/// A quiet text link beside a section's title, such as See All: secondary text that darkens under the pointer.
struct QuietLink: ButtonStyle {
    var size: CGFloat = 13
    @State private var isHovered = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: size))
            .foregroundStyle(isHovered ? .primary : .secondary)
            .opacity(configuration.isPressed ? 0.6 : 1)
            .contentShape(.rect)
            .onHover { isHovered = $0 }
    }
}

struct SectionHeader: View {
    let title: String
    var count: Int?

    init(_ title: String, count: Int? = nil) { (self.title, self.count) = (title, count) }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(title).font(.system(size: 17, weight: .bold)).lineLimit(1)
            if let count { Text(count, format: .number).font(.system(size: 15)).foregroundStyle(.secondary).monospacedDigit() }
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }
}

/// A small round mark on a poster's corner.
struct Badge: View {
    let symbol: String
    var tint = Color.primary

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: 11, weight: .bold))
            .foregroundStyle(tint)
            .frame(width: 24, height: 24)
            .glassEffect(.regular, in: .circle)
    }
}

/// A round button that floats on a poster.
struct PosterButton: View {
    let title, symbol: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 13, weight: .semibold)).frame(width: 30, height: 30)
                .contentShape(.circle)
        }
        .buttonStyle(Pressable())
        .glassEffect(.regular.interactive(), in: .circle)
        .help(title)
        .accessibilityLabel(title)
    }
}

/// A poster with its title underneath. It lifts under the pointer and shows `actions` (one round button) in its middle.
struct PosterCard<Corner: View, Actions: View>: View {
    let picture: String?
    let symbol, title, subtitle: String
    /// What state it is in, on its own line under the subtitle.
    var note = ""
    var noteLines = 1
    /// False for a poster that does nothing when clicked.
    var lifts = true
    /// How far through the person is, as a thin bar across the foot of the poster.
    var progress: Double?
    /// A few words on the poster's foot, such as a book's number in its series.
    var tag = ""
    /// Takes the room of a two-line title and a subtitle whatever it says, so every poster in a lazy row is one height.
    var reservesLines = false
    @ViewBuilder var corner: Corner
    @ViewBuilder var actions: Actions

    @State private var isHovered = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.postersFill) private var fills

    var body: some View {
        let width = Look.poster
        VStack(alignment: .leading, spacing: 8) {
            Picture(id: picture, title: title, symbol: symbol, width: width, fills: fills)
                .overlay(alignment: .bottom) {
                    if let progress {
                        ThinBar(value: max(progress, 0.02)).environment(\.colorScheme, .dark).padding(.horizontal, 10).padding(.bottom, 9)
                    }
                }
                .overlay(alignment: .topTrailing) { corner.padding(6) }
                .overlay(alignment: .bottomLeading) {
                    if !tag.isEmpty {
                        Text(tag)
                            .font(.system(size: 12, weight: .semibold))
                            .monospacedDigit()
                            .padding(.horizontal, 8)
                            .frame(minWidth: 24, minHeight: 24)
                            .glassEffect(.regular, in: .capsule)
                            .padding(6)
                    }
                }
                .overlay {
                    if isHovered { actions.transition(.opacity) }
                }
                .shadow(color: .black.opacity(isHovered ? 0.32 : 0.14), radius: isHovered ? 16 : 4, y: isHovered ? 9 : 2)
                .scaleEffect(isHovered && !reduceMotion ? 1.04 : 1)
            if reservesLines {
                ZStack(alignment: .topLeading) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: " ").font(.system(size: 13, weight: .medium)).lineLimit(2, reservesSpace: true)
                        Text(verbatim: " ").font(.system(size: 12))
                    }
                    .hidden()
                    .accessibilityHidden(true)
                    words
                }
            } else {
                words
            }
        }
        .frame(width: fills ? nil : width, alignment: .leading)
        .frame(maxWidth: fills ? .infinity : nil, alignment: .leading)
        .contentShape(.rect)
        .onHover { isHovered = $0 && lifts }
        .animation(Motion.hover, value: isHovered)
        .accessibilityElement(children: .combine)
    }

    private var words: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.system(size: 13, weight: .medium)).lineLimit(2)
            if !subtitle.isEmpty {
                Text(starred: subtitle).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1).monospacedDigit()
            }
            if !note.isEmpty { Text(note).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(noteLines) }
        }
    }
}

extension PosterCard where Corner == EmptyView, Actions == EmptyView {
    init(picture: String?, symbol: String, title: String, subtitle: String, note: String = "", noteLines: Int = 1,
         lifts: Bool = true) {
        self.init(picture: picture, symbol: symbol, title: title, subtitle: subtitle, note: note, noteLines: noteLines,
                  lifts: lifts, corner: { EmptyView() }, actions: { EmptyView() })
    }
}

extension PosterCard where Actions == EmptyView {
    init(picture: String?, symbol: String, title: String, subtitle: String, note: String = "", noteLines: Int = 1,
         lifts: Bool = true, reservesLines: Bool = false, @ViewBuilder corner: () -> Corner) {
        self.init(picture: picture, symbol: symbol, title: title, subtitle: subtitle, note: note, noteLines: noteLines,
                  lifts: lifts, reservesLines: reservesLines, corner: corner, actions: { EmptyView() })
    }
}

/// A row of a long screen, built the first time it scrolls into view and then kept: the screen neither builds every
/// row at once nor, as a lazy stack does, lets rows go and builds them again on each trip down.
struct WhenSeen<Content: View>: View {
    @ViewBuilder var content: Content
    @State private var isSeen = false

    init(@ViewBuilder content: () -> Content) { self.content = content() }

    var body: some View {
        if isSeen {
            content
        } else {
            // About a row of posters' height, so the rows below come in one at a time.
            Color.clear.frame(height: 300).onScrollVisibilityChange(threshold: 0.01) { if $0 { isSeen = true } }
        }
    }
}

/// A titled row of posters that scrolls sideways. No scroll bar: under the pointer, arrows on its ends move it a
/// window's width at a time, as the TV app's rows do. A trackpad still swipes it.
struct Shelf<Header: View, Content: View>: View {
    @ViewBuilder var header: Header
    @ViewBuilder var content: Content
    /// Builds only the posters in view: More Like This, on a page that has to open within a frame. A lazy stack takes its
    /// height from its first poster, so the posters must all be one height (`PosterCard.reservesLines`).
    var lazy = false

    /// Where the row is scrolled to, how much of it is in view, and how wide all of it is. A row with a leading inset
    /// rests scrolled to less than zero; the offset here counts from where it rests, as `scrollTo(x:)` does.
    private struct Span: Equatable {
        var offset: CGFloat = 0, visible: CGFloat = 0, whole: CGFloat = 0
    }

    @State private var position = ScrollPosition(edge: .leading)
    @State private var span = Span()
    /// tests/screens.py: "arrows:on" shows the arrows without the pointer.
    @State private var isHovered = Preview.word("arrows") == "on"

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header.padding(.horizontal, Look.page)
            ScrollView(.horizontal) {
                Group {
                    if lazy { LazyHStack(alignment: .top, spacing: Look.gap) { content } } else { HStack(alignment: .top, spacing: Look.gap) { content } }
                }
                    .padding(.horizontal, Look.page)
                    .padding(.vertical, 14)     // Room for a lifted poster and its shadow.
            }
            .scrollIndicators(.never)
            .scrollPosition($position)
            .onScrollGeometryChange(for: Span.self) {
                Span(offset: $0.contentOffset.x + $0.contentInsets.leading, visible: $0.containerSize.width, whole: $0.contentSize.width)
            } action: { _, new in span = new }
            .overlay(alignment: .leading) { arrow(back: true) }
            .overlay(alignment: .trailing) { arrow(back: false) }
            .onHover { isHovered = $0 }
            .padding(.vertical, -14)
        }
    }

    /// Shown under the pointer while there is more of the row that way.
    private func arrow(back: Bool) -> some View {
        let more = back ? span.offset > 1 : span.offset + span.visible < span.whole - 1
        let shows = isHovered && more
        return Button { page(back: back) } label: {
            Image(systemName: back ? "chevron.left" : "chevron.right")
                .font(.system(size: 15, weight: .semibold))
                .frame(width: 36, height: 36)
                .contentShape(.circle)
        }
        .buttonStyle(Pressable())
        .glassEffect(.regular.interactive(), in: .circle)
        .padding(.horizontal, 10)
        .padding(.bottom, 30)     // Level with the pictures, above the names under them.
        .opacity(shows ? 1 : 0)
        .allowsHitTesting(shows)
        .animation(Motion.hover, value: shows)
        .help(back ? "Back" : "More")
        .accessibilityLabel(back ? "Scroll Back" : "Scroll Forward")
        .accessibilityHidden(!more)
    }

    /// A window's width less a poster, so the last one in view is still there to pick up from.
    private func page(back: Bool) {
        let step = max(span.visible - Look.poster - Look.gap * 2, Look.poster)
        let end = max(span.whole - span.visible, 0)
        let target = min(max(span.offset + (back ? -step : step), 0), end)
        withAnimation(Motion.layout) { position.scrollTo(x: target) }
    }
}

extension Shelf where Header == ShelfTitle {
    init(title: String, count: Int? = nil, more: (() -> Void)? = nil, lazy: Bool = false, @ViewBuilder content: () -> Content) {
        self.init(header: { ShelfTitle(title: title, count: count, more: more) }, content: content, lazy: lazy)
    }
}

/// A shelf's title, with See All on its right when there is more to see.
struct ShelfTitle: View {
    let title: String
    var count: Int?
    var more: (() -> Void)?

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            SectionHeader(title, count: count)
            Spacer()
            if let more { Button("See All", action: more).buttonStyle(QuietLink()) }
        }
    }
}

/// A quiet text menu, such as a page's filter or its order: secondary text and a small chevron.
struct QuietMenu<Content: View>: View {
    let title: String
    /// Darker while it narrows what is on show, as a filter set to something other than Any.
    var isSet = false
    @ViewBuilder var content: Content

    var body: some View {
        Menu { content } label: {
            HStack(spacing: 5) {
                Text(title)
                Image(systemName: "chevron.down").font(.system(size: 11, weight: .semibold)).accessibilityHidden(true)
            }
            .font(.system(size: 15))
            .foregroundStyle(isSet ? .primary : .secondary)
            .contentShape(.rect)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
    }
}

/// Views side by side, running onto the next line where the width runs out, as words do.
struct Flow: Layout {
    var spacing: CGFloat = 22
    var lineSpacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let lines = lines(subviews, width: proposal.width ?? .infinity)
        return CGSize(width: lines.map(\.width).max() ?? 0,
                      height: lines.map(\.height).reduce(0, +) + lineSpacing * CGFloat(max(lines.count - 1, 0)))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for line in lines(subviews, width: bounds.width) {
            var x = bounds.minX
            for index in line.views {
                subviews[index].place(at: CGPoint(x: x, y: y + line.height / 2), anchor: .leading, proposal: .unspecified)
                x += subviews[index].sizeThatFits(.unspecified).width + spacing
            }
            y += line.height + lineSpacing
        }
    }

    private func lines(_ subviews: Subviews, width: CGFloat) -> [(views: [Int], width: CGFloat, height: CGFloat)] {
        var lines: [(views: [Int], width: CGFloat, height: CGFloat)] = []
        for (index, subview) in subviews.enumerated() {
            let size = subview.sizeThatFits(.unspecified)
            if let last = lines.last, last.width + spacing + size.width <= width {
                lines[lines.count - 1] = (last.views + [index], last.width + spacing + size.width, max(last.height, size.height))
            } else {
                lines.append(([index], size.width, size.height))
            }
        }
        return lines
    }
}

/// A backdrop filling the top of a page under the toolbar, darker on the left under white words and fading into the
/// page at its foot. `content` stands on its lower left; the hero grows with it past `height`.
struct Hero<Content: View>: View {
    let backdrop: String?
    let height: CGFloat
    /// Below the content: a title page's rows start closer than Home's.
    var bottom: CGFloat = 48
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) { content }
            .environment(\.colorScheme, .dark)
            .padding(.horizontal, Look.page)
            .padding(.bottom, bottom)
            .padding(.top, 96)     // Clear of the toolbar when a short window makes the hero grow.
            .frame(maxWidth: .infinity, minHeight: height, alignment: .bottomLeading)
            .background {
                ZStack {
                    WideImage(id: backdrop.map { "wide:" + $0 })
                    LinearGradient(stops: [.init(color: .black.opacity(0.6), location: 0), .init(color: .black.opacity(0.25), location: 0.42),
                                           .init(color: .clear, location: 0.7)], startPoint: .leading, endPoint: .trailing)
                    LinearGradient(stops: [.init(color: Look.pageColor.opacity(0), location: 0.6), .init(color: Look.pageColor, location: 1)],
                                   startPoint: .top, endPoint: .bottom)
                }
                .padding(.bottom, -90)     // On under the start of the rows below.
                .stretchesOnPull()
            }
    }
}

/// A title's logo on a hero, or its name in large type when it has none. Nothing shows for the first moments the logo
/// is being asked for, so the name doesn't flash before it; a slow logo replaces the name.
struct HeroMark: View {
    let logo: String?
    let asking: Bool
    let title: String
    /// The most the logo takes: Home's is smaller than a title page's.
    var width: CGFloat = 380
    var height: CGFloat = 84
    @State private var settled = false

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            if let image = logo.flatMap({ Pictures.shared.images[$0] }) {
                Image(nsImage: image).resizable().scaledToFit()
                    .frame(maxWidth: width, maxHeight: height, alignment: .bottomLeading)
                    .transition(.opacity)
            } else if settled {
                Text(title).font(.system(size: 44, weight: .bold)).foregroundStyle(.white)
                    .lineLimit(2).minimumScaleFactor(0.6)
                    .frame(maxWidth: 560, alignment: .leading)
                    .transition(.opacity)
            }
        }
        .frame(minHeight: 84, alignment: .bottomLeading)
        .shadow(color: .black.opacity(0.3), radius: 10)
        .animation(Motion.appear, value: settled)
        .animation(Motion.appear, value: logo.flatMap { Pictures.shared.images[$0] } != nil)
        .accessibilityElement()
        .accessibilityLabel(title)
        .accessibilityAddTraits(.isHeader)
        .task(id: [logo ?? "", String(asking)]) {
            settled = false
            guard !asking else { return }
            if let logo {
                // The logo, or two seconds, whichever comes first.
                await withTaskGroup(of: Void.self) { group in
                    group.addTask { await Pictures.shared.load(logo) }
                    group.addTask { try? await Task.sleep(for: .seconds(2)) }
                    await group.next()
                    group.cancelAll()
                }
            }
            settled = true
        }
    }
}

/// A title on its backdrop at 16:9, as wide as two posters and the gap between them, with its name and a note under it.
/// Without a backdrop, its poster shows whole on a blurred copy of itself.
struct WideCard<Corner: View, Actions: View>: View {
    let backdrop, poster: String?
    let symbol, title: String
    var note = ""
    /// A second line under the note, as what the server is doing to a download on its way.
    var detail = ""
    /// How far it has come, as a thin bar across its foot.
    var progress: Double?
    @ViewBuilder var corner: Corner
    /// One round button in its middle, shown under the pointer.
    @ViewBuilder var actions: Actions

    @State private var isHovered = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static var width: CGFloat { Look.poster * 2 + Look.gap }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        VStack(alignment: .leading, spacing: 8) {
            Group {
                if let backdrop {
                    WideImage(id: "wide:" + backdrop)
                } else {
                    WideImage(id: poster).blur(radius: 24, opaque: true)
                        .overlay {
                            Picture(id: poster, title: title, symbol: symbol, width: Self.width * 9 / 16 * 0.85 * 2 / 3)
                                .shadow(color: .black.opacity(0.3), radius: 8, y: 4)
                        }
                }
            }
            .aspectRatio(16.0 / 9, contentMode: .fit)
            .overlay(alignment: .bottom) {
                if let progress {
                    ThinBar(value: max(progress, 0.02)).environment(\.colorScheme, .dark).padding(.horizontal, 12).padding(.bottom, 10)
                }
            }
            .clipShape(shape)
            .overlay { shape.strokeBorder(.primary.opacity(0.1), lineWidth: 0.5) }
            .overlay(alignment: .topTrailing) { corner.padding(6) }
            .overlay {
                if isHovered { actions.transition(.opacity) }
            }
            .shadow(color: .black.opacity(isHovered ? 0.3 : 0.16), radius: isHovered ? 12 : 4, y: isHovered ? 7 : 2)
            .scaleEffect(isHovered && !reduceMotion ? 1.03 : 1)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.callout.weight(.medium)).lineLimit(1)
                if !note.isEmpty { Text(note).font(.caption).foregroundStyle(.secondary).lineLimit(1).monospacedDigit() }
                if !detail.isEmpty { Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(2).monospacedDigit() }
            }
        }
        .frame(width: Self.width, alignment: .leading)
        .contentShape(.rect)
        .onHover { isHovered = $0 }
        .animation(Motion.hover, value: isHovered)
        .accessibilityElement(children: .combine)
    }
}

/// A backdrop filling its frame, or a quiet grey until it loads.
struct WideImage: View {
    let id: String?

    var body: some View {
        let image = id.flatMap { Pictures.shared.images[$0] }
        Rectangle().fill(.quaternary)
            .overlay {
                if let image { Image(nsImage: image).resizable().scaledToFill().transition(.opacity) }
            }
            .clipped()
            .animation(Motion.appear, value: image != nil)
            .accessibilityHidden(true)
            .task(id: id) { if let id { await Pictures.shared.load(id) } }
    }
}

/// A picture's colors, blurred and fading out downward, behind the top of a page or a sheet.
struct Backdrop: View {
    let picture: String?

    var body: some View {
        if let image = picture.flatMap({ Pictures.shared.images[$0] }) {
            Rectangle().fill(.clear)
                .overlay { Image(nsImage: image).resizable().scaledToFill().blur(radius: 60, opaque: true).saturation(1.4) }
                .overlay { Rectangle().fill(.background).opacity(0.3) }
                .clipped()
                .mask { LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom) }
                .transition(.opacity)
                .accessibilityHidden(true)
        }
    }
}

/// Shown above every screen when something on the server needs attention. Nothing while it can't be reached: each
/// screen starts with the quiet offline line then (OfflineNote).
struct StatusBanner: View {
    var showsListAge = false
    @Environment(Store.self) private var store

    private var lines: [String] {
        if let failure = store.failure {
            let age = showsListAge ? store.updated.map { "This list is from \($0.formatted(date: .omitted, time: .standard))." } : nil
            // Docker stopped: its title, and the list's age on a line of its own.
            if store.server == .dockerDown { return [store.server.title] + [age].compactMap(\.self) }
            return [failure + (age.map { " " + $0 } ?? "")]
        }
        return store.list?.warnings ?? []
    }

    var body: some View {
        if Reach.shared.isOnline, !lines.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(lines, id: \.self) {
                    Label($0, systemImage: "exclamationmark.triangle.fill").symbolRenderingMode(.multicolor)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .glassEffect(.regular.tint(.orange.opacity(0.25)), in: .rect(cornerRadius: 12))
            .padding(.horizontal, Look.page)
            .padding(.top, 8)
        }
    }
}

extension View {
    /// The status banner in a row of its own above the screen, so it pushes the screen down, a picture under the
    /// toolbar included, instead of covering its title.
    func underBanner() -> some View {
        VStack(spacing: 0) {
            StatusBanner().padding(.bottom, 8)
            self
        }
    }
}

/// A screen with nothing to list yet: still loading, or failed, with Try Again.
struct Placeholder: View {
    let isLoading: Bool
    var failure: String?
    @Environment(Store.self) private var store

    var body: some View {
        if let failure {
            // When the server is not answering, the banner above already gives the reason. Try Again is ⌘R's Refresh.
            ContentUnavailableView {
                Label("Couldn’t Load", systemImage: "exclamationmark.triangle")
            } description: {
                Text(store.failure == nil ? failure : "")
            } actions: {
                Button("Try Again") { Task { await store.refreshEverything() } }
            }
        } else if isLoading {
            ProgressView().controlSize(.large)
        }
    }
}

/// A speed limit in MB/s. Empty means unlimited.
struct LimitField: View {
    let title: String
    @Binding var bytes: Int

    var body: some View {
        LabeledContent(title) {
            HStack {
                TextField(title, value: Binding(
                    get: { bytes > 0 ? Double(bytes) / 1_000_000 : nil },
                    set: { bytes = Int(min(max($0 ?? 0, 0), 1000) * 1_000_000) }
                ), format: .number.precision(.fractionLength(0...2)), prompt: Text("Unlimited"))
                .labelsHidden()
                .multilineTextAlignment(.trailing)
                .frame(width: 90)
                if bytes > 0 { Text("MB/s").foregroundStyle(.secondary) }
            }
        }
    }
}

func fileSize(_ bytes: Int) -> String { bytes.formatted(.byteCount(style: .file, spellsOutZero: false)) }
func speed(_ bytes: Int) -> String { fileSize(bytes) + "/s" }

/// How what fills the main window last changed: another tab, a page pushed onto the stack, or going back.
struct Arrival: Equatable {
    enum Way { case tab, forward, back }
    var number = 0
    var way = Way.tab
}

/// The way new content comes into the main window, as a Mac's own views do it. A page opened over a screen slides in
/// from the trailing edge as it fades in, and going back brings the page under it in from the leading edge, as System
/// Settings' panes and NSViewController's slide transitions move; another tab fades in, as NSTabViewController's
/// cross-fade. SwiftUI's stack on a Mac changes at once, so without this a page cuts in. Under Reduce Motion it only
/// fades. Quick, eased out, and never bouncing: the new content is there to use from the first frame.
///
/// The new content's first frame is drawn at the start, in the same pass that builds it, and the springs start once
/// that frame is done. Building a screen holds the main thread for 50–100 ms on an M1; a spring started at the click
/// would spend its opening in that wait and show only its second half.
struct Arriving: ViewModifier {
    let arrival: Arrival
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// The arrival whose start has been set: until then, the content is drawn at its start.
    @State private var seen: Arrival
    @State private var opacity = 1.0
    @State private var x = 0.0

    /// `isNew`: built by this arrival, in the same pass (a page pushed, a screen opened the first time), so it starts from
    /// its start and arrives as it appears.
    init(arrival: Arrival, isNew: Bool = false) {
        self.arrival = arrival
        _seen = State(initialValue: isNew ? Arrival(number: -1) : arrival)
    }

    func body(content: Content) -> some View {
        let fresh = arrival != seen
        content
            .opacity(fresh ? startOpacity(arrival) : opacity)
            .offset(x: fresh ? startX(arrival) : x)
            .onChange(of: arrival) { _, now in start(now) }
            .onAppear { if arrival != seen { start(arrival) } }
    }

    private func start(_ now: Arrival) {
        var still = Transaction()
        still.disablesAnimations = true
        // A screen going off show (number -1) is left at rest.
        withTransaction(still) {
            (opacity, x, seen) = now.number < 0 ? (1, 0, now) : (startOpacity(now), startX(now), now)
        }
        guard now.number >= 0 else { return }
        // The next turn of the main run loop, after this pass and its frame.
        DispatchQueue.main.async {
            guard seen == now else { return }     // Another arrival came first, and starts its own.
            let fade = now.way == .tab ? 0.18 : 0.24
            withAnimation(.smooth(duration: fade)) { opacity = 1 }
            withAnimation(.smooth(duration: 0.32)) { x = 0 }
        }
    }

    private func startOpacity(_ arrival: Arrival) -> Double { arrival.way == .tab ? 0.35 : 0.2 }

    private func startX(_ arrival: Arrival) -> Double {
        reduceMotion ? 0 : arrival.way == .forward ? 44 : arrival.way == .back ? -44 : 0
    }
}

extension View {
    /// A page on the window's stack: it slides in as it comes, as `Arriving` brings the screen on show.
    func arrivesAsPage() -> some View { modifier(ArrivingPage()) }
}

private struct ArrivingPage: ViewModifier {
    @Environment(Store.self) private var store
    func body(content: Content) -> some View { content.modifier(Arriving(arrival: store.arrival, isNew: true)) }
}
