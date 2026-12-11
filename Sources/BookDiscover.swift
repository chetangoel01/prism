import SwiftUI

/// Where Books' Discover goes from its rows: a book to get, a top list, a genre, or every genre.
enum BookPlace: Hashable {
    case book(BookCard)
    case chart(BookListSummary)
    case genre(String)
    case genres([String])
}

/// Books' Discover rows, from the helper's `bookBrowse`: read again after a refresh, once Shelfmark took a Get, and
/// once they are `fresh` seconds old. The helper keeps Hardcover's rows half an hour; requests and marks it reads each
/// time.
@Observable final class BookDiscovery {
    static let shared = BookDiscovery()
    private(set) var browse: BookBrowse?
    private(set) var failure: String?
    @ObservationIgnored private var readAt = Date.distantPast
    @ObservationIgnored private var readFor = (reloads: -1, sent: -1)

    func load(reloads: Int, fresh: TimeInterval = 300) async {
        let sent = BookGets.shared.sent
        guard browse == nil || readFor != (reloads, sent) || readAt.timeIntervalSinceNow < -fresh else { return }
        do {
            let found: BookBrowse = try await Helper.call("bookBrowse", timeout: 60)
            withAnimation(browse == nil ? Motion.appear : nil) { browse = found }
            // The first screenful's pages, so a book opens filled in.
            Screens.shared.readAhead("bookDetails", "hardcover", (found.featured.map(\.card) + found.trending.prefix(6) + found.next.prefix(6)).map(\.hardcover))
            (failure, readAt, readFor) = (nil, .now, (reloads, sent))
        } catch {
            if !Task.isCancelled { failure = error.localizedDescription }
        }
    }

    /// Requests still on their way, so their progress is read often.
    var isBusy: Bool { browse?.requests.contains { !["complete", "error", "cancelled"].contains($0.state ?? "") } == true }
}

/// Discover's rows under Books' title: a book trending this month, Your Requests, Trending on Hardcover, Next in Your
/// Series, Top Lists and Browse. Without a Hardcover token, only Your Requests.
struct BookDiscoverRows: View {
    let browse: BookBrowse
    @Environment(Store.self) private var store
    @State private var shelf = BookShelf.shared
    @State private var gridWidth: CGFloat = 0
    @State private var listWidth: CGFloat = 0

    init(browse: BookBrowse) { self.browse = browse }

    /// The month's first trending book not in the library.
    static func featured(_ browse: BookBrowse) -> BookDetails? {
        browse.featured.first { $0.card.library == nil } ?? browse.featured.first
    }

    var body: some View {
        if let featured = Self.featured(browse) {
            BookHero(details: featured, open: { open($0) })
                .padding(.horizontal, Look.page)
        }
        requests
        if !browse.trending.isEmpty {
            WhenSeen {
                Shelf(title: "Trending on Hardcover") {
                    ForEach(browse.trending) { book in
                        BookTile(book: book, tag: (book.count ?? 0) > 1 ? "\(book.count ?? 0) books" : "", open: open)
                    }
                }
            }
        }
        if !browse.next.isEmpty {
            WhenSeen {
                Shelf {
                    HStack(alignment: .firstTextBaseline) {
                        SectionHeader("Next in Your Series")
                        Spacer()
                        Text("After books in your library").font(.system(size: 13)).foregroundStyle(.secondary)
                    }
                } content: {
                    ForEach(browse.next) { book in
                        BookTile(book: book, tag: book.number ?? "", open: open)
                            .help([book.title, book.after.map { "After \($0)" } ?? ""].filter { !$0.isEmpty }.joined(separator: "\n"))
                    }
                }
            }
            .id("next")
        }
        if !browse.lists.isEmpty {
            VStack(alignment: .leading, spacing: 16) {
                SectionHeader("Top Lists")
                LazyVGrid(columns: BrowseStyle.columns(listWidth, minimum: 230, spacing: Look.gap), spacing: Look.gap) {
                    ForEach(browse.lists) { list in
                        Button { store.pages.append(BookPlace.chart(list)) } label: {
                            BrowseCard(name: list.name, note: list.range, style: .book(list.name))
                        }
                        .buttonStyle(Pressable())
                        .help("\(list.count) books")
                    }
                }
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { listWidth = $0 }
            }
            .padding(.horizontal, Look.page)
            .id("lists")
        }
        if !browse.genres.isEmpty {
            VStack(alignment: .leading, spacing: 16) {
                HStack(alignment: .firstTextBaseline) {
                    SectionHeader("Browse")
                    Spacer()
                    if browse.genres.count > 8 {
                        Button { store.pages.append(BookPlace.genres(browse.genres)) } label: {
                            HStack(spacing: 3) { Text("All Genres"); Image(systemName: "chevron.forward").imageScale(.small) }
                        }
                        .buttonStyle(QuietLink())
                    }
                }
                GenreGrid(genres: Array(browse.genres.prefix(8)))
            }
            .padding(.horizontal, Look.page)
            .id("browse")
        }
    }

