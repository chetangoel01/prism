import SwiftUI

// Discover's pieces that both apps show the same way: the rating marks, pills and plain scores, the rows of Ratings &
// Reviews (a book's too, with its Hardcover and Goodreads reviews), the list of requests, and one-tap requests with a
// few seconds to undo. Compiled into the Mac app and the phone app alike, so nothing here uses AppKit or UIKit.

/// One site's rating of a title or book, with the page of its reviews.
nonisolated struct RatingSource: Identifiable {
    enum Kind: String {
        case imdb, tomatoes, letterboxd, hardcover, goodreads, storygraph

        var name: String {
            switch self {
            case .imdb: "IMDb"
            case .tomatoes: "Rotten Tomatoes"
            case .letterboxd: "Letterboxd"
            case .hardcover: "Hardcover"
            case .goodreads: "Goodreads"
            case .storygraph: "The StoryGraph"
            }
        }
    }
    let kind: Kind
    /// "546K ratings", "Certified Fresh · Audience 96%".
    let detail: String
    /// "7.5" and "/10", or nothing when the site has no score for it yet.
    let score: String?
    let unit: String
    let page, reviews: URL?
    var id: Kind { kind }
    var name: String { kind.name }

    /// IMDb's, Rotten Tomatoes' and Letterboxd's, those that have the title. IMDb and Letterboxd are listed without a
    /// score too, for their reviews.
    static func all(_ ratings: TitleAbout.Ratings) -> [RatingSource] {
        var found: [RatingSource] = []
        if let imdb = ratings.imdb {
            found.append(RatingSource(kind: .imdb, detail: imdb.votes.map { "\(compactCount($0)) ratings" } ?? "Reviews on IMDb",
                                      score: imdb.score.map { $0.formatted(.number.precision(.fractionLength(1))) }, unit: "/10",
                                      page: OutsideLink.url(imdb.url), reviews: OutsideLink.url(imdb.reviews)))
        }
        if let tomatoes = ratings.rottenTomatoes {
            let audience = tomatoes.audience.map { "Audience \($0)%" }
            found.append(RatingSource(kind: .tomatoes, detail: [tomatoes.criticsRating, audience ?? ""].filter { !$0.isEmpty }
                                        .joined(separator: " · "),
                                      score: String(tomatoes.critics), unit: "%",
                                      page: OutsideLink.url(tomatoes.url), reviews: OutsideLink.url(tomatoes.reviews)))
        }
        if let letterboxd = ratings.letterboxd {
            let counts = [letterboxd.votes.map { "\(compactCount($0)) ratings" }, letterboxd.reviewCount.map { "\(compactCount($0)) reviews" }]
                .compactMap(\.self).joined(separator: " · ")
            found.append(RatingSource(kind: .letterboxd, detail: counts.isEmpty ? "Reviews on Letterboxd" : counts,
                                      score: letterboxd.score.map { $0.formatted(.number.precision(.fractionLength(1))) }, unit: "/5",
                                      page: OutsideLink.url(letterboxd.url), reviews: OutsideLink.url(letterboxd.reviews)))
        }
        return found
    }

    /// A book's: Hardcover's score and counts when it has the book, Goodreads' once read (else a link), then The
    /// StoryGraph's link. `short` words Goodreads' line for a phone.
    @MainActor static func all(_ ratings: BookRatings, short: Bool = false) -> [RatingSource] {
        var found: [RatingSource] = []
        if let hardcover = ratings.hardcover, BookRatings.showsHardcover {
            found.append(RatingSource(kind: .hardcover, detail: hardcover.counts,
                                      score: hardcover.score.map { $0.formatted(.number.precision(.fractionLength(1))) }, unit: "/5",
                                      page: OutsideLink.url(hardcover.url), reviews: nil))
        }
        if let goodreads = ratings.goodreads {
            let score = goodreads.score.map { $0.formatted(.number.precision(.fractionLength(1))) }
            found.append(RatingSource(kind: .goodreads,
                                      detail: score == nil ? short ? "Ratings and reviews" : "Ratings and reviews on Goodreads" : goodreads.counts,
                                      score: score, unit: score == nil ? "" : "/5", page: OutsideLink.url(goodreads.url), reviews: nil))
        }
        if let storygraph = ratings.storygraph {
            found.append(RatingSource(kind: .storygraph, detail: "Moods, pace and reviews", score: nil, unit: "",
                                      page: OutsideLink.url(storygraph.url), reviews: nil))
        }
        return found
    }
}

nonisolated extension BookRatings {
    /// "2,931 ratings · 240 reviews", or "1.7M ratings · 92K reviews" from 10,000 up, so Goodreads' fit its row; a count
    /// of none left out.
    static func counts(votes: Int, reviews: Int) -> String {
        let number = { (count: Int) in count < 10_000 ? count.formatted() : compactCount(count) }
        let words = [votes > 0 ? "\(number(votes)) rating\(votes == 1 ? "" : "s")" : "",
                     reviews > 0 ? "\(number(reviews)) review\(reviews == 1 ? "" : "s")" : ""].filter { !$0.isEmpty }
        return words.isEmpty ? "No ratings yet" : words.joined(separator: " · ")
    }

}

extension BookRatings {
    /// Whether Hardcover's scores show (Settings' Discover, on every device).
    static var showsHardcover: Bool { Preferences.shared.values.ratings["hardcover"] != false }

    /// Whether Hardcover or Goodreads has a score to show under a book's facts.
    var scored: Bool { (Self.showsHardcover && hardcover?.score != nil) || goodreads?.score != nil }

    /// The sites with reviews to read in the app: Hardcover where it shows and has some, and
    /// Goodreads where the server keeps some.
    var reviewed: [RatingSource.Kind] {
        var kinds: [RatingSource.Kind] = []
        if Self.showsHardcover, (hardcover?.reviews ?? 0) > 0 { kinds.append(.hardcover) }
        if goodreads?.keepsReviews == true { kinds.append(.goodreads) }
        return kinds
    }
}

nonisolated extension BookRatings.Hardcover {
    var counts: String { BookRatings.counts(votes: votes, reviews: reviews) }
}

nonisolated extension BookRatings.Goodreads {
    var counts: String { BookRatings.counts(votes: votes ?? 0, reviews: reviews ?? 0) }

    /// Whether the server keeps some of its reviews, which then open in the app rather than on Goodreads.
    var keepsReviews: Bool { id != nil && (kept ?? 0) > 0 }
}

/// A book's Reviews sheet: its ratings, and the site it opens on.
struct BookReviewing: Identifiable {
    let ratings: BookRatings
    let source: RatingSource.Kind
    var id: RatingSource.Kind { source }

    /// The sites the sheet shows: those with reviews, under a picker when both have some, or the one it opened on
    /// alone, which says it has none.
    var sources: [RatingSource.Kind] { ratings.reviewed.isEmpty ? [source] : ratings.reviewed }

    /// The site it shows first: the one it opened on, unless that has no reviews and the other has.
    var first: RatingSource.Kind { sources.contains(source) ? source : sources[0] }

    /// For tests' "reviews:1", Hardcover's reviews, or "reviews:goodreads": the sheet on that site once the book's
    /// ratings have it, ten seconds at most.
    static func preview(_ ratings: () -> BookRatings?) async -> BookReviewing? {
        guard let word = Preview.word("reviews") else { return nil }
        let source: RatingSource.Kind = word == "goodreads" ? .goodreads : .hardcover
        for _ in 0 ..< 20 {
            if let ratings = ratings(), source == .goodreads ? ratings.goodreads?.keepsReviews == true : ratings.hardcover != nil {
                return BookReviewing(ratings: ratings, source: source)
            }
            try? await Task.sleep(for: .milliseconds(500))
        }
        return nil
    }
}

/// A site's mark, drawn rather than copied: IMDb's yellow badge, a tomato, Letterboxd's three dots, and a letter on a
/// rounded square for Hardcover, Goodreads and The StoryGraph.
struct RatingMark: View {
    let kind: RatingSource.Kind
    var size: CGFloat = 16
    /// Rotten Tomatoes' score, which turns the tomato into a green splat below 60%.
    var fresh = true

    var body: some View {
        switch kind {
        case .imdb:
            Text("IMDb")
                .font(.system(size: size * 0.62, weight: .black))
                .kerning(-0.3)
                .foregroundStyle(.black)
                .padding(.horizontal, size * 0.2)
                .frame(height: size)
                .background(Color(red: 0.96, green: 0.77, blue: 0.09), in: .rect(cornerRadius: size * 0.2))
        case .tomatoes:
            ZStack {
                Circle().fill(fresh ? Color(red: 0.98, green: 0.2, blue: 0.04) : Color(red: 0.04, green: 0.75, blue: 0.33))
                    .frame(width: size * 0.92, height: size * 0.92)
                    .offset(y: size * 0.06)
                if fresh {
                    Image(systemName: "leaf.fill")
                        .font(.system(size: size * 0.42))
                        .foregroundStyle(Color(red: 0, green: 0.57, blue: 0.18))
                        .rotationEffect(.degrees(-35))
                        .offset(x: size * 0.06, y: -size * 0.36)
                }
            }
            .frame(width: size, height: size)
        case .letterboxd:
            HStack(spacing: -size * 0.16) {
                ForEach([Color(red: 1, green: 0.5, blue: 0), Color(red: 0, green: 0.88, blue: 0.33), Color(red: 0.25, green: 0.74, blue: 0.96)],
                        id: \.self) { Circle().fill($0).frame(width: size * 0.62, height: size * 0.62) }
            }
            .frame(height: size)
        case .hardcover:
            letters("h", size * 0.64, .heavy, .default, .white, Color(red: 0.39, green: 0.4, blue: 0.95))
        case .goodreads:
            letters("g", size * 0.7, .bold, .serif, Color(red: 0.33, green: 0.23, blue: 0.03), Color(red: 0.91, green: 0.9, blue: 0.8))
        case .storygraph:
            letters("SG", size * 0.48, .heavy, .default, .white, Color(red: 0.08, green: 0.57, blue: 0.61))
        }
    }

