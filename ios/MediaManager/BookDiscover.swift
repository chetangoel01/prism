import SwiftUI

// Books' Discover on the iPhone and the iPad, as the Mac's (Sources/BookDiscover.swift): a search of every book
// Shelfmark finds, what Shelfmark is getting, on the iPad the month's trending book, Trending on Hardcover, Next in Your
// Series, Top Lists and Browse. A book the person has opens its library page; any other its page to get it, a sheet on
// the phone and pushed on the iPad (PadBooks.swift). Get waits a few seconds with Undo first; Choose a Copy lists
// Shelfmark's copies to pick one.

/// Where Books' Discover goes from its rows: a book to get, a top list, a genre, or every genre.
enum BookPlace: Hashable {
    case book(BookCard)
    case chart(BookListSummary)
    case genre(String)
    case genres([String])
}

/// Opens a book, a top list or a genre from Books' Discover. The Books tab sets it: a book the person has opens its
/// library page, and a book to get comes up as a sheet on the phone and is pushed on the iPad.
struct OpenBookAction {
    let open: (BookPlace) -> Void
    func callAsFunction(_ place: BookPlace) { open(place) }
}

extension EnvironmentValues {
    @Entry var openBook = OpenBookAction { _ in }
}

extension View {
    /// Books' Discover pages on a stack: a top list, a genre, every genre, and on the iPad a book to get, which the phone has
    /// in a sheet.
    func bookPlaces() -> some View {
        navigationDestination(for: BookPlace.self) { place in
            switch place {
            case .book(let card): BookToGetDestination(card: card)
            case .chart(let list): BookChartPage(summary: list)
            case .genre(let genre): BookGenrePage(genre: genre)
            case .genres(let genres): BookGenresPage(genres: genres)
            }
        }
    }
}

private struct BookToGetDestination: View {
    let card: BookCard
    @Environment(Pad.self) private var pad: Pad?

    var body: some View {
        if pad != nil { PadBookToGet(card: card) } else { BookToGetPage(card: card) }
    }
}

extension BookLibrary {
    /// The library's book that is this Hardcover one, when it has it.
    func book(_ card: BookCard) -> Book? { card.library.flatMap { id in books.first { $0.id == id } } }

    /// A download the library has, in its format: Shelfmark's tasks name several authors joined with commas.
    func has(_ task: BookDownloads.Book) -> Bool {
        let format = BookFormat(rawValue: task.format ?? "") ?? .ebook
        let authors = [task.author] + task.author.components(separatedBy: ", ")
        return books.contains { BookMatch.same(title: task.title, authors: authors, as: $0) && $0.formats.contains(format) }
    }

    /// The formats of a Shelfmark book the library already has.
    func formats(of book: BookResults.Book) -> Set<BookFormat> {
        books.filter { BookMatch.same(title: book.title, authors: book.authors, as: $0) }.reduce(into: Set()) { $0.formUnion($1.formats) }
    }
}

/// Books' Discover rows, from the helper's `bookBrowse`: read again once Shelfmark took a Get, when pulled, and once
/// they are `fresh` seconds old. The helper keeps Hardcover's rows half an hour; the requests it reads each time.
@Observable final class BookDiscovery {
    static let shared = BookDiscovery()
    private(set) var browse: BookBrowse?
    private(set) var failure: String?
    @ObservationIgnored private var readAt = Date.distantPast
    @ObservationIgnored private var readFor = -1

    func load(again: Bool = false, fresh: TimeInterval = 300) async {
        let sent = BookGets.shared.sent
        guard again || browse == nil || readFor != sent || readAt.timeIntervalSinceNow < -fresh else { return }
        do {
            let found: BookBrowse = try await Helper.call("bookBrowse", timeout: 60)
            withAnimation(browse == nil ? Motion.appear : nil) { browse = found }
            // The first screenful's pages, so a book opens filled in.
            Screens.shared.readAhead("bookDetails", "hardcover", (found.featured.map(\.card) + found.trending.prefix(6) + found.next.prefix(6)).map(\.hardcover))
            (failure, readAt, readFor) = (nil, .now, sent)
        } catch {
            if !Task.isCancelled { failure = error.localizedDescription }
        }
    }

    /// Requests still on their way, so their progress is read often.
    var isBusy: Bool { browse?.requests.contains { !["complete", "error", "cancelled"].contains($0.state ?? "") } == true }
}

/// A Shelfmark book and the format its copies sheet opens on.
struct BookChoice: Identifiable {
    let book: BookResults.Book
    let format: BookFormat
    var id: String { book.provider + book.id }
}

/// Books' search in Discover: Shelfmark's, which looks for the words once the person presses Search.
@Observable final class BookSearch {
    var words = Preview.word("search") ?? "" {
        didSet { if words.isEmpty { (results, searching, failure) = (nil, nil, nil) } }
    }
    private(set) var results: [BookResults.Book]?
    private(set) var failure: String?
    /// The words being looked for. Another search drops this one.
    private(set) var searching: String?
    /// The words the results are for.
    private(set) var searched = ""