    /// What Shelfmark is getting and has got, newest first, each with where it stands.
    @ViewBuilder private var requests: some View {
        if !browse.requests.isEmpty {
            Shelf(title: "Your Requests") {
                ForEach(browse.requests) { task in
                    BookRequestRow(task: task, inLibrary: shelf.has(task))
                }
            }
        }
    }

    private func open(_ book: BookCard) { store.open(book) }
}

extension Store {
    /// A book's page: the library's for one the person has, else its page to get it.
    func open(_ book: BookCard) {
        if let library = book.library { pages.append(BookLink(id: library)) } else { pages.append(BookPlace.book(book)) }
    }
}

/// Genre cards; a click lists the genre's books.
struct GenreGrid: View {
    let genres: [String]
    @Environment(Store.self) private var store
    @State private var width: CGFloat = 0

    var body: some View {
        LazyVGrid(columns: BrowseStyle.columns(width, minimum: 230, spacing: Look.gap), spacing: Look.gap) {
            ForEach(genres, id: \.self) { genre in
                Button { store.pages.append(BookPlace.genre(genre)) } label: { BrowseCard(name: genre, style: .book(genre)) }
                    .buttonStyle(Pressable())
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
    }
}

extension BookShelf {
    /// A download the library has, in its format: the sheet sends several authors joined with commas.
    func has(_ task: BookDownloads.Book) -> Bool {
        let format = BookFormat(rawValue: task.format ?? "") ?? .ebook
        let authors = [task.author] + task.author.components(separatedBy: ", ")
        return (books ?? []).contains { BookMatch.same(title: task.title, authors: authors, as: $0) && $0.formats.contains(format) }
    }
}

/// A book Shelfmark is getting, on a quiet card: its cover, its name, and its format with where it stands, with a bar
/// while it downloads. Amber only for one that failed.
struct BookRequestRow: View {
    let task: BookDownloads.Book
    let inLibrary: Bool

    var body: some View {
        let format = BookFormat(rawValue: task.format ?? "") ?? .ebook
        let failed = task.state == "error" || task.state == "cancelled"
        HStack(spacing: 12) {
            Picture(id: task.picture, title: task.title, symbol: format.symbol, width: 40)
                .shadow(color: .black.opacity(0.14), radius: 3, y: 1)
            VStack(alignment: .leading, spacing: 5) {
                Text(task.title).font(.system(size: 14, weight: .semibold)).lineLimit(1)
                Label(state(format), systemImage: inLibrary ? "checkmark.circle" : task.state == "queued" ? "clock" : format.symbol)
                    .font(.system(size: 13))
                    .lineLimit(1)
                    .monospacedDigit()
                    .foregroundStyle(failed ? AnyShapeStyle(Look.amber) : AnyShapeStyle(.secondary))
                if task.state == "downloading", let progress = task.progress, progress > 0 {
                    ThinBar(value: progress).padding(.top, 2)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(12)
        .frame(width: 310, height: 72, alignment: .leading)
        .background(.primary.opacity(0.05), in: .rect(cornerRadius: Look.cardRadius))
        .help([task.title, task.author, format.name, state(format)].filter { !$0.isEmpty }.joined(separator: "\n"))
    }

    /// "Ebook · Downloading · 64%", "In your library".
    private func state(_ format: BookFormat) -> String {
        if inLibrary { return "In your library" }
        let state = switch task.state {
        case "complete": "Adding to library"
        case "resolving", "locating": "Finding a copy"
        case "downloading" where (task.progress ?? 0) > 0:
            "\(task.status) · \((task.progress ?? 0).formatted(.percent.precision(.fractionLength(0))))"
        default: task.status
        }
        return "\(format.name) · \(state)"
    }
}

/// A Hardcover book on Discover, with a check once it is in the library and a clock once Shelfmark is getting it. A
/// click opens its page, or the library's; under the pointer, + gets its ebook, with a few seconds to undo.
struct BookTile: View {
    let book: BookCard
    var subtitle: String?
    /// On the cover's foot: its number in its series, or how many books the series has.
    var tag = ""
    let open: (BookCard) -> Void
    @State private var gets = BookGets.shared

    init(book: BookCard, subtitle: String? = nil, tag: String = "", open: @escaping (BookCard) -> Void) {
        (self.book, self.subtitle, self.tag, self.open) = (book, subtitle, tag, open)
    }

    var body: some View {
        let asked = BookFormat.allCases.filter { gets.isAsked(book, $0) }
        let canGet = book.library == nil && ServerParts.shared.has("bookDownloads") && Reach.shared.isOnline
        Button { open(book) } label: {
            PosterCard(picture: book.picture, symbol: "book.closed", title: book.title, subtitle: subtitle ?? book.scoreLine, tag: tag) {
                if book.library != nil {
                    Badge(symbol: "checkmark")
                } else if !asked.isEmpty {
                    Badge(symbol: "clock")
                }
            } actions: {
                if canGet, !asked.contains(.ebook) { HoverCircle(title: "Get Ebook", symbol: "plus") { gets.get(book, .ebook) } }
            }
        }
        .buttonStyle(Pressable())
        .help([book.title, book.author, book.library != nil ? "In your library" : asked.map { "\($0.name) requested" }.joined(separator: ", ")]
            .filter { !$0.isEmpty }.joined(separator: "\n"))
        .contextMenu {
            if canGet {
                ForEach(BookFormat.allCases, id: \.self) { format in
                    Button("Get \(format.name)", systemImage: format == .ebook ? "plus" : format.symbol) { gets.get(book, format) }
                        .disabled(asked.contains(format))
                }
            }
            Button(book.library == nil ? "Show Details" : "Open in Library", systemImage: "info.circle") { open(book) }
        }
    }
}

/// The month's trending book at the top of Discover, on its cover's colours: what it is, how it is rated, the start of
/// its description, and Get Ebook and Get Audiobook. Its title opens its page.
struct BookHero: View {
    let details: BookDetails
    let open: (BookCard) -> Void
    @State private var reviewing: BookReviewing?

    var body: some View {
        let card = details.card
        HStack(alignment: .bottom, spacing: 32) {
            Button { open(card) } label: {
                Picture(id: card.picture, title: card.title, symbol: "book.closed", width: 170)
                    .shadow(color: .black.opacity(0.3), radius: 18, y: 10)
            }
            .buttonStyle(Pressable())
            .help("Show Details")
            VStack(alignment: .leading, spacing: 0) {
                if let rank = details.rank {
                    Text("Trending on Hardcover · #\(rank) This Month")
                        .font(.system(size: 12, weight: .semibold))
                        .textCase(.uppercase)
                        .tracking(1.2)
                        .foregroundStyle(.secondary)
                        .padding(.bottom, 10)
                }
                Button { open(card) } label: {
                    Text(card.title).font(.system(size: 34, weight: .bold)).lineLimit(2).multilineTextAlignment(.leading)
                }
                .buttonStyle(.plain)
                .help("Show Details")
                if !card.author.isEmpty { Text(card.author).font(.system(size: 17, weight: .medium)).padding(.top, 6) }
                if !details.facts.isEmpty {
                    Text(details.facts).font(.system(size: 14)).foregroundStyle(.secondary).monospacedDigit().padding(.top, 10)
                }
                if let ratings = details.ratings, ratings.scored {
                    BookRatingLine(ratings: ratings) { reviewing = BookReviewing(ratings: ratings, source: $0) }.padding(.top, 10)
                }
                if let description = details.description, !description.isEmpty {
                    Overview(text: firstParagraph(description), color: .primary.opacity(0.85), width: 560).padding(.top, 14)
                }
                BookGetButtons(card: card, open: open).padding(.top, 24)
            }
            .padding(.bottom, 2)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .sheet(item: $reviewing) { BookReviewsSheet(title: card.title, reviewing: $0) }
    }

    /// Hardcover's descriptions often run to several paragraphs; the hero has room for the first.
    private func firstParagraph(_ text: String) -> String {
        text.components(separatedBy: "\n\n").first ?? text
    }
}

/// Get Ebook and Get Audiobook, or where each stands once asked for; "…" holds Choose a Copy… and the book's page.
/// A book in the library has Open in Library instead.
struct BookGetButtons: View {
    let card: BookCard
    var open: ((BookCard) -> Void)?
    var choose: (() -> Void)?
    @State private var gets = BookGets.shared
    @Environment(Store.self) private var store

    var body: some View {
        HStack(spacing: 12) {
            if let library = card.library {
                StatusCapsule(state: "In your library")
                Button { store.pages.append(BookLink(id: library)) } label: { Label("Open in Library", systemImage: "books.vertical") }
                    .buttonStyle(GlassButton())
            } else if ServerParts.shared.has("bookDownloads"), Reach.shared.isOnline {
                button(.ebook)
                button(.audiobook)
                if choose != nil || open != nil {
                    MoreMenu {
                        if let choose { Button("Choose a Copy…", systemImage: "list.bullet") { choose() } }
                        if let open { Button("Show Details", systemImage: "info.circle") { open(card) } }
                    }
                }
            }
        }
    }

    @ViewBuilder private func button(_ format: BookFormat) -> some View {
        if gets.isAsked(card, format) {
            let waiting = gets.isWaiting(card, format) || gets.isSending(card, format)
            StatusCapsule(state: waiting ? "Getting \(format.name)" : "\(format.name) Requested", symbol: waiting ? "ellipsis" : "clock")
        } else if format == .ebook {
            Button { gets.get(card, format) } label: { Label("Get Ebook", systemImage: "plus") }
                .buttonStyle(PrimaryButton())
        } else {
            Button { gets.get(card, format) } label: { Label("Get Audiobook", systemImage: format.symbol) }
                .buttonStyle(GlassButton())
        }
    }
}

/// A book not in the library: its cover on a blur of itself, what it is, Hardcover's score, Get Ebook and Get
/// Audiobook, its description, Ratings & Reviews beside, and the other books of its series below. Choose a Copy lists
/// Shelfmark's copies, as Books' search does.
struct BookToGetPage: View {
    let card: BookCard
    @Environment(Store.self) private var store
    @State private var loaded: BookDetails?
    /// Read ahead with Discover's rows, so the page opens filled in; then as last read.
    private var details: BookDetails? { loaded ?? Screens.shared.peek("bookDetails", ["hardcover": card.hardcover]) }
    @State private var failure: String?
    @State private var reviewing: BookReviewing?
    @State private var copies: BookResults.Book?
    @State private var findFailure: String?
    @State private var isFinding = false
    @State private var width: CGFloat = 1280
    @State private var gets = BookGets.shared

    var body: some View {
        // As it was asked for, with what Shelfmark has of it now.
        let shown = details?.card ?? card
        TitleScroll { _ in
            VStack(alignment: .leading, spacing: 32) {
                let beside = width - 2 * Look.page >= 190 + 32 + 560 + 40 + 330
                HStack(alignment: .top, spacing: 0) {
                    hero(shown)
                    if beside, let ratings = details?.ratings {
                        Spacer(minLength: 40)
                        ratingsCard(ratings).frame(width: 330)
                    }
                }
                if !beside, let ratings = details?.ratings { ratingsCard(ratings).frame(maxWidth: 560) }
            }
            .padding(.horizontal, Look.page)
            .padding(.top, 104)     // Clear of the toolbar, which the blur runs under.
            .frame(maxWidth: .infinity, alignment: .leading)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
            .background(alignment: .top) { Backdrop(picture: card.picture).frame(height: 480) }
            if let books = details?.seriesBooks, books.count > 1, let series = shown.series {
                Shelf {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        SectionHeader(series)
                        Text("\(books.count) books").font(.system(size: 15)).foregroundStyle(.secondary)
                    }
                } content: {
                    ForEach(books) { book in
                        BookTile(book: book, subtitle: BookRatings.showsHardcover ? book.score.map { "★ \($0.formatted(.number.precision(.fractionLength(1))))" } ?? "" : "",
                                 tag: book.number ?? "") { other in
                            if other.hardcover != card.hardcover { store.open(other) }
                        }
                    }
                }
            }
            if details == nil, let failure {
                Label(failure, systemImage: "exclamationmark.triangle.fill").symbolRenderingMode(.multicolor)
                    .padding(.horizontal, Look.page)
            }
        }
        .navigationTitle(card.title)
        .overlay(alignment: .bottom) { QuickRequestBar() }
        .animation(Motion.appear, value: details?.description)
        .animation(Motion.appear, value: details == nil)
        .animation(Motion.appear, value: Pictures.shared.images[card.picture ?? ""] != nil)
        .sheet(item: $reviewing) { BookReviewsSheet(title: card.title, reviewing: $0) }
        .sheet(item: $copies) { BookSheet(book: $0, owned: [], opening: .ebook) }
        .task(id: [store.reloads, gets.sent]) { await load() }
        .task {
            // tests/screens.py: "get:ebook" presses Get Ebook; "copies:1" presses Choose a Copy; "reviews:goodreads" opens
            // the Goodreads reviews the server keeps ("reviews:1" Hardcover's), once the page has its ratings.
            try? await Task.sleep(for: .seconds(2))
            if let format = Preview.word("get").flatMap(BookFormat.init(rawValue:)) { gets.get(card, format) }
            if Preview.word("copies") != nil { await choose() }
            if Preview.word("reviews") != nil { reviewing = await BookReviewing.preview { details?.ratings } }
        }
    }

    private func hero(_ card: BookCard) -> some View {
        HStack(alignment: .bottom, spacing: 32) {
            Picture(id: card.picture, title: card.title, symbol: "book.closed", width: 190)
                .shadow(color: .black.opacity(0.3), radius: 18, y: 10)
            VStack(alignment: .leading, spacing: 0) {
                Text(card.title).font(.system(size: 34, weight: .bold)).lineLimit(3).textSelection(.enabled)
                // A card that says whether the book has a subtitle lays out the title, the subtitle and the author from
                // the first frame; one that doesn't keeps a line for the subtitle until the details come.
                let known = self.card.subtitle != nil
                if known {
                    subtitle(self.card.subtitle)
                    author(card)
                }
                // What the page's answer brings, in room kept from the first frame (the facts, the ratings and three
                // lines of description), so the title, the cover and the buttons stay put as it comes.
                ZStack(alignment: .topLeading) {
                    VStack(alignment: .leading, spacing: 0) {
                        if !known {
                            Text(" ").font(.system(size: 17)).padding(.top, 4)
                            Text(" ").font(.system(size: 17, weight: .medium)).padding(.top, 10)
                        }
                        Text(" ").font(.system(size: 14)).padding(.top, 12)
                        Text(" ").font(.system(size: 14, weight: .semibold)).frame(minHeight: 16).padding(.top, 10)
                        Text(" \n \n ").font(.system(size: 15)).padding(.top, 14)
                    }
                    .hidden()
                    if let details {
                        VStack(alignment: .leading, spacing: 0) {
                            if !known {
                                subtitle(details.card.subtitle)
                                author(card)
                            }
                            if !details.facts.isEmpty {
                                Text(details.facts).font(.system(size: 14)).foregroundStyle(.secondary).monospacedDigit().padding(.top, 12)
                            }
                            if let ratings = details.ratings, ratings.scored {
                                BookRatingLine(ratings: ratings) { reviewing = BookReviewing(ratings: ratings, source: $0) }.padding(.top, 10)
                            }
                            if let description = details.description, !description.isEmpty {
                                Overview(text: description, color: .primary.opacity(0.85), width: 560).padding(.top, 14)
                            }
                        }
                        .transition(.opacity)
                    } else {
                        VStack(alignment: .leading, spacing: 0) {
                            if !known { author(card) }
                            if failure == nil { PendingLines(widths: [200, 150, 560, 560, 360], tops: [12, 10, 14, 0, 0], line: 17) }
                        }
                        .transition(.opacity)
                    }
                }
                BookGetButtons(card: card, choose: { Task { await choose() } }).padding(.top, 24)
                if card.library == nil, ServerParts.shared.has("bookDownloads"), Reach.shared.isOnline {
                    HStack(spacing: 4) {
                        Text("Gets the best English copy.")
                        Button("Choose a Copy") { Task { await choose() } }
                            .buttonStyle(.plain)
                            .foregroundStyle(.tint)
                            .disabled(isFinding)
                        if isFinding { ProgressView().controlSize(.mini) }
                    }
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .padding(.top, 12)
                    if let findFailure {
                        Label(findFailure, systemImage: "exclamationmark.triangle.fill")
                            .symbolRenderingMode(.multicolor)
                            .font(.system(size: 13))
                            .padding(.top, 6)
                    }
                }
            }
            .padding(.bottom, 2)
        }
    }

    @ViewBuilder private func subtitle(_ subtitle: String?) -> some View {
        if let subtitle, !subtitle.isEmpty {
            Text(subtitle).font(.system(size: 17)).foregroundStyle(.secondary).lineLimit(2).padding(.top, 4)
        }
    }

    @ViewBuilder private func author(_ card: BookCard) -> some View {
        if !card.author.isEmpty { Text(card.author).font(.system(size: 17, weight: .medium)).padding(.top, 10) }
    }

    private func ratingsCard(_ ratings: BookRatings) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionHeader("Ratings & Reviews")
            BookRatingsCard(ratings: ratings, fill: Color.primary.opacity(0.06)) { reviewing = BookReviewing(ratings: ratings, source: $0) }
        }
    }

    private func load() async {
        do {
            loaded = try await Helper.call("bookDetails", ["hardcover": card.hardcover], timeout: 40)
            failure = nil
        } catch {
            if !Task.isCancelled, details == nil { failure = error.localizedDescription }
        }
    }

    /// Shelfmark's book for this one, whose copies the sheet lists.
    private func choose() async {
        guard !isFinding else { return }
        isFinding = true
        findFailure = nil
        defer { isFinding = false }
        do {
            copies = try await Helper.call("bookFind", ["hardcover": card.hardcover], timeout: 60)
        } catch {
            findFailure = error.localizedDescription
        }
    }
}

/// A top list: the year's most read, or an award's winners, newest first with the year each won.
struct BookChartPage: View {
    let summary: BookListSummary
    @Environment(Store.self) private var store
    @State private var chart: BookChart?
    @State private var failure: String?

    var body: some View {
        BookGridPage(title: summary.name, detail: summary.range, books: chart?.books, failure: failure,
                     subtitle: { book in book.awarded.map { "\($0) · \(book.author)" } ?? book.scoreLine })
        .task(id: store.reloads) {
            do {
                chart = try await Helper.call("bookChart", ["list": summary.id], timeout: 40)
                failure = nil
                // Its first books' pages, as Discover's rows read theirs.
                Screens.shared.readAhead("bookDetails", "hardcover", (chart?.books ?? []).prefix(6).map(\.hardcover))
            } catch {
                if !Task.isCancelled { failure = error.localizedDescription }
            }
        }
    }
}

/// A genre's books, most read first, more as the foot of the page comes into view.
struct BookGenrePage: View {
    let genre: String
    @Environment(Store.self) private var store
    @State private var books: [BookCard]?
    @State private var page = 0
    @State private var more = false
    @State private var failure: String?

    var body: some View {
        BookGridPage(title: genre, detail: "", books: books, failure: failure, more: more ? { await load(page + 1) } : nil)
            .task(id: store.reloads) { await load(1) }
    }

    private func load(_ asked: Int) async {
        do {
            let found: BookGenre = try await Helper.call("bookGenre", ["genre": genre, "page": asked], timeout: 60)
            let seen = Set((asked == 1 ? [] : books ?? []).map(\.hardcover))
            books = (asked == 1 ? [] : books ?? []) + found.books.filter { !seen.contains($0.hardcover) }
            (page, more, failure) = (asked, found.more, nil)
            if asked == 1 { Screens.shared.readAhead("bookDetails", "hardcover", found.books.prefix(6).map(\.hardcover)) }
        } catch {
            if !Task.isCancelled { failure = error.localizedDescription }
            more = false
        }
    }
}

/// Every genre's card.
struct BookGenresPage: View {
    let genres: [String]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                Text("All Genres").font(.system(size: 30, weight: .bold)).accessibilityAddTraits(.isHeader)
                GenreGrid(genres: genres)
            }
            .padding(Look.page)
            .frame(maxWidth: .infinity, alignment: .topLeading)
        }
        .navigationTitle("All Genres")
    }
}