    private func letters(_ text: String, _ points: CGFloat, _ weight: Font.Weight, _ design: Font.Design, _ ink: Color,
                         _ paper: Color) -> some View {
        Text(text)
            .font(.system(size: points, weight: weight, design: design))
            .foregroundStyle(ink)
            .offset(y: text == "g" ? -size * 0.06 : 0)     // A serif g hangs low.
            .frame(width: size, height: size)
            .background(paper, in: .rect(cornerRadius: size * 0.25, style: .continuous))
    }
}

/// The scores in a row of capsules under a title, each opening that site's page for it.
struct RatingPills: View {
    let ratings: TitleAbout.Ratings
    var small = false
    /// Over a picture, in white.
    var onPicture = false
    /// Without the audience score, where room is short.
    var withAudience = true
    @Environment(\.openURL) private var openURL

    /// The height of the small pills, for what stands in their place until they come.
    static var room: some View {
        Text(verbatim: "0").font(.caption.weight(.semibold)).padding(.vertical, 3).frame(minHeight: 24).hidden().accessibilityHidden(true)
    }

    var body: some View {
        HStack(spacing: small ? 6 : 8) {
            if let imdb = ratings.imdb, let score = imdb.score {
                pill(imdb.url, "IMDb \(score.formatted(.number.precision(.fractionLength(1)))) out of 10") {
                    RatingMark(kind: .imdb, size: small ? 13 : 15)
                    Text(score, format: .number.precision(.fractionLength(1)))
                }
            }
            if let tomatoes = ratings.rottenTomatoes {
                pill(tomatoes.url, "Rotten Tomatoes \(tomatoes.critics)%" + (tomatoes.audience.map { ", audience \($0)%" } ?? "")) {
                    RatingMark(kind: .tomatoes, size: small ? 13 : 15, fresh: tomatoes.critics >= 60)
                    Text("\(tomatoes.critics)%")
                    if withAudience, let audience = tomatoes.audience {
                        Rectangle().fill(.secondary.opacity(0.5)).frame(width: 1, height: small ? 10 : 13).padding(.horizontal, 2)
                        Image(systemName: "popcorn.fill")
                            .font(.system(size: small ? 11 : 13))
                            .foregroundStyle(audience >= 60 ? Color(red: 0.98, green: 0.2, blue: 0.04) : .secondary)
                        Text("\(audience)%")
                    }
                }
            }
            if let letterboxd = ratings.letterboxd, let score = letterboxd.score {
                pill(letterboxd.url, "Letterboxd \(score.formatted(.number.precision(.fractionLength(1)))) out of 5") {
                    RatingMark(kind: .letterboxd, size: small ? 13 : 15)
                    Text(score, format: .number.precision(.fractionLength(1)))
                }
            }
        }
    }

    private func pill<Content: View>(_ link: String, _ label: String, @ViewBuilder content: () -> Content) -> some View {
        let url = OutsideLink.url(link)
        return Button { if let url { openURL(url) } } label: {
            HStack(spacing: small ? 4 : 5) { content() }
                .font(small ? .caption.weight(.semibold) : .subheadline.weight(.semibold))
                .monospacedDigit()
                .lineLimit(1)
                .fixedSize()
                .padding(.horizontal, small ? 8 : 10)
                .padding(.vertical, 3)
                .frame(minHeight: small ? 24 : 30)
                .foregroundStyle(onPicture ? Color.white : Color.primary)
                .background(onPicture ? Color.white.opacity(0.18) : Color.primary.opacity(0.07), in: .capsule)
                .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .disabled(url == nil)
        .help(url.map { "Open \($0.host() ?? "")" } ?? "")
        .accessibilityLabel(label)
    }
}

/// The scores as plain marks and numbers, each opening that site's page for the title: on a title's page, under its
/// facts.
struct PlainRatings: View {
    let ratings: TitleAbout.Ratings
    /// The Mac's 14 points; the iPad's subheadline.
    let font: Font
    @Environment(\.openURL) private var openURL

    init(ratings: TitleAbout.Ratings, font: Font = .system(size: 14, weight: .semibold)) { (self.ratings, self.font) = (ratings, font) }

    var body: some View {
        HStack(spacing: 22) {
            if let imdb = ratings.imdb, let score = imdb.score {
                mark(.imdb, score.formatted(.number.precision(.fractionLength(1))), out: "out of 10", imdb.url)
            }
            if let tomatoes = ratings.rottenTomatoes {
                mark(.tomatoes, "\(tomatoes.critics)%", out: "", tomatoes.url, fresh: tomatoes.critics >= 60)
            }
            if let letterboxd = ratings.letterboxd, let score = letterboxd.score {
                mark(.letterboxd, score.formatted(.number.precision(.fractionLength(1))), out: "out of 5", letterboxd.url)
            }
        }
        .readableOnPicture()
    }

    private func mark(_ kind: RatingSource.Kind, _ value: String, out: String, _ link: String, fresh: Bool = true) -> some View {
        let name = kind.name
        return Button { if let url = OutsideLink.url(link) { openURL(url) } } label: {
            HStack(spacing: 7) {
                RatingMark(kind: kind, size: 15, fresh: fresh)
                Text(value)
            }
            .font(font)
            .monospacedDigit()
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .help("Open on \(name)")
        .accessibilityLabel([name, value, out].filter { !$0.isEmpty }.joined(separator: " "))
    }
}

/// The quiet words beside a book's scores. The Mac's are over a Backdrop.
#if os(macOS)
private let besideScores = Look.onBackdrop
#else
private let besideScores = HierarchicalShapeStyle.secondary
#endif

/// One site's line in Ratings & Reviews: its mark, name and counts, the score, and a tap to its reviews.
struct RatingSourceRow: View {
    let source: RatingSource
    /// A chevron where the row opens a page; an arrow out where it opens the browser.
    var trailing = "chevron.forward"
    /// What a tap does instead of opening the site: Hardcover's row, and Goodreads' where the server keeps its reviews,
    /// open them in the app.
    var action: (() -> Void)?
    @Environment(\.openURL) private var openURL
    @Environment(\.dynamicTypeSize) private var size

