import SwiftUI

/// The book library in Audiobookshelf, laid out as Apple's Books: what the person is listening to, then every book.
/// Discover, beside it, has books to get (BookDiscover.swift): only where the server has Hardcover or Shelfmark.
struct BooksScreen: View {
    enum Sort: String, CaseIterable { case added = "Recently Added", title = "Title", author = "Author" }
    enum Shown: String, CaseIterable { case library = "Library", discover = "Discover" }

    @Environment(Store.self) private var store
    /// What the library's covers are narrowed to.
    @State private var search = Preview.word("search") ?? ""
    @State private var finding = BookSearch()
    @AppStorage("bookSort") private var sort = Sort.added
    @State private var path = NavigationPath()
    /// Library or Discover, as this phone last showed it.
    @AppStorage("booksShown") private var savedShown = Shown.library
    /// tests/phone-screens.py's "books:discover" picks one without changing what this phone remembers.
    @State private var previewShown = Preview.word("books").flatMap { Shown(rawValue: $0.capitalized) }
    @State private var getting: BookCard?
    @State private var position = ScrollPosition()
    @Environment(\.places) private var places
    @Environment(\.openURL) private var openURL

    /// Discover shows on every server with books: without Hardcover, it says what would fill it, with Add Hardcover Token….
    private var showing: Shown { previewShown ?? savedShown }
    private var choice: Binding<Shown> {
        Binding(get: { showing }, set: { if previewShown != nil { previewShown = $0 } else { savedShown = $0 } })
    }

    var body: some View {
        NavigationStack(path: $path) {
            Group {
                if showing == .discover { discover } else { libraryPage }
            }
            .searchesBooks(showing, library: $search, any: finding)
            .navigationTitle("Books")
            .toolbar { ToolbarItem(placement: .principal) { picker } }
            .serverItem()
            .task { if store.books == nil { await store.loadBooks() } }
            .task(id: store.books != nil) {
                if path.isEmpty, let number = Preview.number("open"), number > 0,
                   let book = sorted(store.books?.books ?? []).dropFirst(number - 1).first { path.append(book) }
            }
            .libraryDestinations()
            .bookPlaces()
        }
        .environment(\.openBook, OpenBookAction { place in
            if case .book(let card) = place {
                if let book = store.books?.book(card) { path.append(book) } else { getting = card }
            } else {
                path.append(place)
            }
        })
        .sheet(item: $getting) { BookToGetSheet(card: $0) }
        .onChange(of: getting) { places?.sheet = getting.map(BookPlace.book) }
        .opensTitles(on: $path)
    }