/// A page of books under a title: a top list or a genre.
private struct BookGridPage: View {
    let title, detail: String
    let books: [BookCard]?
    let failure: String?
    var more: (() async -> Void)?
    var subtitle: (BookCard) -> String = { $0.scoreLine }
    @Environment(Store.self) private var store

    init(title: String, detail: String, books: [BookCard]?, failure: String?, more: (() async -> Void)? = nil,
         subtitle: @escaping (BookCard) -> String = { $0.scoreLine }) {
        (self.title, self.detail, self.books, self.failure, self.more, self.subtitle) = (title, detail, books, failure, more, subtitle)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    Text(title).font(.system(size: 30, weight: .bold)).accessibilityAddTraits(.isHeader)
                    if !detail.isEmpty { Text(detail).font(.system(size: 17)).foregroundStyle(.secondary).monospacedDigit() }
                }
                if let books {
                    PosterGrid {
                        ForEach(books) { book in
                            BookTile(book: book, subtitle: subtitle(book)) { store.open($0) }
                        }
                    }
                    if let more { ProgressView().controlSize(.small).frame(maxWidth: .infinity).task { await more() } }
                }
            }
            .padding(Look.page)
            .frame(maxWidth: .infinity, alignment: .topLeading)
        }
        .navigationTitle(title)
        .overlay {
            if books == nil { Placeholder(isLoading: failure == nil, failure: failure) }
            else if books?.isEmpty == true { ContentUnavailableView("No Books Yet", systemImage: "books.vertical") }
        }
        .overlay(alignment: .bottom) { QuickRequestBar() }
    }
}