    var body: some View {
        Button { if let action { action() } else if let url = source.reviews ?? source.page { openURL(url) } } label: {
            HStack(spacing: 12) {
                RatingMark(kind: source.kind, size: source.kind == .imdb ? 17 : 20,
                           fresh: source.kind != .tomatoes || Int(source.score ?? "") ?? 100 >= 60)
                    .frame(width: 36)
                VStack(alignment: .leading, spacing: 1) {
                    // At the largest text sizes smaller, not in two halves: "Good-reads".
                    Text(source.name).font(.body.weight(.semibold))
                        .lineLimit(source.name.contains(" ") ? 2 : 1).minimumScaleFactor(0.5)
                    // A second line for the last fact on a small phone, and all it takes at the largest text sizes.
                    Facts(source.detail).font(Self.detailFont).foregroundStyle(besideScores).lineLimit(size.isAccessibilitySize ? nil : 2)
                    // The largest text leaves the name no room beside it.
                    if size.isAccessibilitySize { score }
                }
                .multilineTextAlignment(.leading)
                .padding(.vertical, 6)
                Spacer(minLength: 8)
                if !size.isAccessibilitySize { score }
                Image(systemName: trailing).font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .disabled(action == nil && source.reviews == nil && source.page == nil)
        .help("Read the reviews on \(source.name)")
        .accessibilityLabel([source.name, source.score.map { $0 + source.unit } ?? "", source.detail].filter { !$0.isEmpty }
            .joined(separator: ", "))
        .accessibilityHint("Opens the reviews")
    }

    @ViewBuilder private var score: some View {
        if let score = source.score {
            Text("\(Text(score).font(.title3.bold()))\(Text(source.unit).font(.footnote.weight(.medium)).foregroundStyle(besideScores))")
                .monospacedDigit()
        }
    }

    /// A Mac's footnote is 10 points.
    #if os(macOS)
    private static let detailFont = Font.subheadline
    #else
    private static let detailFont = Font.footnote
    #endif
}

/// A book's Ratings & Reviews rows: Hardcover's score and counts, which open its reviews, then Goodreads', which open
/// the reviews the server keeps (else Goodreads in the browser), and The StoryGraph, in the browser. `fill` is the
/// card's: the page's grouped colour, or a veil over a picture.
struct BookRatingsCard<Fill: ShapeStyle>: View {
    let ratings: BookRatings
    let fill: Fill
    var short = false
    let reviews: (RatingSource.Kind) -> Void

    var body: some View {
        let sources = RatingSource.all(ratings, short: short)
        VStack(spacing: 0) {
            ForEach(sources) { source in
                let opens = source.kind == .hardcover || (source.kind == .goodreads && ratings.goodreads?.keepsReviews == true)
                RatingSourceRow(source: source, trailing: opens ? "chevron.forward" : "arrow.up.forward.square",
                                action: opens ? { reviews(source.kind) } : nil)
                    .padding(.horizontal, 16)
                    .frame(minHeight: 60)
                if source.id != sources.last?.id { Divider().padding(.leading, 64) }
            }
        }
        .background(fill, in: .rect(cornerRadius: 16, style: .continuous))
    }
}

/// Quiet bars where lines of text will be until they come, each `line` tall after its `tops` spacing: the room the
/// lines take, without words.
struct PendingLines: View {
    let widths: [CGFloat]
    var tops: [CGFloat] = []
    var line: CGFloat = 18

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(widths.indices, id: \.self) { i in
                Capsule().fill(.primary.opacity(0.08))
                    .frame(maxWidth: widths[i], maxHeight: line * 0.55)
                    .frame(height: line)
                    .padding(.top, tops.indices.contains(i) ? tops[i] : 0)
            }
        }
        .accessibilityHidden(true)
    }
}

/// Hardcover's and Goodreads' marks, ★ scores and how many rated the book, under the facts of a featured book in Books'
/// Discover (a book's own page has the Ratings & Reviews card), either alone where only it has a score: a click on
/// Hardcover's opens its reviews, on Goodreads' the reviews the server keeps, else its page in the browser.
struct BookRatingLine: View {
    let ratings: BookRatings
    var font = Font.system(size: 14, weight: .semibold)
    let reviews: (RatingSource.Kind) -> Void
    @Environment(\.openURL) private var openURL

    var body: some View {
        HStack(spacing: 18) {
            if BookRatings.showsHardcover, let hardcover = ratings.hardcover, let score = hardcover.score {
                Button { reviews(.hardcover) } label: { mark(.hardcover, score, hardcover.votes) }
                    .help("Read the reviews on Hardcover")
                    .accessibilityLabel("Hardcover, \(score.formatted()) out of 5, \(hardcover.counts)")
                    .accessibilityHint("Opens the reviews")
            }
            if let goodreads = ratings.goodreads, let score = goodreads.score, let page = OutsideLink.url(goodreads.url) {
                let kept = goodreads.keepsReviews
                Button { if kept { reviews(.goodreads) } else { openURL(page) } } label: { mark(.goodreads, score, goodreads.votes ?? 0) }
                    .help(kept ? "Read the reviews from Goodreads" : "Open Goodreads")
                    .accessibilityLabel("Goodreads, \(score.formatted()) out of 5, \(goodreads.counts)")
                    .accessibilityHint(kept ? "Opens the reviews" : "Opens Goodreads")
            }
        }
        .buttonStyle(.plain)
        .font(font)
        .monospacedDigit()
    }

    private func mark(_ kind: RatingSource.Kind, _ score: Double, _ votes: Int) -> some View {
        HStack(spacing: 7) {
            RatingMark(kind: kind, size: 16)
            Image(systemName: "star.fill").imageScale(.small).foregroundStyle(Stars.color)
            Text(score, format: .number.precision(.fractionLength(1)))
            Text("\(compactCount(votes)) ratings").fontWeight(.regular).foregroundStyle(besideScores)
        }
        .contentShape(.rect)
    }
}

/// Words cut to a few lines on every page that has an overview. Where some are left out, the last line fades into More; a
/// click or a tap anywhere on them shows them all, and another folds them away.
struct FoldedText: View {
    let text: String
    let lines: Int
    /// More's colour, for the iPhone's plain pages. Over a picture it has the words' own.
    private let tint: Color?
    @State private var isOpen = false
    /// How tall all of it is, and what is shown of it.
    @State private var whole: CGFloat = 0
    @State private var shown: CGFloat = 0

    init(text: String, lines: Int, tint: Color? = nil) { (self.text, self.lines, self.tint) = (text, lines, tint) }

    private var isCut: Bool { !isOpen && whole > shown + 1 }
    private var more: some View { Text("More").fontWeight(.semibold).padding(.leading, 6) }

    var body: some View {
        Text(text)
            .lineLimit(isOpen ? nil : lines)
            .fixedSize(horizontal: false, vertical: true)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { shown = $0 }
            .background {
                Text(text).fixedSize(horizontal: false, vertical: true).hidden()
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { whole = $0 }
            }
            // More's room at the end of the last line, and the words fading out before it.
            .mask {
                Rectangle().overlay(alignment: .bottomTrailing) {
                    if isCut {
                        more.hidden()
                            .background(.black)
                            .background(alignment: .leading) {
                                LinearGradient(colors: [.clear, .black], startPoint: .leading, endPoint: .trailing).frame(width: 40).offset(x: -40)
                            }
                            .blendMode(.destinationOut)
                    }
                }
            }
            .overlay(alignment: .bottomTrailing) {
                if isCut {
                    Button(action: turn) { more.foregroundStyle(tint.map { AnyShapeStyle($0) } ?? AnyShapeStyle(.foreground)) }
                        .buttonStyle(.plain)
                }
            }
            .contentShape(.rect)
            .onTapGesture { if isCut || isOpen { turn() } }
    }

    private func turn() { withAnimation(.snappy(duration: 0.2)) { isOpen.toggle() } }
}

extension Text {
    /// A line under a cover with its ★ in the stars' colour: "★ 4.3 · Matt Dinniman".
    init(starred line: String) {
        var text = AttributedString(line)
        if let star = text.range(of: "★") { text[star].foregroundColor = Stars.color }
        self.init(text)
    }
}

/// Facts on one line with a dot between each two: "2025 · 2 hr 14 min · PG-13". It breaks between facts rather than inside
/// a short one, and a dot left at the end of a line isn't drawn.
struct Facts: View {
    private let facts: [String]
    @Environment(\.multilineTextAlignment) private var alignment
    @Environment(\.dynamicTypeSize) private var size

    /// Each can hold several already joined by dots.
    init(_ facts: [String]) { self.facts = facts.flatMap { $0.components(separatedBy: " · ") }.filter { !$0.isEmpty } }
    init(_ line: String) { self.init([line]) }

    var body: some View {
        let dot = Text(verbatim: "\u{A0}· ").customAttribute(DotBetween())
        facts.dropFirst().reduce(words(facts.first ?? "")) { Text("\($0)\(dot)\(words($1))") }
            .textRenderer(NoDotAtTheEnd(isCentred: alignment == .center))
            .accessibilityLabel(facts.joined(separator: ", "))     // Without the dots, and as they are spelled.
    }

    /// In one piece, unless it is long or the text very large, when it can need more than a line itself. Never broken at a
    /// hyphen, which "PG-13" was, whatever its size.
    private func words(_ fact: String) -> Text {
        let fact = fact.replacing("-", with: "\u{2011}")
        return Text(starred: fact.count > 24 || size.isAccessibilitySize ? fact : fact.replacing(" ", with: "\u{A0}"))
    }
}

nonisolated private struct DotBetween: TextAttribute {}

nonisolated private struct NoDotAtTheEnd: TextRenderer {
    let isCentred: Bool

    func draw(layout: Text.Layout, in context: inout GraphicsContext) {
        for line in layout {
            guard let last = line.last, last[DotBetween.self] != nil else { context.draw(line); continue }
            var context = context
            // The room of the dot that isn't there, half on each side.
            if isCentred { context.translateBy(x: last.typographicBounds.width / 2, y: 0) }
            for run in line.dropLast() { context.draw(run) }
        }
    }
}

/// A score out of five as stars, halves included.
struct Stars: View {
    static let color = Color(red: 1, green: 0.72, blue: 0)
    let rating: Double
    var size: CGFloat = 12

    var body: some View {
        HStack(spacing: size * 0.12) {
            ForEach(1 ... 5, id: \.self) { n in
                let star = Double(n)
                Image(systemName: rating >= star ? "star.fill" : rating >= star - 0.5 ? "star.leadinghalf.filled" : "star")
            }
        }
        .font(.system(size: size))
        .foregroundStyle(Self.color)
        .accessibilityElement()
        .accessibilityLabel("\(rating.formatted()) out of 5 stars")
    }
}

/// A book's reviews on Hardcover or Goodreads, most liked first: the site's score and counts, then each review, a
/// spoiler folded away, then the book's page there. Hardcover's are read from the helper's `bookReviews` by Hardcover's
/// id, so any book's page can show them, and Goodreads' from `goodreadsReviews`, those the server keeps. Each site's
/// are read once as it shows and kept while the list is open; offline it says they need the server.
struct BookReviewsList: View {
    let ratings: BookRatings
    let source: RatingSource.Kind
    @State private var replies: [RatingSource.Kind: BookReviews] = [:]
    @State private var failures: [RatingSource.Kind: String] = [:]
    @Environment(\.openURL) private var openURL