    func run() async {
        let wanted = words.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !wanted.isEmpty else { return }
        searching = wanted
        do {
            let found: BookResults = try await Helper.call("bookSearch", ["query": wanted], timeout: 60)
            if searching == wanted { (results, searched, searching, failure) = (found.books, wanted, nil, nil) }
        } catch {
            if searching == wanted { (searching, failure) = (nil, error.localizedDescription) }
        }
    }
}

extension View {
    /// The system's search field over Books, for the half on show: it narrows the library's covers as the person types, and
    /// in Discover looks for any book. None in Discover on a server without Shelfmark.
    func searchesBooks(_ shown: BooksScreen.Shown, library: Binding<String>, any search: BookSearch) -> some View {
        modifier(SearchesBooks(shown: shown, library: library, search: search))
    }
}

private struct SearchesBooks: ViewModifier {
    let shown: BooksScreen.Shown
    @Binding var library: String
    @Bindable var search: BookSearch

    func body(content: Content) -> some View {
        if shown == .library || ServerParts.shared.has("bookDownloads") {
            content
                .searchable(text: shown == .library ? $library : $search.words,
                            placement: shown == .library ? .shelf : .navigationBarDrawer(displayMode: .always),
                            prompt: shown == .library ? "Search your books" : "Search every book")
                .onSubmit(of: .search) { if shown == .discover { Task { await search.run() } } }
        } else {
            content
        }
    }
}

/// Books' Discover under the Library | Discover picker, on the iPhone and the iPad.
struct BookDiscover: View {
    @Binding var position: ScrollPosition
    let search: BookSearch
    @Environment(Store.self) private var store
    @Environment(Pad.self) private var pad: Pad?
    @Environment(\.openBook) private var openBook
    @State private var discovery = BookDiscovery.shared
    @State private var gets = BookGets.shared
    @State private var chosen: BookChoice?
    @State private var listWidth: CGFloat = 0
    @State private var genreWidth: CGFloat = 0
    /// tests/phone-screens.py's words open a page once, not each time Discover comes back on show.
    @MainActor private static var openedForPreview = false

    @Environment(\.pageMargin) private var pageMargin
    private var margin: CGFloat { pad == nil ? pageMargin : PadLook.page }

    var body: some View {
        VStack(alignment: .leading, spacing: pad == nil ? 28 : PadLook.section) {
            if let problem = search.failure ?? (discovery.browse != nil ? discovery.failure : nil) {
                Outcome(problem)
                    .padding(.horizontal, margin)
            }
            if let results = search.results {
                found(results)
            } else if let browse = discovery.browse {
                if browse.isEmpty, NeedsHardcover.applies { nothingYet } else { rows(browse) }
            } else if let failure = discovery.failure {
                EmptyScreen(title: "Couldn’t Load Discover", symbol: "exclamationmark.triangle", message: failure,
                            action: ("Try Again", { Task { await discovery.load(again: true) } }))
            } else {
                ProgressView().frame(maxWidth: .infinity, minHeight: 300)
            }
        }
        .opacity(search.searching == nil ? 1 : 0.3)
        .overlay(alignment: .top) { if search.searching != nil { ProgressView().controlSize(.large).padding(.top, 80) } }
        .onChange(of: gets.sent) { Task { await discovery.load() } }
        // A Hardcover token just added (Add Hardcover Token…) fills the page in at once.
        .onChange(of: ServerParts.shared.has("hardcover")) { Task { await discovery.load(again: true) } }
        .task {
            // Often while Shelfmark is getting something, for its progress.
            while !Task.isCancelled {
                await discovery.load(fresh: discovery.isBusy ? 15 : 300)
                await openForPreview()
                try? await Task.sleep(for: .seconds(discovery.isBusy ? 15 : 60))
            }
        }
        .task { if search.results == nil, !search.words.isEmpty { await search.run() } }
        .sheet(item: $chosen) { BookCopiesSheet(book: $0.book, opening: $0.format) }
    }

    /// A server without Hardcover, with nothing asked for: what would fill the page, and Add Hardcover Token….
    private var nothingYet: some View {
        ContentUnavailableView {
            Label("Nothing to Discover Yet", systemImage: "sparkles")
        } description: {
            Text(NeedsHardcover.words)
        } actions: {
            AddHardcoverToken().buttonStyle(.glass)
        }
        .frame(maxWidth: 480)     // On the iPad its words would run the page's width in one line.
        .frame(maxWidth: .infinity)
        .containerRelativeFrame(.vertical) { length, _ in length * 0.75 }
    }