    private var libraryPage: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                if search.isEmpty { listening }
                library
            }
            .padding(.vertical, 8)
        }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu("Sort", systemImage: "arrow.up.arrow.down") {
                    Picker("Sort By", selection: $sort) {
                        ForEach(Sort.allCases, id: \.self) { Text($0.rawValue) }
                    }
                }
            }
        }
        .refreshable { await store.pulled("books") { await store.loadBooks() } }
    }

    private var discover: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                BookDiscover(position: $position, search: finding)
            }
            .padding(.vertical, 8)
        }
        .scrollPosition($position)
        .overlay(alignment: .bottom) { QuickRequestBar() }
        .refreshable {
            await store.pulled("books") {
                async let rows: Void = BookDiscovery.shared.load(again: true)
                await store.loadBooks()
                await rows
            }
        }
    }

    private var picker: some View {
        Picker("Show", selection: choice) {
            ForEach(Shown.allCases, id: \.self) { Text($0.rawValue) }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .fixedSize()
    }

    @ViewBuilder private var listening: some View {
        let books = store.listening
        if !books.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                ShelfHeader("Continue Listening")
                Shelf(spacing: 14) {
                    ForEach(books) { ListeningTile(book: $0).posterWidth(160) }
                }
            }
        }
    }

    @ViewBuilder private var library: some View {
        let books = sorted(store.books?.books ?? [])
        VStack(alignment: .leading, spacing: 10) {
            if search.isEmpty, !books.isEmpty { ShelfHeader("Library") }
            if books.isEmpty {
                if let failure = store.booksFailure {
                    EmptyScreen(notAnswering: "Audiobookshelf", failure: failure, store: store)
                } else if store.books == nil {
                    ProgressView().frame(maxWidth: .infinity, minHeight: 300)
                } else if !search.isEmpty {
                    ContentUnavailableView.search(text: search)
                } else {
                    // Most of the screen, so it sits in the middle, as Home's does.
                    EmptyScreen(title: "No Books Yet", symbol: "books.vertical",
                                message: NeedsShelfmark.applies ? NeedsShelfmark.words : "Books you get show here.",
                                action: NeedsShelfmark.applies ? ("How to Add Shelfmark", { openURL(NeedsHardcover.how) }) : nil)
                        .containerRelativeFrame(.vertical) { length, _ in length * 0.8 }
                }
            }
            PosterGrid {
                ForEach(books) { book in
                    NavigationLink(value: book) {
                        VStack(alignment: .leading, spacing: 6) {
                            Artwork(id: book.picture, title: book.title, symbol: "book.closed", radius: 6)
                            HStack(spacing: 4) {
                                ForEach(BookFormat.allCases.filter(book.formats.contains), id: \.self) { format in
                                    Image(systemName: format == .ebook ? "book.closed.fill" : "headphones")
                                        .accessibilityLabel(format.name)
                                }
                                if let progress = book.audiobook?.progress { Text(progress).monospacedDigit() }
                            }
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            PosterWords(title: book.title, note: book.author)
                        }
                        .accessibilityElement(children: .combine)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private func sorted(_ books: [BookLibrary.Book]) -> [BookLibrary.Book] {
        let found = books.filter { $0.matches(search) }
        return switch sort {
        case .added: found.sorted { $0.added > $1.added }
        case .title: found.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        case .author: found.sorted { $0.author.localizedStandardCompare($1.author) == .orderedAscending }
        }
    }
}

/// A book being listened to, on Home and in Books: a tap goes on where the person left it, and holding it leads to its page.
struct ListeningTile: View {
    let book: BookLibrary.Book

    var body: some View {
        if let audio = book.audiobook {
            Button {
                Task { await Player.shared.play(.book(audio.item, picture: book.picture), fromStart: false) }
            } label: {
                PosterCell(picture: book.picture, title: book.title, subtitle: audio.left, symbol: "headphones",
                           progress: (audio.resumeAt ?? 0) / max(audio.duration, 1), aspect: 1)
            }
            .waitsToPlay(over: .book(audio.item))
            .buttonStyle(.plain)
            .contextMenu { NavigationLink(value: book) { Label("Go to Book", systemImage: "book.closed") } }
        }
    }
}

/// Each book's description, chapters and the rest, as last read, kept on this device so a page shows them at once
/// and offline. Read again each time a page opens: whether it can be read along with changes once it is matched.
@Observable final class BookAbouts {
    static let shared = BookAbouts()
    private(set) var found: [String: BookAbout] = [:]
    @ObservationIgnored private var loading: [String: Task<Void, Never>] = [:]
    /// Read from this device once each.
    @ObservationIgnored private var kept: [String: BookAbout?] = [:]

    subscript(id: String) -> BookAbout? {
        if let about = found[id] { return about }
        if let about = kept[id] { return about }
        let about: BookAbout? = Remembered.value("bookAbout", ["id": id])
        kept[id] = about
        return about
    }

    /// One that came with the Books screen: what its page shows, until it reads its own.
    func keep(_ about: BookAbout, for id: String) {
        if found[id] == nil { found[id] = about }
    }

    /// A helper older than this answers "Unknown action": the page shows what the library says alone.
    func load(_ id: String) async {
        let task = loading[id] ?? Task {
            if let about: BookAbout = try? await Helper.call("bookAbout", ["id": id], timeout: 60) { found[id] = about }
            loading[id] = nil
        }
        loading[id] = task
        await task.value
    }
}

/// One book: its cover, Hardcover's score and its place in a series, Play or Resume its audiobook, Read Along, Read
/// its ebook, its description, Ratings & Reviews, its chapters, and what the person has of each format.
struct BookDetail: View {
    let book: BookLibrary.Book
    @Environment(Store.self) private var store
    @Environment(\.dynamicTypeSize) private var size
    @State private var abouts = BookAbouts.shared
    @State private var deleting: Deletable?
    @State private var reviewing: BookReviewing?
    @State private var reading: Reader.Book?
    /// Read Along's place in the audiobook, for the reader about to open.
    @State private var along: Double?
    @State private var position = ScrollPosition(edge: .top)
    /// Where the KOReader sync server says the person read to.
    @State private var synced: SyncPlace?

    private var current: BookLibrary.Book { store.books?.books.first { $0.id == book.id } ?? book }

    var body: some View {
        let book = current
        let about = abouts[book.id]
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                DetailHeader(picture: book.picture, title: book.title, symbol: "book.closed",
                             facts: [book.author, book.about, about?.genres.first ?? "",
                                     Downloaded.shared.isKept(book) ? "On This \(UIDevice.current.model)" : ""],
                             aspect: book.audiobook != nil && book.ebook == nil ? 1 : 2.0 / 3) {
                    VStack(spacing: 16) {
                        if let ratings = about?.ratings { BookRatingPills(ratings: ratings) { reviewing = BookReviewing(ratings: ratings, source: $0) } }
                        buttons(book, about)
                    }
                }
                if let synced, let place = synced.place {
                    BookPlaceCard(book: book, about: about, synced: synced, place: place,
                                  listen: canReadAlong(book, about) ? { listen(book, from: $0) } : nil)
                        .pageMargins()
                }
                if !book.subtitle.isEmpty || !(about?.description ?? "").isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        if !book.subtitle.isEmpty { Text(book.subtitle).font(.body.weight(.semibold)) }
                        if let description = about?.description, !description.isEmpty { Overview(text: description) }
                    }
                    .pageMargins()
                }
                if let ratings = about?.ratings {
                    VStack(alignment: .leading, spacing: 12) {
                        Text("Ratings & Reviews").font(.title3.bold())
                        BookRatingsCard(ratings: ratings, fill: BackgroundStyle().secondary, short: true) { reviewing = BookReviewing(ratings: ratings, source: $0) }
                    }
                    .pageMargins()
                    .id("ratings")
                }
                if let audio = book.audiobook, let chapters = about?.chapters, chapters.count > 1 {
                    BookChapterList(chapters: chapters, at: audio.resumeAt, readTo: synced?.listenAt,
                                    play: { listen(book, from: $0) })
                    .id("chapters")
                }
                InfoGrid(rows: bookInformation(book, about))
            }
            .padding(.bottom, 40)
        }
        .scrollPosition($position)
        .heroBar(book.title, hasPicture: false)
        .serverItem()
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu("More", systemImage: "ellipsis") {
                    Button("Delete…", systemImage: "trash", role: .destructive) { deleting = .book(id: book.id) }
                }
                .deletes($deleting)
            }
        }
        .sheet(item: $reviewing) { BookReviewsSheet(reviewing: $0) }
        .fullScreenCover(item: $reading) { _ in ReaderScreen() }
        .onChange(of: reading) {
            guard let reading else { return }
            let time = along
            along = nil
            Task {
                if let time { await Reader.shared.readAlong(reading, from: time) } else { await Reader.shared.open(reading) }
            }
        }
        .task(id: book.id) { await abouts.load(book.id) }
        .task(id: "\(book.ebook?.item ?? "") \(Reader.shared.lastSent ?? .distantPast)") { synced = await Reader.syncPlace(book.ebook?.item) }
        .task {
            // "read:1" opens the reader, and "listen:1" with it presses Listen Along, for tests/phone-screens.py.
            // "readalong:1" presses Read Along, once the page knows the book is matched. "page:chapters" shows the page
            // from its chapters down, and "page:ratings" from Ratings & Reviews. "reviews:1" opens its Hardcover reviews,
            // "reviews:goodreads" the Goodreads ones the server keeps.
            if let page = Preview.word("page"), ["chapters", "ratings"].contains(page) {
                try? await Task.sleep(for: .seconds(2))
                position.scrollTo(id: page, anchor: UnitPoint(x: 0.5, y: 0.1))
            }
            if Preview.word("reviews") != nil {
                reviewing = await BookReviewing.preview { abouts[book.id]?.ratings }
                return
            }
            if Preview.word("readalong") != nil {
                try? await Task.sleep(for: .seconds(3))
                readAlong(book)
                return
            }
            guard Preview.word("read") != nil, let ebook = book.ebook else { return }
            try? await Task.sleep(for: .seconds(1))
            reading = Reader.Book(ebook: ebook.item, audio: book.audiobook?.item, title: book.title, picture: book.picture)
            // The cover over this page ends this task, so the rest runs on its own.
            Task {
                try? await Task.sleep(for: .seconds(3))
                await Reader.shared.turnForPreview()
                if Preview.word("listen") != nil { Reader.shared.listen() }
            }
        }
    }

    /// Play or Resume its audiobook with Download beside it, then Read Along and Read its ebook, side by side or one above
    /// the other at the largest text sizes. A book without an audiobook has Read as the main button.
    private func buttons(_ book: BookLibrary.Book, _ about: BookAbout?) -> some View {
        VStack(spacing: 10) {
            let read = Button { reading = Reader.Book(book) } label: { Label("Read", systemImage: "book") }
            HStack(alignment: .top, spacing: 12) {
                if let audio = book.audiobook {
                    PlayButton(playable: .book(audio.item, picture: book.picture), resumeAt: audio.resumeAt, duration: audio.duration)
                } else if book.ebook != nil {
                    read.buttonStyle(MainButtonStyle())
                }
                BookDownloadButton(book: book)
            }
            if book.audiobook != nil, book.ebook != nil {
                let layout = size.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: 10)) : AnyLayout(HStackLayout(spacing: 12))
                layout {
                    if canReadAlong(book, about) {
                        Button { readAlong(book) } label: { Label("Read Along", systemImage: "book.pages") }
                            .buttonStyle(GlassButtonStyle())
                    }
                    read.buttonStyle(GlassButtonStyle())
                        .accessibilityLabel(canReadAlong(book, about) ? "Read Without Listening" : "Read")
                }
            }
        }
    }

    private func canReadAlong(_ book: BookLibrary.Book, _ about: BookAbout?) -> Bool {
        about?.readAlong == .ready && book.audiobook != nil && book.ebook != nil
    }

    private func listen(_ book: BookLibrary.Book, from start: Double) {
        guard let audio = book.audiobook else { return }
        Task { await Player.shared.play(.book(audio.item, picture: book.picture), fromStart: false, at: start) }
    }

    /// The ebook at the sentence the person is at in the audiobook, which plays on from there under the text.
    private func readAlong(_ book: BookLibrary.Book) {
        guard let reader = Reader.Book(book), let audio = book.audiobook else { return }
        along = readAlongTime(audio)
        reading = reader
    }
}