    var body: some View {
        let reply = replies[source]
        let goodreads = source == .goodreads
        let score = goodreads ? ratings.goodreads?.score : ratings.hardcover?.score
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 14) {
                RatingMark(kind: source, size: 30)
                VStack(alignment: .leading, spacing: 2) {
                    if let score {
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text(score, format: .number.precision(.fractionLength(1))).font(.title.bold()).monospacedDigit()
                            Stars(rating: score, size: 14)
                        }
                    }
                    Text((goodreads ? ratings.goodreads?.counts : ratings.hardcover?.counts) ?? "")
                        .font(.subheadline).foregroundStyle(.secondary)
                }
            }
            .accessibilityElement(children: .combine)
            Divider()
            Group {
                if let reply {
                    if reply.reviews.isEmpty {
                        Text("No reviews on \(source.name) yet.").foregroundStyle(.secondary)
                    } else {
                        ForEach(Array(reply.reviews.enumerated()), id: \.offset) { index, review in
                            if index > 0 { Divider() }
                            ReviewRow(review: review)
                        }
                    }
                } else if !Reach.shared.isOnline {
                    note("Reviews load when \(Helper.serverName) is back.", symbol: "icloud.slash")
                } else if let failure = failures[source] {
                    note(failure, symbol: "exclamationmark.triangle")
                } else {
                    ProgressView().frame(maxWidth: .infinity).padding(.vertical, 24)
                }
            }
            // A review's More and Show stay with it, not with the other site's at its place.
            .id(source)
            if let url = OutsideLink.url(reply?.url ?? (goodreads ? ratings.goodreads?.url : ratings.hardcover?.url)) {
                Button { openURL(url) } label: {
                    Label(goodreads ? "Open on Goodreads" : "Open in Hardcover", systemImage: "arrow.up.forward.square")
                }
                .buttonStyle(.bordered)
                .padding(.top, 6)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .task(id: "\(source) \(Reach.shared.isOnline)") { await load(source) }
    }

    private func note(_ text: String, symbol: String) -> some View {
        Label(text, systemImage: symbol).foregroundStyle(.secondary)
    }

    private func load(_ source: RatingSource.Kind) async {
        guard replies[source] == nil, Reach.shared.isOnline else { return }
        failures[source] = nil
        do {
            if source == .goodreads, let id = ratings.goodreads?.id {
                replies[source] = try await Helper.call("goodreadsReviews", ["goodreads": id], timeout: 40)
            } else if source == .hardcover, let id = ratings.hardcover?.id {
                replies[source] = try await Helper.call("bookReviews", ["hardcover": id], timeout: 40)
            }
        } catch {
            if !Task.isCancelled { failures[source] = error.localizedDescription }
        }
    }
}

/// One review: who wrote it, their stars, how many liked it and the day, then six lines of it until More shows the
/// rest. A spoiler stays folded until Show.
private struct ReviewRow: View {
    let review: BookReviews.Review
    @State private var isOpen = false
    @State private var isShown = false
    /// The six lines on show, and the whole review at the same width: More only when they differ.
    @State private var shown: CGFloat = 0
    @State private var whole: CGFloat = 0

    /// Cut at six lines, its paragraphs without the empty line between them, so none of the six is blank.
    private var folded: String { review.text.replacingOccurrences(of: "\n\\s*\n", with: "\n", options: .regularExpression) }

    /// Who wrote it and their stars.
    private var who: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            if !review.user.isEmpty { Text(review.user).font(.headline).lineLimit(1) }
            if let rating = review.rating { Stars(rating: rating, size: 11) }
        }
    }

    /// How many liked it, and the day.
    private var when: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            if review.likes > 0 {
                Text("\(Image(systemName: "heart")) \(review.likes.formatted())")
                    .accessibilityLabel("\(review.likes) like\(review.likes == 1 ? "" : "s")")
            }
            Text(review.dateName)
        }
        .font(.subheadline)
        .foregroundStyle(.secondary)
        .monospacedDigit()
        .fixedSize()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            // On one line where the whole name fits beside the rest; otherwise the likes and the day go under it.
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    who.fixedSize()
                    Spacer(minLength: 8)
                    when
                }
                VStack(alignment: .leading, spacing: 2) {
                    who
                    when
                }
            }
            if review.spoiler, !isShown {
                HStack(spacing: 6) {
                    Image(systemName: "eye.slash")
                    Text("Contains spoilers ·")
                    Button("Show") { withAnimation(.snappy(duration: 0.2)) { isShown = true } }
                        .buttonStyle(.plain)
                        .fontWeight(.semibold)
                        .foregroundStyle(.tint)
                }
                .font(.subheadline)
                .foregroundStyle(.secondary)
            } else {
                Text(isOpen ? review.text : folded)
                    .lineLimit(isOpen ? nil : 6)
                    .fixedSize(horizontal: false, vertical: true)
                    #if !os(tvOS)
                    .textSelection(.enabled)
                    #endif
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { shown = $0 }
                    .background {
                        Text(folded).fixedSize(horizontal: false, vertical: true).hidden()
                            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { whole = $0 }
                    }
                if !isOpen, whole > shown + 1 {
                    Button("More") { withAnimation(.snappy(duration: 0.2)) { isOpen = true } }
                        .buttonStyle(.plain)
                        .fontWeight(.semibold)
                        .foregroundStyle(.tint)
                }
            }
        }
    }
}

extension SearchResults.Title {
    /// Whether it can still be asked for: nothing asked yet, not in the library and not blocked. A show partly in the
    /// library can be, for its other seasons.
    var canAsk: Bool { ![2, 3, 5, 6].contains(status) }
}

extension Discovery {
    /// For the screens tests: "choose:2" opens the second trending title's sheet, and "ask:1" asks for the first
    /// trending movie that can be, as + on its poster does.
    @MainActor func preview(choose: @escaping (SearchResults.Title) -> Void) {
        Task {
            // "after:N" waits N seconds first, as a tap would once the screen's reply came.
            if let seconds = Preview.number("after") { try? await Task.sleep(for: .seconds(seconds)) }
            if let n = Preview.number("choose"), trending.indices.contains(n - 1) { choose(trending[n - 1]) }
            let movies = trending.filter { $0.type == "movie" && $0.canAsk }
            if let n = Preview.number("ask"), movies.indices.contains(n - 1) { QuickRequests.shared.request(movies[n - 1]) }
        }
    }
}

/// Seerr's requests and the selector's searches, read by Discover and by a title's page.
@Observable final class RequestStore {
    static let shared = RequestStore()
    private(set) var list: RequestList?
    private(set) var failure: String?

    var active: [ActiveRequest] { list.map(ActiveRequest.from) ?? [] }
    /// Movies in the library whose 4K copy the selector is still looking for.
    var upgrades: [RequestList.Looking] { list?.looking.filter { $0.upgrade == true } ?? [] }
    @ObservationIgnored private var lastRead: (reason: [Int], at: Date)?

    /// Drops the list: it was another server's.
    func forget() {
        (list, lastRead, failure) = (nil, nil, nil)
    }

    /// Reads the requests, unless they were read for the same reason less than `seconds` ago.
    func load(for reason: [Int] = [], unlessReadIn seconds: TimeInterval = 0) async {
        if seconds > 0, let lastRead, lastRead.reason == reason, -lastRead.at.timeIntervalSinceNow < seconds { return }
        do {
            let read: RequestList = try await Helper.call("requests", timeout: 60)
            (list, lastRead, failure) = (read, (reason, .now), nil)
            Notifier.shared.notice(read)     // Ready to Watch.
        } catch is CancellationError {
        } catch {
            // The server went away: the page they are for waits for it under the offline screen.
            if case Helper.Failure.noAnswer = error, (try? await Reach.shared.cameBack()) == true { return await load(for: reason) }
            if !Task.isCancelled { failure = error.localizedDescription }
        }
    }
}

/// Each title's ratings, trailer and the rest, read once while the app is open: the page, the sheet and Discover's
/// big picture all ask for the same ones. Until then, the one this device kept (Remembered), from a page opened before
/// or read ahead with a screen (Screens), so a page opens with its scores in place.
@Observable final class Abouts {
    static let shared = Abouts()

    private(set) var found: [String: TitleAbout] = [:]
    @ObservationIgnored private var loading: [String: Task<Void, Never>] = [:]
    /// Read from this device once each.
    @ObservationIgnored private var kept: [String: TitleAbout?] = [:]

    subscript(type: String, id: Int) -> TitleAbout? {
        let key = "\(type) \(id)"
        if let about = found[key] { return about }
        if let about = kept[key] { return about }
        let about: TitleAbout? = Remembered.value("about", ["type": type, "id": id])
        kept[key] = about
        return about
    }