    @ViewBuilder private func found(_ results: [BookResults.Book]) -> some View {
        let typed = search.words.trimmingCharacters(in: .whitespacesAndNewlines)
        if results.isEmpty, typed == search.searched {
            ContentUnavailableView.search(text: search.searched)
        } else if results.isEmpty {
            ContentUnavailableView("Search Every Book", systemImage: "magnifyingglass",
                                   description: Text("Press Search to look for “\(typed)”."))
        } else {
            VStack(alignment: .leading, spacing: pad == nil ? 10 : 16) {
                header("Results")
                grid {
                    ForEach(results, id: \.self) { book in
                        let owned = store.books?.formats(of: book) ?? []
                        Button { open(book, owned: owned) } label: {
                            Tile(picture: book.picture, symbol: "book.closed", title: book.title, note: book.byline,
                                 badge: owned.isEmpty ? nil : "checkmark")
                        }
                        .buttonStyle(Pressable())
                    }
                }
            }
        }
    }

    @ViewBuilder private func rows(_ browse: BookBrowse) -> some View {
        if pad != nil, let featured = browse.featured.first(where: { $0.card.library == nil }) ?? browse.featured.first {
            PadFeaturedBook(details: featured)
        }
        if !browse.requests.isEmpty {
            VStack(alignment: .leading, spacing: pad == nil ? 10 : 14) {
                header("Your Requests")
                Shelf(spacing: pad == nil ? 12 : 18, margin: margin) {
                    ForEach(browse.requests) { task in
                        let owned = store.books?.has(task) == true
                        BookRequestRow(task: task, inLibrary: owned).modifier(FailedBook(task: task, inLibrary: owned))
                    }
                }
            }
        }
        // Hardcover not answering leaves its rows empty, which the reply doesn't otherwise say.
        if browse.trending.isEmpty, browse.featured.isEmpty, ServerParts.shared.has("hardcover") {
            HStack(spacing: 12) {
                Outcome("Hardcover isn’t answering.")
                Spacer(minLength: 0)
                Button("Try Again") { Task { await discovery.load(again: true) } }
                    .tint(pad == nil ? nil : .primary)
            }
            .padding(.horizontal, margin)
        }
        if NeedsHardcover.applies {
            VStack(alignment: .leading, spacing: 8) { NeedsHardcover() }
                .tint(pad == nil ? nil : .primary)     // The iPad's pages have no blue.
                .font(.subheadline)
                .frame(maxWidth: 560, alignment: .leading)
                .padding(.horizontal, margin)
        }
        shelf("Trending on Hardcover", browse.trending) { ($0.count ?? 0) > 1 ? "\($0.count ?? 0) books" : "" }
        shelf("Next in Your Series", browse.next) { $0.number ?? "" }.id("next")
        if !browse.lists.isEmpty {
            VStack(alignment: .leading, spacing: pad == nil ? 10 : 14) {
                header("Top Lists")
                LazyVGrid(columns: BrowseStyle.columns(listWidth, minimum: pad == nil ? 150 : 230, spacing: 12), spacing: 12) {
                    ForEach(browse.lists) { list in
                        Button { openBook(.chart(list)) } label: {
                            BrowseCard(name: list.name, style: .book(list.name), note: list.range, lines: 2)
                        }
                        .buttonStyle(Pressable())
                        .accessibilityHint("\(list.count) books")
                    }
                }
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { listWidth = $0 }
                .padding(.horizontal, margin)
            }
            .id("lists")
        }
        if !browse.genres.isEmpty {
            VStack(alignment: .leading, spacing: pad == nil ? 10 : 14) {
                HStack(alignment: .firstTextBaseline) {
                    header("Browse")
                    if browse.genres.count > 8 {
                        Button("All Genres") { openBook(.genres(browse.genres)) }
                            .buttonStyle(.plain)
                            .foregroundStyle(.secondary)
                            .padding(.trailing, margin)
                    }
                }
                GenreGrid(genres: Array(browse.genres.prefix(8)))
            }
            .id("browse")
        }
    }

    /// A row of Hardcover's books, left out when it has none; `tag` goes on each cover's corner.
    @ViewBuilder private func shelf(_ title: String, _ books: [BookCard], tag: @escaping (BookCard) -> String) -> some View {
        if !books.isEmpty {
            VStack(alignment: .leading, spacing: pad == nil ? 10 : 14) {
                header(title)
                Shelf(spacing: pad == nil ? 12 : 18, margin: margin) {
                    ForEach(books) { book in
                        BookTile(book: book, tag: tag(book)).posterWidth(pad == nil ? 128 : PadLook.poster)
                    }
                }
            }
        }
    }

    @ViewBuilder private func header(_ title: String) -> some View {
        if pad == nil { ShelfHeader(title) } else { SectionTitle(title).frame(maxWidth: .infinity, alignment: .leading) }
    }

    @ViewBuilder private func grid(@ViewBuilder content: @escaping () -> some View) -> some View {
        if pad == nil { PosterGrid(content: content) } else { PadPosterGrid(content: content) }
    }

    /// A result's copies, on the format the library doesn't have yet.
    private func open(_ book: BookResults.Book, owned: Set<BookFormat>) {
        chosen = BookChoice(book: book, format: owned.contains(.ebook) && !owned.contains(.audiobook) ? .audiobook : .ebook)
    }