/// Under a book's facts on the phone: Hardcover's mark, ★ score and how many rated it, which opens its reviews,
/// Goodreads' the same, which opens the reviews the server keeps (else its page), and its place in a series. The counts
/// go where they don't all fit, and then they run onto a second line.
struct BookRatingPills: View {
    let ratings: BookRatings
    let reviews: (RatingSource.Kind) -> Void
    @Environment(\.openURL) private var openURL

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) { pills(counts: true) }
            Flow(spacing: 8, lineSpacing: 8, alignment: .center) { pills(counts: false) }
        }
        .buttonStyle(.plain)
        .font(.subheadline.weight(.semibold))
        .monospacedDigit()
    }

    @ViewBuilder private func pills(counts: Bool) -> some View {
        if BookRatings.showsHardcover, let hardcover = ratings.hardcover, let score = hardcover.score {
            Button { reviews(.hardcover) } label: { mark(.hardcover, score, counts ? hardcover.votes : nil) }
                .accessibilityLabel("Hardcover, \(score.formatted()) out of 5, \(hardcover.counts)")
                .accessibilityHint("Opens the reviews")
        }
        if let goodreads = ratings.goodreads, let score = goodreads.score, let page = OutsideLink.url(goodreads.url) {
            let kept = goodreads.keepsReviews
            Button { if kept { reviews(.goodreads) } else { openURL(page) } } label: {
                mark(.goodreads, score, counts ? goodreads.votes : nil)
            }
            .accessibilityLabel("Goodreads, \(score.formatted()) out of 5, \(goodreads.counts)")
            .accessibilityHint(kept ? "Opens the reviews" : "Opens Goodreads")
        }
        if let series = ratings.hardcover?.series {
            Text("Book \(series.position) of \(series.count)")
                .foregroundStyle(.secondary)
                .modifier(Pill())
                .accessibilityLabel("Book \(series.position) of \(series.count) in \(series.name)")
        }
    }

    private func mark(_ kind: RatingSource.Kind, _ score: Double, _ votes: Int?) -> some View {
        HStack(spacing: 6) {
            RatingMark(kind: kind, size: 17)
            Image(systemName: "star.fill").imageScale(.small).foregroundStyle(Stars.color)
            Text(score, format: .number.precision(.fractionLength(1)))
            if let votes { Text(compactCount(votes)).fontWeight(.medium).foregroundStyle(.secondary) }
        }
        .modifier(Pill())
    }

    /// Where the pills go while the book's page is on its way, so the buttons under them don't move down when it comes.
    static var placeholder: some View {
        HStack(spacing: 8) {
            ForEach(0..<2, id: \.self) { _ in Capsule().fill(Color.primary.opacity(0.07)).frame(width: 76, height: 30) }
        }
        .accessibilityHidden(true)
    }

    private struct Pill: ViewModifier {
        func body(content: Content) -> some View {
            content.lineLimit(1).fixedSize().padding(.horizontal, 11).padding(.vertical, 3).frame(minHeight: 30)
                .background(Color.primary.opacity(0.07), in: .capsule)
        }
    }
}