    /// One that came with a screen or was read ahead: what its page shows, until it reads its own.
    func keep(_ about: TitleAbout, type: String, id: Int) {
        let key = "\(type) \(id)"
        if found[key] == nil { found[key] = about }
    }

    /// A failed read is tried again the next time something asks.
    func load(_ type: String, _ id: Int) async {
        let key = "\(type) \(id)"
        guard found[key] == nil, type == "movie" || type == "tv", id > 0 else { return }
        let task = loading[key] ?? Task {
            if let about: TitleAbout = try? await Helper.call("about", ["type": type, "id": id], timeout: 40) { found[key] = about }
            loading[key] = nil
        }
        loading[key] = task
        await task.value
    }
}

/// Each episode's own page (`episode`), by Jellyfin's ID: as last read, kept on this device, until it is read again,
/// each time its page opens, as Sonarr may have a better copy of it since.
@Observable final class EpisodeAbouts {
    static let shared = EpisodeAbouts()

    private(set) var found: [String: EpisodeAbout] = [:]
    /// Read from this device once each.
    @ObservationIgnored private var kept: [String: EpisodeAbout?] = [:]

    subscript(id: String) -> EpisodeAbout? {
        if let about = found[id] { return about }
        if let about = kept[id] { return about }
        let about: EpisodeAbout? = Remembered.value("episode", ["id": id])
        kept[id] = about
        return about
    }

    func load(_ id: String) async {
        if let about: EpisodeAbout = try? await Helper.call("episode", ["id": id], timeout: 40) { found[id] = about }
    }
}

/// A movie asked for straight from its poster. It waits a few seconds first, so a tap by mistake can be undone; a show
/// opens its sheet instead, for its seasons.
@Observable final class QuickRequests {
    static let shared = QuickRequests()
    /// A minute in the screens tests, so the picture is taken while Undo still shows.
    static let wait: Duration = Preview.word("ask") == nil && Preview.word("send") != "plus" ? .seconds(4) : .seconds(60)

    /// The movie waiting out its seconds.
    private(set) var waiting: SearchResults.Title?
    /// Movies and shows asked for here since the app opened, as "movie 389", so their posters and rows show a clock
    /// before Seerr's lists catch up.
    private(set) var asked: Set<String> = []
    /// The last one that wasn't asked for, and why.
    var failure: QuickFailure?
    /// Counts the requests Seerr took, so a page whose titles show where they stand can read itself again.
    private(set) var sent = 0
    @ObservationIgnored private var timer: Task<Void, Never>?

    func request(_ title: SearchResults.Title) {
        guard title.type == "movie", !isAsked(title) else { return }
        if let waiting { send(waiting) }     // The one before goes at once.
        waiting = title
        timer?.cancel()
        timer = Task {
            try? await Task.sleep(for: Self.wait)
            guard !Task.isCancelled, let waiting = self.waiting, waiting.id == title.id else { return }
            send(waiting)
        }
    }

    func undo() {
        timer?.cancel()
        waiting = nil
    }

    /// Drops what was asked for, and the one waiting without sending it: they were another server's.
    func forget() {
        undo()
        (asked, failure) = ([], nil)
    }

    /// A request Seerr took from a title's page: its poster and its row on a top list show the clock too.
    func requested(_ title: SearchResults.Title) {
        asked.insert(Self.key(title))
        took()
    }

    /// Your Requests, and the seasons a show's page still offers, go by the list, so it is read again at once.
    private func took() {
        sent += 1
        Task { await RequestStore.shared.load() }
    }

    func isAsked(_ title: SearchResults.Title) -> Bool {
        asked.contains(Self.key(title)) || title.type == "movie" && waiting?.id == title.id
    }

    private static func key(_ title: SearchResults.Title) -> String { "\(title.type) \(title.id)" }

    private func send(_ title: SearchResults.Title) {
        if waiting?.id == title.id { waiting = nil }
        asked.insert(Self.key(title))
        Task {
            do {
                let reply: RequestOutcome = try await Helper.call("request", ["type": "movie", "id": title.id, "seasons": NSNull()],
                                                                  timeout: 60)
                if reply.wasSent {
                    took()
                } else {
                    asked.remove(Self.key(title))
                    failure = QuickFailure(title: title.title, reason: reply.words)
                }
            } catch {
                asked.remove(Self.key(title))
                failure = QuickFailure(title: title.title, reason: changeProblem(error))
            }
        }
    }
}

/// Something asked for with one tap that didn't go through: which one, as nothing else on a list says it, and why.
struct QuickFailure: Equatable {
    let title, reason: String
}

/// A book asked for from Books' Discover, as a movie is from its poster: it waits a few seconds first, so a tap by
/// mistake can be undone, then the helper's `bookGet` finds the book in Shelfmark and sends its best English copy. Live
/// that search can take minutes, and the helper sends one at a time, so a book shows as being got until it answers.
@Observable final class BookGets {
    static let shared = BookGets()

    struct Get: Equatable {
        let book: BookCard
        let format: BookFormat
        var key: String { "\(book.hardcover)-\(format.rawValue)" }
        /// The same book and format, however much of the book each card knows (a row's card against its page's).
        static func == (one: Get, other: Get) -> Bool { one.key == other.key }
    }

    /// The one waiting out its seconds.
    private(set) var waiting: Get?
    /// Sent and not yet answered, and those Shelfmark took since the app opened, so the book shows them before the
    /// helper's own list does.
    private(set) var sending: Set<String> = []
    private(set) var taken: Set<String> = []
    /// The last book that didn't go through, and why.
    var failure: QuickFailure?
    /// Counts the Gets and the copies picked in Choose a Copy that Shelfmark took, and the failed books tried again or
    /// taken off the list, so Your Requests and a book's page can read themselves again.
    private(set) var sent = 0
    /// Failed books whose Try Again or Remove is on its way.
    private(set) var changing: Set<String> = []
    @ObservationIgnored private var timer: Task<Void, Never>?

    func get(_ book: BookCard, _ format: BookFormat) {
        let get = Get(book: book, format: format)
        guard !isAsked(book, format) else { return }
        if let waiting { send(waiting) }     // The one before goes at once.
        waiting = get
        failure = nil
        timer?.cancel()
        timer = Task {
            try? await Task.sleep(for: QuickRequests.wait)
            guard !Task.isCancelled, let waiting = self.waiting, waiting == get else { return }
            send(waiting)
        }
    }

    func undo() {
        timer?.cancel()
        waiting = nil
    }

    /// Shelfmark took a copy picked in Choose a Copy.
    func picked() { sent += 1 }

    /// Has Shelfmark try a failed book's copy again.
    func tryAgain(_ task: BookDownloads.Book) { change("bookRetry", task) }

    /// Takes a failed book off the list.
    func remove(_ task: BookDownloads.Book) { change("bookRemove", task) }

    private func change(_ action: String, _ task: BookDownloads.Book) {
        guard changing.insert(task.id).inserted else { return }
        failure = nil
        Task {
            defer { changing.remove(task.id) }
            do {
                let _: Nothing = try await Helper.call(action, ["id": task.id], timeout: 60)
                sent += 1
            } catch {
                failure = QuickFailure(title: task.title, reason: changeProblem(error))
            }
        }
    }

    func isWaiting(_ book: BookCard, _ format: BookFormat) -> Bool { waiting == Get(book: book, format: format) }
    func isSending(_ book: BookCard, _ format: BookFormat) -> Bool { sending.contains(Get(book: book, format: format).key) }
    /// Shelfmark has it, or it is on its way there.
    func isAsked(_ book: BookCard, _ format: BookFormat) -> Bool {
        let key = Get(book: book, format: format).key
        return book.has(format) || taken.contains(key) || sending.contains(key) || waiting?.key == key
    }

    private func send(_ get: Get) {
        if waiting == get { waiting = nil }
        sending.insert(get.key)
        Task {
            defer { sending.remove(get.key) }
            do {
                let _: BookResults.Book = try await Helper.call("bookGet", ["hardcover": get.book.hardcover, "format": get.format.rawValue],
                                                                timeout: 600)
                taken.insert(get.key)
                sent += 1
            } catch {
                failure = QuickFailure(title: get.book.title, reason: changeProblem(error))
            }
        }
    }
}

/// A failed book on a list of downloads: a press says why it failed and offers Try Again and Remove, and so does its
/// menu. One still on its way stays as it is, and so does one from a helper that can do neither.
struct FailedBook: ViewModifier {
    let task: BookDownloads.Book
    /// Another copy arrived, and its row says so.
    let inLibrary: Bool
    @State private var gets = BookGets.shared
    @State private var isAsking = false

    init(task: BookDownloads.Book, inLibrary: Bool = false) { (self.task, self.inLibrary) = (task, inLibrary) }

    func body(content: Content) -> some View {
        if task.didntFinish, !inLibrary, let reason = task.reason {
            Button { isAsking = true } label: { content }
                .buttonStyle(Pressable())
                .disabled(gets.changing.contains(task.id))
                .contextMenu { choices }
                .alert("“\(task.title)” Didn’t Download", isPresented: $isAsking) {
                    choices
                    Button("Cancel", role: .cancel) {}
                } message: {
                    Text(!reason.isEmpty ? reason : task.state == "cancelled" ? "It was cancelled." : "Shelfmark didn’t say why.")
                }
                .task {
                    // tests/screens.py and tests/phone-screens.py: "failed:Twelfth" asks about the book whose title starts so.
                    guard let word = Preview.word("failed"), task.title.hasPrefix(word) else { return }
                    try? await Task.sleep(for: .seconds(2))
                    isAsking = true
                }
        } else {
            content
        }
    }