    /// tests/phone-screens.py: "book:446681" opens that book's page, "list:hugo" a top list, "genre:Fantasy" a genre,
    /// and "scroll:next" shows Discover from Next in Your Series down.
    private func openForPreview() async {
        guard !Self.openedForPreview, let browse = discovery.browse else { return }
        Self.openedForPreview = true
        let books = browse.featured.map(\.card) + browse.trending + browse.next
        if let id = Preview.number("book"), let card = books.first(where: { $0.hardcover == id }) {
            // "after:N" opens it N seconds after the rows came, as a tap would.
            if let seconds = Preview.number("after") { try? await Task.sleep(for: .seconds(seconds)) }
            openBook(.book(card))
        } else if let id = Preview.word("list"), let list = browse.lists.first(where: { $0.id == id }) {
            openBook(.chart(list))
        } else if let genre = Preview.word("genre") {
            openBook(.genre(genre.replacingOccurrences(of: "_", with: " ")))
        } else if let row = Preview.word("scroll") {
            try? await Task.sleep(for: .seconds(1))
            position.scrollTo(id: row, anchor: .top)
        }
    }
}

/// Genre cards; a tap lists the genre's books.
struct GenreGrid: View {
    let genres: [String]
    @Environment(Pad.self) private var pad: Pad?
    @Environment(\.openBook) private var openBook
    @State private var width: CGFloat = 0