/// A book's reviews as a sheet over its page: Hardcover's or the Goodreads ones the server keeps, picked in the bar
/// where both have some.
struct BookReviewsSheet: View {
    let reviewing: BookReviewing
    @State private var source: RatingSource.Kind
    /// How tall the list is, for a sheet with no reviews to fit it.
    @State private var height: CGFloat = 200
    @Environment(\.dismiss) private var dismiss

    init(reviewing: BookReviewing) {
        self.reviewing = reviewing
        _source = State(initialValue: reviewing.first)
    }

    var body: some View {
        let sources = reviewing.sources
        NavigationStack {
            ScrollView {
                BookReviewsList(ratings: reviewing.ratings, source: source).padding()
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
            }
                .navigationTitle("Reviews")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    if sources.count > 1 {
                        ToolbarItem(placement: .principal) {
                            Picker("Reviews", selection: $source) {
                                ForEach(sources, id: \.self) { Text($0.name).tag($0) }
                            }
                            .pickerStyle(.segmented)
                            .fixedSize()
                        }
                    }
                    ToolbarItem(placement: .confirmationAction) { Button("Done", systemImage: "checkmark") { dismiss() } }
                }
        }
        // With no reviews on either site, only as tall as what says so, under the bar: a detent on a phone, the ideal
        // height for the iPad's fitted sheet.
        .frame(idealHeight: reviewing.ratings.reviewed.isEmpty ? height + 70 : nil)
        .presentationDetents(reviewing.ratings.reviewed.isEmpty ? [.height(height + 70)] : [.large])
        .presentationSizing(.form.fitted(horizontal: false, vertical: reviewing.ratings.reviewed.isEmpty))
    }
}