    @ViewBuilder private var choices: some View {
        Button("Try Again", systemImage: "arrow.clockwise") { gets.tryAgain(task) }
        Button("Remove", systemImage: "minus.circle", role: .destructive) { gets.remove(task) }
    }
}

/// "Requesting Clayface", or "Getting the ebook of Walden", with Undo while a one-tap request waits; then, if it failed,
/// which one and why. Nearly solid, as the posters under it and their names would show through its words.
struct QuickRequestBar: View {
    @State private var requests = QuickRequests.shared
    @State private var gets = BookGets.shared
    @Environment(\.colorScheme) private var scheme

    private var isEmpty: Bool { requests.waiting == nil && requests.failure == nil && gets.waiting == nil && gets.failure == nil }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 22, style: .continuous)     // A capsule at one line's height.
        Group {
            if let waiting = gets.waiting {
                line(Text("Getting the \(waiting.format.name.lowercased()) of **\(waiting.book.title)**")) { gets.undo() }
            } else if let waiting = requests.waiting {
                line(Text("Requesting **\(waiting.title)**")) { requests.undo() }
            } else if let failure = gets.failure ?? requests.failure {
                HStack(spacing: 12) {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(failure.title).fontWeight(.semibold).lineLimit(1)
                        Text(failure.reason).lineLimit(3)
                    }
                    Spacer(minLength: 4)
                    Button("OK") {
                        if gets.failure != nil { gets.failure = nil } else { requests.failure = nil }
                    }
                    .fontWeight(.semibold)
                }
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .tint(.primary)
        .padding(.horizontal, 16)
        .padding(.vertical, isEmpty ? 0 : 12)
        .frame(maxWidth: 460)
        .background(Color(white: scheme == .dark ? 0.13 : 1).opacity(0.88), in: shape)
        .glassEffect(.regular, in: shape)
        .opacity(isEmpty ? 0 : 1)
        .padding()
        .animation(Motion.layout, value: requests.waiting?.id)
        .animation(Motion.layout, value: requests.failure)
        .animation(Motion.layout, value: gets.waiting?.key)
        .animation(Motion.layout, value: gets.failure)
    }

    private func line(_ text: Text, undo: @escaping () -> Void) -> some View {
        HStack(spacing: 12) {
            ProgressView().controlSize(.small)
            text.lineLimit(1)
            Spacer(minLength: 4)
            Button("Undo", action: undo).fontWeight(.semibold)
        }
        .transition(.move(edge: .bottom).combined(with: .opacity))
    }
}

/// A title being asked for, as its page on the Mac and the iPad and its sheet on the iPhone do it: what Seerr says of it,
/// the seasons ticked, and one request at a time. A read or a request that failed can be tried again.
@Observable final class Asking {
    let title: SearchResults.Title
    /// The one season the page was opened to ask for.
    private let only: Int?
    private(set) var details: TitleDetails?
    /// Why the title couldn't be read. Nothing can be asked for until it is.
    private(set) var unread: String?
    private(set) var isReading = false
    /// The seasons ticked. Others picked after a request that failed make a new one.
    var seasons: Set<Int> {
        didSet { if failed, seasons != oldValue { (failed, said) = (false, nil) } }
    }
    /// What Seerr said to the last request, or why it didn't get there.
    private(set) var said: String?
    private(set) var isSending = false
    /// Seerr took a request since the page opened.
    private(set) var sent = false
    /// The last request didn't go through.
    private(set) var failed = false
    /// Everything there was to ask for has just been, which the next read confirms.
    private var isDone = false
    /// Seerr took a request, so the seasons left to ask for don't start ticked again.
    private var isTaken = false

    /// Opens with the request state and seasons the server read ahead, when Discover's answers brought them; `read` asks
    /// for them again as the page opens.
    init(_ title: SearchResults.Title, season: Int? = nil) {
        let kept: TitleDetails? = Screens.shared.peek("title", ["type": title.type, "id": title.id])
        self.title = title
        self.only = season
        self.details = kept
        self.seasons = kept.map { Self.starting($0.requestable, season) } ?? []
    }

    private static func starting(_ requestable: Set<Int>, _ season: Int?) -> Set<Int> {
        season.map { requestable.intersection([$0]) } ?? Preferences.startingSeasons(requestable)
    }

    var requestable: Set<Int> { details?.requestable ?? [] }
    var canSend: Bool { details?.canRequest == true && !isDone && !isSending && (title.type == "movie" || !seasons.isEmpty) }

    /// "Requested" or "In your library", once there is nothing to ask for.
    var state: String? {
        if isDone { return "Requested" }
        guard let details, !details.canRequest else { return nil }
        if sent { return "Requested" }     // The last seasons of a show that is partly in the library.
        let note = SearchResults.Title.note(details.status ?? title.status)
        return note.isEmpty ? nil : note
    }

    /// Under the button: why the title couldn't be read, what Seerr said, or why there is nothing to ask for.
    var line: String { unread ?? said ?? (state == nil ? details?.message : nil) ?? "" }

    /// The main button: what it asks for, or Try Again after a read or a request that failed.
    var button: (name: String, symbol: String) {
        if unread != nil || failed { return ("Try Again", "arrow.clockwise") }
        guard title.type == "tv", let details else { return ("Request", "plus") }
        return (seasonsName(seasons, of: Set(details.seasons.map(\.number))), "plus")
    }
    var canPress: Bool { unread == nil ? canSend : !isReading }
    /// What the button was pressed for is on its way.
    var isBusy: Bool { isSending || (unread != nil && isReading) }

    func press() async { if unread == nil { await send() } else { await read() } }

    func read() async {
        isReading = true
        defer { isReading = false }
        do {
            let found: TitleDetails = try await Helper.call("title", ["type": title.type, "id": title.id])
            // Ticks made since the page opened stay, unless the seasons that can be asked for changed.
            if details == nil || found.requestable != requestable { seasons = isTaken ? [] : Self.starting(found.requestable, only) }
            (details, unread, isDone) = (found, nil, false)
        } catch is CancellationError {
        } catch {
            if details == nil { unread = error.localizedDescription }
        }
    }

    func send() async {
        guard canSend else { return }
        isSending = true
        defer { isSending = false }
        let words: String, took: Bool
        do {
            let reply: RequestOutcome = try await Helper.call("request", [
                "type": title.type, "id": title.id,
                "seasons": title.type == "tv" ? seasons.sorted() : NSNull()], timeout: 60)
            (words, took) = (reply.words, reply.wasSent)
        } catch {
            (words, took) = (changeProblem(error), false)
        }
        if took {
            isTaken = true
            // Its row on a top list and its poster show Requested too, as after their +.
            QuickRequests.shared.requested(title)
            // With nothing left to ask for, the button changes together with the line under it. With seasons left, both
            // wait for the read that says which.
            if title.type == "movie" || seasons == requestable { (said, sent, isDone) = (words, true, true) }
        }
        let (could, before) = (details?.canRequest, requestable)
        await read()
        if took {
            (said, sent, failed) = (words, true, false)
        } else if details?.canRequest != could || requestable != before {
            QuickRequests.shared.requested(title)     // It got there after all, and the button says so.
            (said, failed) = (nil, false)
        } else {
            (said, failed) = (words, true)
        }
    }
}

extension ActiveRequest {
    /// As Discover lists it, for its page. Nil for one the selector couldn't name, which has no TMDB number.
    var listed: SearchResults.Title? {
        tmdbId.map {
            SearchResults.Title(id: $0, type: type, title: title, year: year, summary: "",
                                status: status == "Partly in your library" ? 4 : 2, picture: picture)
        }
    }
}

extension RequestStore {
    /// A show's request, while part of it is still to come.
    func request(for show: Library.Show) -> ActiveRequest? {
        active.first { $0.type == "tv" && (($0.tmdbId != nil && $0.tmdbId == show.tmdbId) || $0.tvdbId == show.tvdbId) }
    }
}

extension Library.Show {
    /// The show as Discover lists it, for its page to ask for more of it. Nil when Sonarr has no TMDB number for it.
    var listed: SearchResults.Title? {
        tmdbId.map {
            SearchResults.Title(id: $0, type: "tv", title: title, year: year > 0 ? String(year) : "", summary: overview,
                                status: 4, picture: picture, backdrop: backdrop)
        }
    }

    /// Seasons that have aired, with nothing of them in the library, and that nobody has asked for.
    @MainActor var seasonsToAskFor: [Int] {
        let request = RequestStore.shared.request(for: self)
        let asked = Set((request?.requests ?? []).filter { $0.status != "Declined" }.flatMap(\.seasons) + (request?.looking ?? []).compactMap(\.season))
        return seasons.filter { $0.number > 0 && $0.owned == 0 && !asked.contains($0.number) }.map(\.number)
    }
}