    var body: some View {
        LazyVGrid(columns: BrowseStyle.columns(width, minimum: pad == nil ? 150 : 230, spacing: 12), spacing: 12) {
            ForEach(genres, id: \.self) { genre in
                Button { openBook(.genre(genre)) } label: { BrowseCard(name: genre, style: .book(genre), lines: 2) }
                    .buttonStyle(Pressable())
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .pageMargins(pad: pad != nil)
    }
}

/// A book Shelfmark is getting, on a quiet card: its cover, its name, and its format with where it stands, with a bar
/// while it downloads. Orange only for one that failed. Larger text makes it taller, every one in the row alike.
struct BookRequestRow: View {
    let task: BookDownloads.Book
    let inLibrary: Bool
    /// Its name, its state and the bar.
    @ScaledMetric(relativeTo: .subheadline) private var words: CGFloat = 52
    @Environment(Pad.self) private var pad: Pad?
    @Environment(\.dynamicTypeSize) private var size

    var body: some View {
        let format = BookFormat(rawValue: task.format ?? "") ?? .ebook
        let failed = task.didntFinish && !inLibrary
        HStack(spacing: 12) {
            Artwork(id: task.picture, title: task.title, symbol: format.symbol, radius: 4).frame(width: 40)
            VStack(alignment: .leading, spacing: 4) {
                Text(task.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                let symbol = inLibrary ? "checkmark.circle" : task.state == "queued" ? "clock" : format.symbol
                let (long, short) = states(format)
                // The shorter line where the longer doesn't fit, as on the phone's narrower card.
                ViewThatFits(in: .horizontal) {
                    Label(long, systemImage: symbol).lineLimit(1)
                    Label(short, systemImage: symbol).lineLimit(1)
                }
                .font(.footnote)
                .monospacedDigit()
                .foregroundStyle(failed ? AnyShapeStyle(Color.amber) : AnyShapeStyle(.secondary))
                if task.state == "downloading", let progress = task.progress, progress > 0 {
                    Progress(fraction: progress, tint: .accentColor, name: "Downloaded").padding(.top, 3)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(12)
        .frame(width: size.isAccessibilitySize ? 330 : pad == nil ? 264 : 310, height: max(24 + words, 76), alignment: .leading)
        .background(Color.primary.opacity(0.05), in: .rect(cornerRadius: 16, style: .continuous))
        .accessibilityElement(children: .combine)
    }

    /// "Ebook · Downloading · 64%", or "Ebook · 64%" over the bar; "Ebook · Finding a copy", or "Finding a copy" beside
    /// the format's symbol; "In your library".
    private func states(_ format: BookFormat) -> (String, String) {
        if inLibrary { return ("In your library", "In your library") }
        let percent = percentDone(task.progress ?? 0)
        let state = switch task.state {
        case "complete": "Adding to library"
        case "resolving", "locating": "Finding a copy"
        case "downloading" where (task.progress ?? 0) > 0: "\(task.status) · \(percent)"
        default: task.status
        }
        let short = task.state == "downloading" && (task.progress ?? 0) > 0 ? "\(format.name) · \(percent)" : state
        return ("\(format.name) · \(state)", short)
    }
}

/// A Hardcover book on Discover, with a check once it is in the library and a clock once Shelfmark is getting it. A tap
/// opens its page, or the library's; the + on its corner gets its ebook, with a few seconds to undo. On the iPad the +
/// shows only under a pointer.
struct BookTile: View {
    let book: BookCard
    var subtitle: String?
    /// On the cover's corner: its number in its series, or how many books the series has.
    var tag = ""
    @Environment(\.openBook) private var openBook
    @Environment(Pad.self) private var pad: Pad?
    @State private var gets = BookGets.shared
    @State private var isHovered = false

    var body: some View {
        let asked = BookFormat.allCases.filter { gets.isAsked(book, $0) }
        let canGet = book.library == nil && ServerParts.shared.has("bookDownloads")
        Button { openBook(.book(book)) } label: {
            Tile(picture: book.picture, symbol: "book.closed", title: book.title, note: subtitle ?? book.scoreLine,
                 badge: book.library != nil ? "checkmark" : asked.isEmpty ? nil : "clock")
                .overlay(alignment: .topLeading) {
                    if !tag.isEmpty {
                        Text(tag).font(.caption2.weight(.bold)).monospacedDigit()
                            .padding(.horizontal, 6).padding(.vertical, 3)
                            .background(.ultraThinMaterial, in: .rect(cornerRadius: 5, style: .continuous))
                            .padding(6)
                    }
                }
        }
        .buttonStyle(Pressable())
        .overlay(alignment: .topLeading) {
            if canGet, !asked.contains(.ebook), pad == nil || isHovered {
                AddButton(label: "Get the ebook of \(book.title)") { gets.get(book, .ebook) }
                    .padding(6)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                    .aspectRatio(2.0 / 3, contentMode: .fit)
                .transition(.scale.combined(with: .opacity))
            }
        }
        .contextMenu {
            if canGet {
                ForEach(BookFormat.allCases, id: \.self) { format in
                    Button("Get \(format.name)", systemImage: format == .ebook ? "plus" : format.symbol) { gets.get(book, format) }
                        .disabled(asked.contains(format))
                }
            }
        }
        .onHover { isHovered = $0 }
        .animation(Motion.layout, value: asked)
        .animation(Motion.hover, value: isHovered)
        .sensoryFeedback(.success, trigger: asked.contains(.ebook)) { _, now in now }
    }
}

/// Get Ebook and Get Audiobook, or where each stands once asked for: "Getting Ebook" while it waits to be sent and
/// Shelfmark looks, then "Ebook Requested". A book in the library has Open in Library instead.
struct BookGetButtons: View {
    let card: BookCard
    @Environment(\.openBook) private var openBook
    @Environment(\.dynamicTypeSize) private var size
    @State private var gets = BookGets.shared

    var body: some View {
        // Side by side, or one above the other at the largest text sizes.
        let layout = size.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: 10)) : AnyLayout(HStackLayout(spacing: 12))
        layout {
            if card.library != nil {
                status("In your library", symbol: "checkmark")
                Button { openBook(.book(card)) } label: { Label("Open in Library", systemImage: "books.vertical") }
                    .buttonStyle(GlassButtonStyle())
            } else if ServerParts.shared.has("bookDownloads") {
                button(.ebook)
                button(.audiobook)
            }
        }
        .animation(Motion.layout, value: BookFormat.allCases.map { gets.isAsked(card, $0) })
    }

    @ViewBuilder private func button(_ format: BookFormat) -> some View {
        if gets.isAsked(card, format) {
            let waiting = gets.isWaiting(card, format) || gets.isSending(card, format)
            status(waiting ? "Getting \(format.name)" : "\(format.name) Requested", symbol: waiting ? "ellipsis" : "clock")
        } else if format == .ebook {
            Button { gets.get(card, format) } label: { Label("Get Ebook", systemImage: "plus") }
                .buttonStyle(MainButtonStyle())
        } else {
            Button { gets.get(card, format) } label: { Label("Get Audiobook", systemImage: format.symbol) }
                .buttonStyle(GlassButtonStyle())
        }
    }

    private func status(_ text: String, symbol: String) -> some View {
        Label(text, systemImage: symbol)
            .font(.headline)
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            .frame(maxWidth: .infinity, minHeight: 50)
            .glassEffect(.regular, in: .capsule)
    }
}

/// A book to get on the phone, as a sheet: its page, and the pages of its series' other books in turn.
struct BookToGetSheet: View {
    let card: BookCard
    @Environment(Store.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var path = NavigationPath()

    var body: some View {
        NavigationStack(path: $path) {
            BookToGetPage(card: card) { dismiss() }
                .navigationDestination(for: BookCard.self) { BookToGetPage(card: $0) }
                .navigationDestination(for: BookLibrary.Book.self) { BookDetail(book: $0) }
        }
        .environment(\.openBook, OpenBookAction { place in
            guard case .book(let other) = place, other.hardcover != card.hardcover || other.library != nil else { return }
            if let book = store.books?.book(other) { path.append(book) } else { path.append(other) }
        })
    }
}

/// A book not in the library, on the phone: its cover on a blur of itself, what it is, Hardcover's score and its place
/// in a series, Ebook and Audiobook, Choose a Copy, its description, Ratings & Reviews and the other books of its
/// series. `close` is the sheet's own first page's.
struct BookToGetPage: View {
    let card: BookCard
    var close: (() -> Void)?
    @State private var loaded: BookDetails?
    /// Read ahead with Discover's rows, so the page opens filled in; then as last read.
    private var details: BookDetails? { loaded ?? Screens.shared.peek("bookDetails", ["hardcover": card.hardcover]) }
    @State private var failure: String?
    @State private var reviewing: BookReviewing?
    @State private var copies = BookCopies()
    @State private var gets = BookGets.shared

    var body: some View {
        // As it was asked for, with what Shelfmark has of it now.
        let shown = details?.card ?? card
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                DetailHeader(picture: shown.picture, title: shown.title, symbol: "book.closed",
                             facts: [shown.author, shown.year.map(String.init) ?? "", details?.genre ?? "",
                                     details?.pages.map { "\($0) pages" } ?? ""]) {
                    VStack(spacing: 16) {
                        if let ratings = details?.ratings {
                            BookRatingPills(ratings: ratings) { reviewing = BookReviewing(ratings: ratings, source: $0) }
                        } else if details == nil {
                            BookRatingPills.placeholder
                        }
                        VStack(spacing: 10) {
                            BookGetButtons(card: shown)
                            if shown.library == nil, ServerParts.shared.has("bookDownloads") {
                                ChooseACopy(copies: copies, card: shown)
                            }
                        }
                    }
                }
                if let description = details?.description, !description.isEmpty {
                    Overview(text: description).pageMargins()
                }
                if let ratings = details?.ratings {
                    VStack(alignment: .leading, spacing: 12) {
                        Text("Ratings & Reviews").font(.title3.bold())
                        BookRatingsCard(ratings: ratings, fill: BackgroundStyle().secondary, short: true) { reviewing = BookReviewing(ratings: ratings, source: $0) }
                    }
                    .pageMargins()
                }
                if let books = details?.seriesBooks, books.count > 1, let series = shown.series {
                    VStack(alignment: .leading, spacing: 10) {
                        ShelfHeader(series)
                        Shelf {
                            ForEach(books) { book in
                                BookTile(book: book, subtitle: BookRatings.showsHardcover ? book.score.map { "★ \($0.formatted(.number.precision(.fractionLength(1))))" } ?? "" : "",
                                         tag: book.number ?? "")
                                    .posterWidth(112)
                            }
                        }
                    }
                }
                if details == nil {
                    Group {
                        if let failure { Outcome(failure) }
                        else { ProgressView() }
                    }
                    .frame(maxWidth: .infinity)
                }
            }
            .padding(.bottom, 40)
        }
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if let close {
                ToolbarItem(placement: .cancellationAction) { Button("Close", systemImage: "xmark", action: close) }
            }
        }
        .overlay(alignment: .bottom) { QuickRequestBar() }
        .animation(Motion.appear, value: details?.description)
        .sheet(item: $reviewing) { BookReviewsSheet(reviewing: $0) }
        .sheet(item: $copies.found) { BookCopiesSheet(book: $0, opening: .ebook) }
        .task { await load() }
        .onChange(of: gets.sent) { Task { await load() } }
        .task {
            // tests/phone-screens.py: "get:ebook" presses Ebook, "copies:1" Choose a Copy, and "reviews:goodreads" opens the
            // Goodreads reviews the server keeps ("reviews:1" Hardcover's), on the sheet's first page.
            guard close != nil else { return }
            try? await Task.sleep(for: .seconds(2))
            if let format = Preview.word("get").flatMap(BookFormat.init(rawValue:)) { gets.get(card, format) }
            if Preview.word("copies") != nil { await copies.find(card) }
            if Preview.word("reviews") != nil { reviewing = await BookReviewing.preview { details?.ratings } }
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
}

extension BookDetails {
    /// Its first genre, capitalised: Hardcover's tags after it are often written in lower case ("litrpg").
    var genre: String? { genres?.first.map { $0.prefix(1).uppercased() + $0.dropFirst() } }
}

/// Finding Shelfmark's book for a Hardcover one, whose copies the copies sheet lists.
@Observable final class BookCopies {
    var found: BookResults.Book?
    private(set) var isFinding = false
    private(set) var failure: String?

    func find(_ card: BookCard) async {
        guard !isFinding else { return }
        isFinding = true
        failure = nil
        defer { isFinding = false }
        do {
            found = try await Helper.call("bookFind", ["hardcover": card.hardcover], timeout: 60)
        } catch {
            failure = error.localizedDescription
        }
    }
}

/// "Gets the best English copy. Choose a Copy", under a book's Get buttons; why Shelfmark couldn't find it, if it
/// couldn't.
struct ChooseACopy: View {
    let copies: BookCopies
    let card: BookCard
    var onPicture = false

    var body: some View {
        VStack(alignment: onPicture ? .leading : .center, spacing: 6) {
            Flow(spacing: 4, lineSpacing: 2, alignment: onPicture ? .leading : .center) {
                Text("Gets the best English copy.").foregroundStyle(.secondary)
                Button("Choose a Copy") { Task { await copies.find(card) } }
                    .buttonStyle(.plain)
                    .fontWeight(.semibold)
                    .foregroundStyle(onPicture ? AnyShapeStyle(.white) : AnyShapeStyle(.tint))
                    .disabled(copies.isFinding)
                if copies.isFinding { ProgressView().controlSize(.mini) }
            }
            if let failure = copies.failure {
                Outcome(failure)
                    .multilineTextAlignment(onPicture ? .leading : .center)
            }
        }
        .font(onPicture ? .subheadline : .footnote)
    }
}

/// Both formats of one Shelfmark book, as the Mac's BookSheet: each format's copies, the most seeded first, to pick one
/// and download it. Downloads only a copy the person picked, for the format on show, at most once per format.
struct BookCopiesSheet: View {
    let book: BookResults.Book
    let opening: BookFormat
    @Environment(Store.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var picked: BookFormat?
    /// Each format's copies, kept apart so a list that arrives late never shows under the other format.
    @State private var releases: [BookFormat: [BookReleases.Release]] = [:]
    @State private var failures: [BookFormat: String] = [:]
    @State private var added: Set<BookFormat> = []
    @State private var selection: String?
    @State private var sendFailure: String?
    @State private var isSending = false

    private var format: BookFormat { picked ?? opening }

    private func fields(_ format: BookFormat) -> [String: Any] {
        ["provider": book.provider, "id": book.id, "title": book.title, "author": book.author, "format": format.rawValue,
         "picture": book.picture ?? NSNull()]
    }

    var body: some View {
        let owned = store.books?.formats(of: book) ?? []
        NavigationStack {
            List {
                Section {
                    HStack(spacing: 14) {
                        Artwork(id: book.picture, title: book.title, symbol: format.symbol, radius: 6).frame(width: 56)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(book.title).font(.headline).lineLimit(3)
                            if !book.byline.isEmpty { Facts(book.byline).font(.subheadline).foregroundStyle(.secondary) }
                        }
                    }
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets())
                    .listRowSeparator(.hidden)
                    Picker("Format", selection: Binding(get: { format }, set: { choose($0) })) {
                        ForEach(BookFormat.allCases, id: \.self) { Text($0.name) }
                    }
                    .pickerStyle(.segmented)
                    .disabled(isSending)
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets(top: 12, leading: 0, bottom: 0, trailing: 0))
                } footer: {
                    if owned.contains(format) { Label("Already in your library", systemImage: "checkmark.circle.fill") }
                }
                copies
            }
            .navigationTitle("Choose a Copy")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(added.isEmpty ? "Cancel" : "Done", systemImage: added.isEmpty ? "xmark" : "checkmark") { dismiss() }
                        .disabled(isSending)
                }
                ToolbarItem(placement: .confirmationAction) {
                    if isSending {
                        ProgressView()
                    } else if !added.contains(format) {
                        Button("Download") { Task { await send() } }
                            .buttonStyle(.glassProminent)
                            .disabled(selection == nil)
                    }
                }
            }
            .safeAreaInset(edge: .bottom) {
                if added.contains(format) || sendFailure != nil {
                    Outcome(added.contains(format) ? "Added" : sendFailure ?? "", isDone: added.contains(format))
                        .font(.subheadline.weight(.medium))
                        .padding(.horizontal, 16)
                        .padding(.vertical, 12)
                        .glassEffect(.regular, in: .capsule)
                        .padding()
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
        }
        .animation(Motion.appear, value: added)
        .animation(Motion.appear, value: sendFailure)
        .interactiveDismissDisabled(isSending)
        .task(id: format) { await load(format) }
    }

    @ViewBuilder private var copies: some View {
        if let releases = releases[format] {
            if releases.isEmpty {
                ContentUnavailableView(format == .ebook ? "No Ebooks Found" : "No Audiobooks Found", systemImage: "magnifyingglass")
                    .listRowBackground(Color.clear)
            } else {
                Section {
                    ForEach(releases.sorted { $0.seeders > $1.seeders }) { release in
                        Button { selection = release.id } label: { row(release) }
                            .buttonStyle(.plain)
                            .disabled(isSending || added.contains(format))
                    }
                }
            }
        } else if let failure = failures[format] {
            Outcome(failure)
        } else {
            VStack(spacing: 10) {
                ProgressView()
                Text("Looking for copies. This can take up to a minute.").font(.footnote).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 30)
            .listRowBackground(Color.clear)
        }
    }

    /// Its name, then "EPUB · English · 2.1 MB · 34 seeds · source".
    private func row(_ release: BookReleases.Release) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(release.title).font(.subheadline).lineLimit(2)
                Text([release.format.uppercased(), release.language, release.size,
                      release.seeders == 1 ? "1 seed" : "\(release.seeders) seeds", release.indexer]
                    .filter { !$0.isEmpty }.joined(separator: " · "))
                    .font(.footnote).foregroundStyle(.secondary).monospacedDigit().lineLimit(1)
            }
            Spacer(minLength: 8)
            Image(systemName: "checkmark").fontWeight(.semibold).foregroundStyle(.tint)
                .opacity(selection == release.id ? 1 : 0)
        }
        .contentShape(.rect)
        .accessibilityAddTraits(selection == release.id ? .isSelected : [])
    }

    private func choose(_ new: BookFormat) {
        guard new != format, !isSending else { return }
        picked = new
        selection = nil
        sendFailure = nil
    }

    private func load(_ asked: BookFormat) async {
        guard releases[asked] == nil else { return }
        failures[asked] = nil
        do {
            let reply: BookReleases = try await Helper.call("bookReleases", fields(asked), timeout: 200)
            releases[asked] = reply.releases
            // tests/phone-screens.py: "pick:1" picks the most seeded copy and presses Download, on the stand-in.
            let sorted = reply.releases.sorted { $0.seeders > $1.seeders }
            if let n = Preview.number("pick"), asked == opening, sorted.indices.contains(n - 1) {
                selection = sorted[n - 1].id
                await send()
            }
        } catch {
            // Switching format cancels this read; it starts again on the way back.
            if !Task.isCancelled { failures[asked] = error.localizedDescription }
        }
    }

    private func send() async {
        let asked = format
        guard let selection, !isSending, !added.contains(asked), releases[asked]?.contains(where: { $0.id == selection }) == true
        else { return }
        isSending = true
        sendFailure = nil
        defer { isSending = false }
        do {
            let _: Nothing = try await Helper.call("bookDownload", fields(asked).merging(["release": selection]) { $1 }, timeout: 400)
            added.insert(asked)
            BookGets.shared.picked()
        } catch {
            sendFailure = changeProblem(error)
        }
    }
}