/// Where Read Along opens a book: where its audiobook is if it plays, else where Resume picks up.
func readAlongTime(_ audio: BookLibrary.Book.Audiobook) -> Double {
    let player = Player.shared
    if player.book?.id == audio.item, player.playback != nil { return player.position }
    return audio.resumeAt ?? 0
}

/// The audiobook's chapters on its page: the one Resume picks up in is marked, with how far through it the person is,
/// and a tap plays from a chapter's start. Six at first, from just before where the person is; Show All has the rest.
/// Where the person read to, from the KOReader sync server, and where they listened to, with Listen from where they
/// read to when that is ahead: on the phone's book page and the iPad's. `listen` is nil
/// unless the book has Read Along here.
struct BookPlaceCard: View {
    let book: BookLibrary.Book
    let about: BookAbout?
    let synced: SyncPlace
    let place: SyncPlace.Place
    let listen: ((Double) -> Void)?
    var isPad = false

    var body: some View {
        let chapters = about?.chapters ?? [], audio = book.audiobook
        let heard = audio?.resumeAt
        let readTo = listen == nil ? nil : synced.listenAt.flatMap { $0 > (heard ?? 0) + 30 ? $0 : nil }
        VStack(alignment: .leading, spacing: 12) {
            row("book", "Read to \(percent(place.percentage))",
                [place.chapter, (place.mine ? "this \(UIDevice.current.model)" : place.device) + ", " + day(place.at)]) {
                Text("KOReader Sync")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(.fill.tertiary, in: .capsule)
            }
            // An audiobook not started yet has the row only for Listen from.
            if let audio, audio.duration > 0, heard != nil || readTo != nil {
                let index = heard.flatMap { heard in chapters.lastIndex { $0.start <= heard } }
                row("headphones", heard.map { "Listened to \(percent($0 / audio.duration))" } ?? "Not started",
                    [index.map { chapters[$0].title.isEmpty ? "Chapter \($0 + 1)" : chapters[$0].title } ?? "",
                     heard != nil && (audio.heard ?? 0) > 0 ? day(audio.heard ?? 0) : ""]) {
                    if let readTo, let listen, let from = chapters.lastIndex(where: { $0.start <= readTo }) {
                        Button("Listen from \(chapters[from].title.isEmpty ? "Chapter \(from + 1)" : chapters[from].title)") { listen(readTo) }
                            .lineLimit(1)
                            .font(.subheadline.weight(.semibold))
                            .buttonStyle(.borderless)
                    }
                }
            }
        }
        .padding(14)
        .frame(maxWidth: isPad ? 560 : .infinity, alignment: .leading)
        .background(isPad ? AnyShapeStyle(.white.opacity(0.1)) : AnyShapeStyle(BackgroundStyle().secondary), in: .rect(cornerRadius: 14))
    }