/// Beside the season on a show's page: asks for the seasons that aren't in the library, for the one on show when it is
/// among them, or for the only one. Nothing when none is missing, and before the requests are read.
struct MoreSeasonsButton: View {
    let show: Library.Show
    let season: Int
    let ask: (SearchResults.Title, Int?) -> Void

    var body: some View {
        let missing = show.seasonsToAskFor
        let one = missing.contains(season) ? season : missing.count == 1 ? missing.first : nil
        if let title = show.listed, !missing.isEmpty, RequestStore.shared.list != nil {
            Button(one.map { "Request Season \($0)" } ?? "Request More Seasons") { ask(title, one) }
        }
    }
}

/// What a show's Request button asks for: "Request Season 2", "Request All 4 Seasons", "Request 3 Seasons", or
/// "Pick Seasons" when none is ticked.
func seasonsName(_ ticked: Set<Int>, of all: Set<Int>) -> String {
    switch ticked.count {
    case 0: "Pick Seasons"
    case 1: "Request Season \(ticked.first ?? 1)"
    case all.count: "Request All \(ticked.count) Seasons"
    default: "Request \(ticked.count) Seasons"
    }
}

/// In Books' Discover on a server without a Hardcover token, which nearly all of the page comes from: what would fill it,
/// and Add Hardcover Token….
struct NeedsHardcover: View {
    // README's own address, which local/scan.sh allows.
    static let how = URL(string: "https://github.com/chetangoel01/prism/blob/main/README.md#optional-parts")!

    /// Whether the server has none.
    static var applies: Bool { !ServerParts.shared.has("hardcover") }
    static var words: String {
        "What other readers are adding, top lists and genres come from Hardcover. They show here once \(Helper.serverName) has a Hardcover token."
    }

    var body: some View {
        Text(Self.words)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        AddHardcoverToken()
            #if os(iOS)
            .buttonStyle(.glass)
            #endif
    }
}

/// Add Hardcover Token…, which opens HardcoverTokenSheet; from a server too old to take one from the apps (before
/// release 14), the README's way. None on the TV, which nobody pastes a token into. In the style of where it is.
struct AddHardcoverToken: View {
    var title = "Add Hardcover Token…"
    /// tests/screens.py's "hardcover:add" opens the sheet, and "hardcover:wrong" one Hardcover turned down.
    @State private var isAdding = Preview.word("hardcover") != nil

    var body: some View {
        #if os(tvOS)
        EmptyView()
        #else
        if ServerParts.shared.release >= 14 {
            Button(title) { isAdding = true }
                .sheet(isPresented: $isAdding) { HardcoverTokenSheet() }
        } else {
            Link("How to Add One", destination: NeedsHardcover.how)
        }
        #endif
    }
}

#if !os(tvOS)
/// A Hardcover token pasted from Hardcover's API page, sent to the server (setHardcover), which asks Hardcover whose it
/// is before keeping it: one copied wrong is turned down here, and nothing changes. The device never keeps it.
struct HardcoverTokenSheet: View {
    static let page = URL(string: "https://hardcover.app/account/api")!
    @Environment(\.dismiss) private var dismiss
    @State private var token = Preview.word("hardcover") == "wrong" ? "made-up-token" : ""
    @State private var failure: String?
    @State private var isAdding = false
    /// Whether it replaces one, such as a token Hardcover stopped taking.
    @State private var replacing = ServerParts.shared.has("hardcover")

    private var typed: String { token.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var words: String {
        "Ratings, reviews, and Discover’s trending books, top lists and genres come from Hardcover. A token is free: sign in "
            + "at hardcover.app and copy the one on its API page. It’s kept on \(Helper.serverName), not on this \(Helper.device)."
    }

    var body: some View {
        #if os(macOS)
        VStack(alignment: .leading, spacing: 14) {
            Text(replacing ? "Replace the Hardcover Token" : "Add a Hardcover Token").font(.title2.weight(.semibold))
            Text(words).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Link("Open Hardcover’s API Page", destination: Self.page)
            SecureField("Token", text: $token, prompt: Text("Paste the token"))
                .textFieldStyle(.roundedBorder)
                .onSubmit(add)
                .disabled(isAdding)
            if isAdding {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Asking Hardcover…").foregroundStyle(.secondary)
                }
            }
            if let failure { Outcome(failure).fixedSize(horizontal: false, vertical: true) }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(replacing ? "Replace" : "Add", action: add)
                    .keyboardShortcut(.defaultAction)
                    .disabled(typed.isEmpty || isAdding)
            }
        }
        .padding(20)
        .frame(width: 460)
        .task { if Preview.word("hardcover") == "wrong" { add() } }
        #else
        NavigationStack {
            Form {
                Section {
                    SecureField("Token", text: $token, prompt: Text("Paste the token"))
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .submitLabel(.done)
                        .onSubmit(add)
                        .disabled(isAdding)
                } footer: {
                    Text(words)
                }
                Section { Link("Open Hardcover’s API Page", destination: Self.page) }
                if isAdding {
                    Section {
                        HStack(spacing: 10) {
                            ProgressView()
                            Text("Asking Hardcover…").foregroundStyle(.secondary)
                        }
                    }
                }
                if let failure { Section { Outcome(failure) } }
            }
            .navigationTitle("Hardcover Token")
            .navigationBarTitleDisplayMode(.inline)
            .task { if Preview.word("hardcover") == "wrong" { add() } }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel", role: .cancel) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(replacing ? "Replace" : "Add", action: add).disabled(typed.isEmpty || isAdding)
                }
            }
        }
        #endif
    }

    private func add() {
        let typed = typed
        guard !typed.isEmpty, !isAdding else { return }
        (isAdding, failure) = (true, nil)
        Task {
            do {
                try await ServerParts.shared.addHardcover(typed)
                dismiss()
            } catch {
                failure = error.localizedDescription
            }
            isAdding = false
        }
    }
}
#endif

/// What Books says on a server that can't get books: where they come from meanwhile, and what getting them from Prism
/// takes. The Mac's under its "No Books Yet"; the phone's and iPad's say it in their own words, with the link as a
/// button.
struct NeedsShelfmark: View {
    /// Whether the server has no way to get books.
    static var applies: Bool { !ServerParts.shared.has("bookDownloads") }
    static var words: String {
        "Books and audiobooks show here once they’re in the books folder on \(Helper.serverName). To get them from Prism, "
            + "\(Helper.serverName) needs Shelfmark."
    }

    var body: some View {
        Text(Self.words)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        Link("How to Add Shelfmark", destination: NeedsHardcover.how)
    }
}

/// "chi" as Chinese. Radarr's codes are three letters; an unknown one stays as it is.
nonisolated func languageNames(_ codes: [String]) -> String {
    codes.filter { $0 != "und" }
        .map { Locale.current.localizedString(forLanguageCode: $0) ?? $0.uppercased() }
        .joined(separator: ", ")
}

/// A file's subtitles, with the language the person reads them in first: it's the one they look for.
func subtitleNames(_ codes: [String]) -> String {
    let own = Preferences.languageName(Preferences.shared.values.subtitleLanguage)
    let names = languageNames(codes).components(separatedBy: ", ")
    return (names.filter { $0 == own } + names.filter { $0 != own }).joined(separator: ", ")
}

// MARK: Explore and top lists

/// What Explore lists: movies or shows in one order, narrowed by any of genre, decade, lowest score, streaming
/// service and original language.
nonisolated struct ExploreChoice: Hashable {
    enum Order: String, CaseIterable, Identifiable {
        case popular, top, new
        var id: Self { self }
        var name: String {
            switch self {
            case .popular: "Popular"
            case .top: "Top Rated"
            case .new: "Newest"
            }
        }
        var symbol: String {
            switch self {
            case .popular: "flame"
            case .top: "star"
            case .new: "sparkles"
            }
        }
    }

    var type = "movie"
    var order = Order.popular
    var genre: Genre?
    var decade: Int?
    /// TMDB's score out of 10, at least.
    var rating: Int?
    var service: StreamingService?
    var language: String?

    static let decades = Array(stride(from: 2020, through: 1930, by: -10))
    static let ratings = [8, 7, 6]
    /// The original languages to pick from, as the helper allows them.
    static let languages = ["en", "hi", "ko", "ja", "fr", "es", "it", "de", "zh", "ta", "te", "ml", "pt", "sv", "da", "tr"]

    static func languageName(_ code: String) -> String {
        code == "zh" ? "Chinese" : Locale(identifier: "en").localizedString(forLanguageCode: code) ?? code.uppercased()
    }

    var kinds: String { type == "movie" ? "Movies" : "Shows" }
    var genreID: Int? { type == "movie" ? genre?.movie : genre?.tv }
    var isNarrowed: Bool { genre != nil || decade != nil || rating != nil || service != nil || language != nil }

    /// The page's title: what it was opened for, a genre or a service, or "Top Rated Movies".
    var title: String { genre?.name ?? service?.name ?? "\(order.name) \(kinds)" }

    /// The same choice for movies or shows; a genre only one of them has is dropped.
    func of(_ type: String) -> ExploreChoice {
        var changed = self
        changed.type = type
        if changed.genreID == nil { changed.genre = nil }
        return changed
    }

    var fields: [String: Any] {
        ["type": type, "sort": order.rawValue, "genre": genreID ?? NSNull(), "decade": decade ?? NSNull(),
         "rating": rating ?? NSNull(), "service": service?.id ?? NSNull(), "language": language ?? NSNull()]
    }
}