/// A top list: the year's most read, or an award's winners, newest first with the year each won.
struct BookChartPage: View {
    let summary: BookListSummary
    @State private var chart: BookChart?
    @State private var failure: String?

    var body: some View {
        BookGridPage(title: summary.name, detail: summary.range, books: chart?.books, failure: failure, retry: load,
                     subtitle: { book in book.awarded.map { "\(String($0)) · \(book.author)" } ?? book.scoreLine })
            .task { await load() }
    }

    private func load() async {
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

/// A genre's books, most read first, more as the foot of the page comes into view.
struct BookGenrePage: View {
    let genre: String
    @State private var books: [BookCard]?
    @State private var page = 0
    @State private var more = false
    @State private var failure: String?

    var body: some View {
        BookGridPage(title: genre, detail: "", books: books, failure: failure, retry: { await load(1) },
                     more: more ? { await load(page + 1) } : nil)
            .task { if books == nil { await load(1) } }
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
    @Environment(Pad.self) private var pad: Pad?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if pad != nil { Text("All Genres").font(.largeTitle.bold()).padding(.horizontal, PadLook.page) }
                GenreGrid(genres: genres)
            }
            .padding(.vertical, pad == nil ? 8 : 16)
        }
        .navigationTitle(pad == nil ? "All Genres" : "")     // The iPad's page says it itself.
        .navigationBarTitleDisplayMode(pad == nil ? .large : .inline)
        .serverItem()
    }
}