    /// A symbol, how far, then the rest quieter, and what goes at its end: beside it where it fits, else under it.
    private func row(_ symbol: String, _ lead: String, _ rest: [String], @ViewBuilder end: () -> some View) -> some View {
        let words = Text("\(Text(lead).fontWeight(.semibold))\(Text(([""] + [rest.filter { !$0.isEmpty }.joined(separator: " · ")]).joined(separator: ", ")).foregroundStyle(.secondary))")
        let end = end()
        return HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: symbol).keepsToItsRoom().foregroundStyle(.secondary).frame(width: 22)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) {
                    words.lineLimit(1)
                    Spacer(minLength: 8)
                    end
                }
                VStack(alignment: .leading, spacing: 6) {
                    words.lineLimit(2)
                    end
                }
            }
        }
        .font(.subheadline)
    }

    private func percent(_ fraction: Double) -> String { min(fraction, 1).formatted(.percent.precision(.fractionLength(0))) }
    private func day(_ seconds: Double) -> String { Date(timeIntervalSince1970: seconds).formatted(.dateTime.month(.abbreviated).day()) }
}

struct BookChapterList: View {
    let chapters: [BookAbout.Chapter]
    /// Where Resume picks up, if the person started it.
    let at: Double?
    /// When the sentence the person read to is read in the audiobook, with KOReader sync and Read Along.
    var readTo: Double? = nil
    let play: (Double) -> Void
    var isPad = false
    @State private var showsAll = false
    @Environment(\.dynamicTypeSize) private var size

    private static let few = 6