extension StreamingService {
    /// The ones to pick from in Settings, which come with Explore's first page.
    @MainActor static func all() async throws -> [StreamingService] {
        var fields = ExploreChoice().fields
        fields["page"] = 1
        let found: Explored = try await Helper.call("explore", fields, timeout: 40)
        guard let listed = found.services, !listed.isEmpty else { throw Helper.Failure.refused("Seerr didn’t list any.") }
        return listed
    }
}

/// Explore's titles for one choice, a page at a time as the person scrolls. A new choice
/// starts again from the first page.
@Observable final class Exploring {
    var choice: ExploreChoice {
        didSet { if choice != oldValue { startOver() } }
    }
    private(set) var titles: [SearchResults.Title] = []
    /// Genres by name, with their numbers for movies and shows.
    private(set) var genres: [Genre] = []
    private(set) var services: [StreamingService] = []
    private(set) var failure: String?
    private(set) var page = 0
    private var pages = 1
    /// Bumped by each new choice, so a page asked for before it is dropped.
    private var round = 0
    private var loading: Int?

    init(_ choice: ExploreChoice, services: [StreamingService] = []) {
        self.choice = choice
        self.services = services
    }

    var isLoading: Bool { loading == round }
    var hasMore: Bool { page < pages && failure == nil }
    /// The genres the current type has.
    var choosableGenres: [Genre] { genres.filter { choice.type == "movie" ? $0.movie != nil : $0.tv != nil } }

    func start() async {
        if genres.isEmpty, let found: Genres = try? await Helper.call("genres") { genres = Genre.all(found) }
        if page == 0 { await more() }
    }

    func more() async {
        guard loading != round, page < pages else { return }
        let mine = round
        loading = mine
        defer { if loading == mine { loading = nil } }
        var fields = choice.fields
        fields["page"] = page + 1
        do {
            let found: Explored = try await Helper.call("explore", fields, timeout: 40)
            guard mine == round else { return }
            // TMDB's pages shift as scores change, so a title can come twice.
            let seen = Set(titles.map(\.id))
            titles += found.results.filter { !seen.contains($0.id) }
            (page, pages, failure) = (found.page, found.pages, nil)
            if let listed = found.services, !listed.isEmpty { services = listed }
        } catch {
            if mine == round { failure = error.localizedDescription }
        }
    }

    func retry() async {
        failure = nil
        await more()
    }

    private func startOver() {
        round += 1
        (titles, page, pages, failure) = ([], 0, 1, nil)
        Task { await more() }
    }
}

/// A top list, read when its page opens.
@Observable final class Charting {
    let summary: ChartSummary
    private(set) var chart: Chart?
    private(set) var failure: String?

    /// Read ahead with Discover's rows, so the list opens with its rows.
    init(_ summary: ChartSummary) {
        self.summary = summary
        chart = Screens.shared.peek("chart", ["list": summary.id])
    }

    func load() async {
        do {
            chart = try await Helper.call("chart", ["list": summary.id], timeout: 60)
            failure = nil
        } catch {
            failure = error.localizedDescription
        }
    }

    /// "246 movies · Checked Dec 1": when the server last read the list.
    var detail: String {
        guard let chart else { return "\(summary.count) movies" }
        let day = Date(timeIntervalSince1970: TimeInterval(chart.updated)).formatted(.dateTime.month(.abbreviated).day())
        return "\(chart.results.count) movies · Checked \(day)"
    }

    /// Where the list itself is, to open in the browser.
    var page: URL? { chart.flatMap { OutsideLink.url($0.url) } }
}

/// How a card in Discover's Browse looks: one quiet colour and one symbol. A name not listed takes a colour by its
/// letters, so it stays the same, and a film symbol.
nonisolated struct BrowseStyle {
    let top, bottom: Color
    let symbol: String

    /// Six quiet colours, each a pair close enough to read as one. Each genre's is chosen so that, in TMDB's genres in
    /// order after Top Rated and Newest, no two cards of a colour touch side by side or one above the other in two,
    /// three or four columns (`columns` never gives more).
    private nonisolated enum Tone {
        case ember, ochre, sage, teal, indigo, plum
        var hex: (UInt32, UInt32) {
            switch self {
            case .ember: (0xC9573F, 0xB04A35)
            case .ochre: (0xC8923A, 0xAE7C2E)
            case .sage: (0x5F8E6B, 0x4F7A5B)
            case .teal: (0x3E7E8B, 0x336A76)
            case .indigo: (0x5160A8, 0x434F8F)
            case .plum: (0x8B5280, 0x74446B)
            }
        }
    }

    private static func rgb(_ hex: UInt32) -> Color {
        Color(red: Double(hex >> 16 & 0xFF) / 255, green: Double(hex >> 8 & 0xFF) / 255, blue: Double(hex & 0xFF) / 255)
    }

    private static let known: [String: (Tone, String)] = [
        "Top Rated": (.ochre, "star"), "Newest": (.indigo, "sparkles"),
        "Action": (.ember, "flame"), "Adventure": (.teal, "safari"), "Animation": (.plum, "paintpalette"),
        "Comedy": (.ochre, "face.smiling"), "Crime": (.indigo, "touchid"), "Documentary": (.sage, "video"),
        "Drama": (.teal, "theatermasks"), "Family": (.plum, "person.2"), "Fantasy": (.ochre, "wand.and.stars"),
        "History": (.ember, "building.columns"), "Horror": (.ember, "moon.haze"), "Kids": (.sage, "balloon"),
        "Music": (.indigo, "music.note"), "Mystery": (.teal, "magnifyingglass"), "News": (.plum, "newspaper"),
        "Reality": (.ochre, "camera"), "Romance": (.ember, "heart"), "Science Fiction": (.indigo, "atom"),
        "Soap": (.sage, "bubbles.and.sparkles"), "TV Movie": (.teal, "tv"), "Talk": (.plum, "mic"),
        "Thriller": (.ember, "bolt"), "War": (.indigo, "shield"), "Western": (.ochre, "sun.horizon"),
    ]
    private static let tones: [Tone] = [.ember, .ochre, .sage, .teal, .indigo, .plum]

    /// Books' genres and top lists, apart from the movies' because the same genre sits elsewhere among them: chosen the
    /// same way, for the helper's genres in order, and for the four top lists.
    private static let books: [String: (Tone, String)] = [
        "Most Read This Year": (.ochre, "flame"), "Hugo Award Winners": (.indigo, "moon.stars"),
        "Booker Prize Winners": (.ember, "rosette"), "Pulitzer Prize for Fiction": (.teal, "building.columns"),
        "Science Fiction": (.indigo, "atom"), "Fantasy": (.plum, "wand.and.stars"), "Mystery": (.teal, "magnifyingglass"),
        "Thriller": (.ember, "bolt"), "Romance": (.ochre, "heart"), "Biography & Memoir": (.sage, "person"),
        "History": (.plum, "building.columns"), "Self-Help": (.indigo, "leaf"), "Horror": (.teal, "moon.haze"),
        "Historical Fiction": (.ember, "scroll"), "Literary Fiction": (.ochre, "text.book.closed"),
        "Nonfiction": (.sage, "lightbulb"), "Psychology": (.plum, "brain.head.profile"), "Business": (.indigo, "briefcase"),
        "Science": (.teal, "flask"), "Young Adult": (.ember, "sparkles"),
    ]

    static func of(_ name: String) -> BrowseStyle { style(name, known[name], symbol: "film") }
    static func book(_ name: String) -> BrowseStyle { style(name, books[name], symbol: "book") }

    private static func style(_ name: String, _ known: (Tone, String)?, symbol: String) -> BrowseStyle {
        let (tone, symbol) = known
            ?? (tones[Int(name.unicodeScalars.reduce(0) { $0 &+ $1.value } % UInt32(tones.count))], symbol)
        return BrowseStyle(top: rgb(tone.hex.0), bottom: rgb(tone.hex.1), symbol: symbol)
    }

    /// The columns for a grid of cards `width` wide: as many as fit at `minimum` each, but never more than four, the
    /// most the colours are chosen for. Two before the width is known.
    @MainActor static func columns(_ width: CGFloat, minimum: CGFloat, spacing: CGFloat) -> [GridItem] {
        let fit = width > 0 ? Int((width + spacing) / (minimum + spacing)) : 2
        return Array(repeating: GridItem(.flexible(), spacing: spacing), count: min(4, max(1, fit)))
    }

    /// Discover's lists among the cards, before the genres. Movies or Shows is chosen in Explore.
    static let lists: [(String, ExploreChoice)] = [("Top Rated", ExploreChoice(order: .top)), ("Newest", ExploreChoice(order: .new))]
}