/// A page of books under a title: a top list or a genre.
private struct BookGridPage: View {
    let title, detail: String
    let books: [BookCard]?
    let failure: String?
    let retry: () async -> Void
    var more: (() async -> Void)?
    var subtitle: (BookCard) -> String = { $0.scoreLine }
    @Environment(Pad.self) private var pad: Pad?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: pad == nil ? 18 : 24) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(pad == nil ? .title2.bold() : .largeTitle.bold()).accessibilityAddTraits(.isHeader)
                    if !detail.isEmpty { Text(detail).font(pad == nil ? .subheadline : .title3).foregroundStyle(.secondary).monospacedDigit() }
                }
                .pageMargins(pad: pad != nil)
                if let books {
                    if pad == nil {
                        PosterGrid { tiles(books) }
                    } else {
                        PadPosterGrid { tiles(books) }
                    }
                    if let more { ProgressView().frame(maxWidth: .infinity).padding(.vertical, 24).task { await more() } }
                }
            }
            .padding(.vertical, pad == nil ? 8 : 16)
            .fillsPage()
        }
        // Not on the iPad: a name in its bar takes a row of its own under the tabs.
        .nameInBar(pad == nil ? title : "", after: 40)
        .serverItem()
        .overlay {
            if books == nil {
                if let failure {
                    EmptyScreen(title: "Couldn’t Load These", symbol: "exclamationmark.triangle", message: failure,
                                action: ("Try Again", { Task { await retry() } }))
                } else {
                    ProgressView()
                }
            } else if books?.isEmpty == true {
                ContentUnavailableView("No Books Yet", systemImage: "books.vertical")
            }
        }
        .overlay(alignment: .bottom) { QuickRequestBar() }
    }

    private func tiles(_ books: [BookCard]) -> some View {
        ForEach(books) { book in BookTile(book: book, subtitle: subtitle(book)) }
    }
}