    /// Under each other on an iPhone at the largest sizes: a chapter's name had room for four letters beside its time.
    private var under: AnyLayout? { size.isAccessibilitySize && !isPad ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4)) : nil }

    var body: some View {
        let current = at.flatMap { at in chapters.lastIndex { $0.start <= at } }
        let read = readTo.flatMap { at in chapters.lastIndex { $0.start <= at } }
        let first = max(0, min((current ?? 0) - 1, chapters.count - Self.few))
        let rows = showsAll ? Array(chapters.indices) : Array(first..<min(first + Self.few, chapters.count))
        let counts = !numberThemselves(chapters.map(\.title))
        let line = under ?? AnyLayout(HStackLayout(alignment: .firstTextBaseline))
        VStack(alignment: .leading, spacing: isPad ? 14 : 10) {
            line {
                HStack(alignment: .firstTextBaseline) {
                    // Smaller at the largest text sizes, not in two halves beside the rest.
                    Text("Chapters").font(isPad ? .title2.bold() : .title3.bold()).lineLimit(1).minimumScaleFactor(0.5)
                        .accessibilityAddTraits(.isHeader)
                    Text(chapters.count, format: .number).font(isPad ? .title3 : .body).foregroundStyle(.secondary).monospacedDigit()
                        .fixedSize()
                }
                Spacer(minLength: 0)
                if chapters.count > Self.few {
                    Button(showsAll ? "Show Fewer" : "Show All") { withAnimation(Motion.layout) { showsAll.toggle() } }
                        .font(.subheadline.weight(.semibold))
                        .buttonStyle(.plain)
                        .foregroundStyle(.secondary)
                        .fixedSize()
                }
            }
            VStack(spacing: 0) {
                ForEach(rows, id: \.self) { index in
                    row(index, counts: counts, at: index == current ? at : nil, isReadTo: index == read)
                    if index != rows.last { Divider().padding(.leading, counts ? 40 : 0) }
                }
            }
        }
        .frame(maxWidth: isPad ? 760 : .infinity, alignment: .leading)
        .pageMargins(pad: isPad)
    }

    private func row(_ index: Int, counts: Bool, at: Double?, isReadTo: Bool) -> some View {
        let chapter = chapters[index]
        let span = max(chapter.end - chapter.start, 0)
        let title = chapter.title.isEmpty ? "Chapter \(index + 1)" : chapter.title
        let line = under ?? AnyLayout(HStackLayout(spacing: 12))
        return Button { play(chapter.start) } label: {
            HStack(spacing: 12) {
                if counts {
                    Text("\(index + 1)").font(.subheadline).foregroundStyle(.secondary).monospacedDigit().fixedSize().frame(minWidth: 28)
                }
                line {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(title).font(.body.weight(at == nil && !isReadTo ? .regular : .semibold)).lineLimit(under == nil ? 1 : 2)
                        if let at, span > 0 { Progress(fraction: (at - chapter.start) / span).frame(maxWidth: 160) }
                    }
                    Spacer(minLength: under == nil ? 12 : 0)
                    if isReadTo, at == nil {
                        Text("You read to here").font(.subheadline.weight(.medium)).foregroundStyle(.tint)
                    } else {
                        Text(at.map { timeLeft(chapter.end - $0) } ?? length(span))
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 11)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityValue(at.map { timeLeft(chapter.end - $0) } ?? length(span))
        .accessibilityHint("Plays from the start of this chapter")
    }
}

/// A book's Information, on the phone's page and the iPad's.
func bookInformation(_ book: BookLibrary.Book, _ about: BookAbout?) -> [(String, String)] {
    let audio = book.audiobook
    let day = { (seconds: Double) in Date(timeIntervalSince1970: seconds).formatted(date: .abbreviated, time: .omitted) }
    let files = about.map { $0.audioFiles > 1 ? "\($0.audioFiles) files" : "" } ?? ""
    let format = about?.ebookFormat.uppercased() ?? ""
    let genres = about?.genres ?? []
    // "42% · 12 hr 5 min left", or "Finished".
    let progress = audio.flatMap { audio in audio.progress.map { audio.finished == true ? $0 : $0 + " · " + audio.left } } ?? ""
    return [("Narrated By", audio?.narrators.formatted(.list(type: .and)) ?? ""),
            ("Series", [book.series, book.volume.isEmpty ? "" : "Book \(book.volume)"].filter { !$0.isEmpty }.joined(separator: ", ")),
            (genres.count > 1 ? "Genres" : "Genre", genres.joined(separator: ", ")),
            ("Published", about?.publishedName ?? ""),
            ("Publisher", about?.publisher ?? ""),
            ("Language", about?.languageName ?? ""),
            ("Length", audio.map { $0.duration > 0 ? length($0.duration) : "" } ?? ""),
            ("Progress", progress),
            ("Last Listened", (audio?.heard ?? 0) > 0 ? day(audio?.heard ?? 0) : ""),
            // Not on a server without the aligner, where no book can be matched (a Linux one).
            ("Read Along", book.ebook != nil && audio != nil && ServerParts.shared.has("readAlong")
                ? about?.readAlongName ?? "" : ""),
            ("Audiobook", audio.map { [fileSize($0.size), files].filter { !$0.isEmpty }.joined(separator: " · ") } ?? ""),
            ("Ebook", book.ebook.map { [fileSize($0.size), format].filter { !$0.isEmpty }.joined(separator: " · ") } ?? ""),
            ("ISBN", about?.isbn ?? ""),
            ("Added", day(book.added))]
}
