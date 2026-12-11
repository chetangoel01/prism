import SwiftUI

nonisolated enum BookFormat: String, CaseIterable, Hashable {
    case ebook, audiobook
    var name: String { self == .ebook ? "Ebook" : "Audiobook" }
    var symbol: String { self == .ebook ? "book.closed" : "headphones" }
}

/// The helper's `bookLibrary` reply: one entry per book, whichever formats and folders it has in Audiobookshelf.
nonisolated struct BookLibrary: Codable {
    struct Book: Codable, Identifiable, Hashable {
        /// `item` is the format's own item in Audiobookshelf, which can differ from the book's.
        struct Ebook: Codable, Hashable {
            let item: String
            let size: Int
        }
        struct Audiobook: Codable, Hashable {
            let item: String
            let size: Int
            let duration: Double
            let narrators: [String]
            /// Where the person is in it, whether they finished it, and when they last listened (0 if they
            /// took it off Continue Listening).
            let place: Double?
            let finished: Bool?
            let heard: Double?

            /// Where Play picks up: nowhere for a book not started or finished.
            var resumeAt: Double? { (place ?? 0) > 0 && finished != true ? place : nil }
            /// "12 hr 5 min left", as a movie's.
            var left: String { timeLeft(duration - (resumeAt ?? 0)) }
        }
        let id, title, subtitle: String
        let authors: [String]
        let year, series, volume: String
        let ebook: Ebook?
        let audiobook: Audiobook?
        let added: Double
        let picture: String?

        var author: String { authors.joined(separator: ", ") }
        var formats: Set<BookFormat> { Set([ebook == nil ? nil : .ebook, audiobook == nil ? nil : .audiobook].compactMap(\.self)) }
        /// "Sherlock Holmes 2 · 1890", the series and volume, then the year.
        var about: String {
            [[series, volume].filter { !$0.isEmpty }.joined(separator: " "), year].filter { !$0.isEmpty }.joined(separator: " · ")
        }
    }
    let books: [Book]
}

/// The helper's rules for telling whether two titles are one book, used here to mark search results and
/// downloads with what is already in the library. Keep in step with words(), person() and same_book() in server/helper.py.
nonisolated enum BookMatch {
    static func words(_ text: String) -> String {
        text.folding(options: .diacriticInsensitive, locale: nil).lowercased().replacing("&", with: " and ")
            .split { !$0.isLetter && !$0.isNumber }.joined(separator: " ")
    }

    /// "Doyle, Arthur Conan" as "Arthur Conan Doyle". A suffix after the comma, as in "King, Jr.", stays.
    static func person(_ name: String) -> String {
        let name = name.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard let comma = name.range(of: ", ") else { return name }
        let last = name[..<comma.lowerBound], first = name[comma.upperBound...]
        if first.isEmpty || first.contains(",") || first.wholeMatch(of: /(?i)(jr|sr|i+|iv|phd|md)\.?/) != nil { return name }
        return "\(first) \(last)"
    }

    /// "Cixin Liu & Liu, Cixin" is one person.
    static func people(_ names: [String]) -> Set<String> {
        Set(names.flatMap { $0.split(separator: /\s*(?:&|;)\s*/) }.map { words(person(String($0))) }.filter { !$0.isEmpty })
    }

    /// Same author, same title; a subtitle after a colon counts only when both have one.
    static func same(title: String, authors: [String], as book: BookLibrary.Book) -> Bool {
        let parts = title.split(separator: ":", maxSplits: 1)
        let main = String(parts.first ?? ""), subtitle = parts.count > 1 ? String(parts[1]) : ""
        return !people(authors).isDisjoint(with: people(book.authors)) && words(main) == words(book.title)
            && (words(subtitle).isEmpty || words(book.subtitle).isEmpty || words(subtitle) == words(book.subtitle))
    }
}

/// The book library in Audiobookshelf as last read, shared by Home, Books and a book's page, so each shows it at once.
@Observable final class BookShelf {
    /// A format a book's page asked for: Books looks for it and opens its sheet.
    struct Wanted: Equatable {
        let format: BookFormat
        let book: BookLibrary.Book
    }

    static let shared = BookShelf()
    private(set) var books: [BookLibrary.Book]?
    /// Why the last read failed. A list read before stays.
    private(set) var failure: String?
    var wanted: Wanted?

    @ObservationIgnored private var lastRead: (reason: [Int], at: Date)?

    /// As last read, kept on this Mac, so it shows at once and offline.
    init() { books = (Remembered.value("bookLibrary") as BookLibrary?)?.books }

    /// Reads the books, unless they were read for the same reason less than `seconds` ago. A list that didn't change
    /// isn't set again.
    func load(for reason: [Int] = [], unlessReadIn seconds: TimeInterval = 0) async {
        guard ServerParts.shared.has("books") else { return }
        if seconds > 0, let lastRead, lastRead.reason == reason, -lastRead.at.timeIntervalSinceNow < seconds { return }
        do {
            let reply: BookLibrary = try await Helper.call("bookLibrary", timeout: 60)
            if books == nil {
                withAnimation(Motion.appear) { books = reply.books }     // The first list fades in.
            } else if reply.books != books {
                books = reply.books
            }
            lastRead = (reason, .now)
            failure = nil
        } catch is CancellationError {
        } catch {
            failure = error.localizedDescription
        }
    }
}

/// The helper's `bookAbout` reply: what a book's page shows beyond the library's list, from Audiobookshelf, and
/// whether it can be read along with now.
nonisolated struct BookAbout: Decodable {
    struct Chapter: Decodable, Hashable {
        let title: String
        let start, end: Double
    }
    let description: String
    let genres: [String]
    /// `published` is "2012-04-18", or a year alone.
    let publisher, published, language, isbn, asin: String
    /// The audiobook's.
    let chapters: [Chapter]
    let audioFiles: Int
    /// "epub", "pdf".
    let ebookFormat: String
    /// `unavailable` for a book without an ebook and an audiobook in one file.
    let readAlong: ReadAlong.State
    /// Hardcover's score and the Goodreads and StoryGraph links; nil from a helper older than them.
    let ratings: BookRatings?

    /// "Apr 18, 2012", or "2012".
    var publishedName: String {
        let parts = published.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3, let date = DateComponents(calendar: .current, year: parts[0], month: parts[1], day: parts[2]).date else {
            return parts.first.map(String.init) ?? ""
        }
        return date.formatted(.dateTime.month().day().year())
    }

    /// "English" for Audiobookshelf's "en", "en-US" or "English"; nothing for "und".
    var languageName: String {
        let code = language.trimmingCharacters(in: .whitespaces)
        guard !code.isEmpty, code.lowercased() != "und" else { return "" }
        guard code.count <= 3 || code.contains("-") || code.contains("_") else { return code }
        return Locale.current.localizedString(forLanguageCode: code) ?? code
    }
}

/// Each book's description, chapters and the rest, as last read, kept on this Mac so a page shows them at once and
/// offline. Read again each time a page opens: whether it can be read along with changes once it is matched.
@Observable final class BookAbouts {
    static let shared = BookAbouts()
    private(set) var found: [String: BookAbout] = [:]
    @ObservationIgnored private var loading: [String: Task<Void, Never>] = [:]
    /// Read from this Mac once each.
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

/// "Ready", "Matching the audiobook to the text" and so on, for a book's Information.
func readAlongName(_ state: ReadAlong.State) -> String {
    switch state {
    case .ready: "Ready"
    case .aligning: "Matching the audiobook to the text"
    case .failed: "The audiobook couldn’t be matched to the text"
    case .idle: "Not matched yet: Read, then Listen Along, matches it"
    case .unavailable: "Needs an English audiobook in one file"
    }
}

/// A book's page on the window's stack.
struct BookLink: Hashable {
    let id: String
}

/// The page's title with Library and Discover beside it. Library: the order of the covers, Continue Listening, book
/// downloads under way, and a wall of covers; a cover opens its book's page, and under the pointer shows Listen, or
/// Read for an ebook alone. Discover: books to get (BookDiscover.swift). Search finds books in Shelfmark on both.
struct BooksView: View {
    @Environment(Store.self) private var store
    @Environment(\.openWindow) private var openWindow
    enum Sort: String, CaseIterable { case added = "Recently Added", title = "Title", author = "Author" }
    enum Shown: String, CaseIterable { case library = "Library", discover = "Discover" }

    /// A book and the format its sheet opens on.
    struct Choice: Identifiable {
        let book: BookResults.Book
        let format: BookFormat
        var id: String { book.provider + book.id }
    }

    @AppStorage("bookSort") private var sort = Sort.added
    /// Library or Discover, as this Mac last showed it.
    @AppStorage("booksShown") private var savedShown = Shown.library
    /// tests/screens.py's "books:discover" picks one without changing what this Mac remembers.
    @State private var previewShown = Preview.word("books").flatMap { Shown(rawValue: $0.capitalized) }
    @State private var discovery = BookDiscovery.shared
    @State private var gets = BookGets.shared
    @State private var query = Preview.word("search") ?? ""
    @State private var shelf = BookShelf.shared
    @State private var tasks: [BookDownloads.Book]?
    @State private var results: [BookResults.Book]?
    @State private var tasksFailure: String?
    @State private var searchFailure: String?
    @State private var isSearching = false
    /// Changes with the results, so each new list starts at the top.
    @State private var listID = 0
    @State private var chosen: Choice?
    @State private var deleting: Deletable?
    /// Downloads seen unfinished, and when each was then first seen finished. A finished one stays on the shelf until
    /// the library has it, for ten minutes at most; one already finished when the screen first read the list never shows.
    @State private var unfinished: Set<String> = []
    @State private var finishedAt: [String: Date] = [:]
    @State private var height: CGFloat = 0
    @State private var openedForPreview = false
    @State private var position = ScrollPosition()
    /// Scrolled past Discover's picture: the toolbar's edge effect comes back for the rows under it.
    @State private var isPastHero = false
    /// How far down it is, followed only for tests/screens.py.
    @State private var scrolled: CGFloat = 0

    private var library: [BookLibrary.Book]? { shelf.books }
    private var libraryFailure: String? { shelf.failure }

    /// Discover needs the server, and Hardcover or Shelfmark there. Offline, Library shows what is on this Mac.
    private var canDiscover: Bool {
        Reach.shared.isOnline && (ServerParts.shared.has("hardcover") || ServerParts.shared.has("bookDownloads"))
    }
    private var showing: Shown { canDiscover ? previewShown ?? savedShown : .library }
    private var choice: Binding<Shown> {
        Binding(get: { showing }, set: { if previewShown != nil { previewShown = $0 } else { savedShown = $0 } })
    }
    private var featured: BookDetails? {
        showing == .discover && query.isEmpty ? discovery.browse.flatMap(BookDiscoverRows.featured) : nil
    }

    private var shown: [BookLibrary.Book] {
        // Every word typed, anywhere in the title, subtitle, author or series.
        let wanted = BookMatch.words(query).split(separator: " ")
        let books = (library ?? []).filter { book in
            guard Downloaded.shared.isShown(book) else { return false }     // Offline, only what is on this Mac.
            let text = " " + BookMatch.words([book.title, book.subtitle, book.author, book.series].joined(separator: " "))
            return wanted.allSatisfy { text.contains(" " + $0) }
        }
        let byTitle = { (a: BookLibrary.Book, b: BookLibrary.Book) in a.title.localizedStandardCompare(b.title) == .orderedAscending }
        return switch sort {
        case .added: books.sorted { $0.added > $1.added }
        case .title: books.sorted(by: byTitle)
        case .author: books.sorted { $0.author == $1.author ? byTitle($0, $1) : $0.author.localizedStandardCompare($1.author) == .orderedAscending }
        }
    }

    /// Audiobooks the person is part way through, the last listened to first, as Apple's Books shows them. Offline,
    /// those on this Mac, by where the person got to here.
    private var listening: [BookLibrary.Book] {
        (library ?? []).filter { book in
            book.audiobook.map { Downloaded.shared.resumeAt($0) != nil && (!Reach.shared.isOnline || ($0.heard ?? 0) > 0) } == true
        }
            .sorted { ($0.audiobook?.heard ?? 0) > ($1.audiobook?.heard ?? 0) }
            .prefix(12).map(\.self)
    }

    /// Nothing offline: the list is as the server last said.
    private var downloading: [BookDownloads.Book] {
        guard Reach.shared.isOnline else { return [] }
        return (tasks ?? []).filter { task in
            switch task.state {
            case nil: false
            case "complete": (finishedAt[task.id]?.timeIntervalSinceNow ?? -.infinity) > -600 && !isInLibrary(task)
            default: true
            }
        }
    }

    var body: some View {
        let heroed = featured != nil
        ScrollView {
            VStack(alignment: .leading, spacing: Look.section) {
                OfflineNote()
                if library?.isEmpty == false || canDiscover { titleRow }
                ForEach(failures, id: \.self) { failure in
                    Label(failure, systemImage: "exclamationmark.triangle.fill")
                        .symbolRenderingMode(.multicolor)
                        .padding(.horizontal, Look.page)
                }
                if showing == .discover {
                    if query.isEmpty, let browse = discovery.browse { BookDiscoverRows(browse: browse) }
                } else {
                    if query.isEmpty, !listening.isEmpty { listeningShelf }
                    // After the library's first read, so the title and Continue Listening don't push it down.
                    if query.isEmpty, !downloading.isEmpty, library != nil || libraryFailure != nil { downloadingShelf }
                    if !shown.isEmpty { libraryGrid }
                }
                if let results, !results.isEmpty { resultsGrid(results) }
            }
            .padding(.top, heroed ? 80 : Look.page / 2)     // Clear of the toolbar, which the blur runs under.
            .padding(.bottom, Look.page)
            .frame(maxWidth: .infinity, minHeight: height, alignment: .topLeading)
            .background(alignment: .top) {
                if let featured { Backdrop(picture: featured.card.picture).frame(height: 640) }
            }
            // While a new search runs, what is on show stays put but steps back.
            .opacity(isSearching ? 0.3 : 1)
            .allowsHitTesting(!isSearching)
        }
        .scrollPosition($position)
        .scrollIndicators(heroed ? .never : .automatic)     // As Discover's: no stripe over the picture.
        .ignoresSafeArea(.container, edges: heroed ? .top : [])
        .onScrollGeometryChange(for: Bool.self) { $0.contentOffset.y > 320 } action: { isPastHero = $1 }
        .onScrollGeometryChange(for: CGFloat.self) { $0.contentOffset.y } action: { if Preview.isOn { scrolled = $1 } }
        .scrollEdgeEffectHidden(heroed && !isPastHero, for: .top)
        .onChange(of: heroed && !isPastHero, initial: true) { _, under in
            if under { store.heroesUnderToolbar.insert(.books) } else { store.heroesUnderToolbar.remove(.books) }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
        .id(listID)
        .overlay { placeholder }
        .overlay(alignment: .bottom) { QuickRequestBar() }
        .findable($query, prompt: showing == .discover ? "Search every book" : "Find a book") { Task { await search() } }
        .onChange(of: showing) { listID += 1 }
        .navigationDestination(for: BookPlace.self) { page in
            Group {
                switch page {
                case .book(let card): BookToGetPage(card: card)
                case .chart(let list): BookChartPage(summary: list)
                case .genre(let genre): BookGenrePage(genre: genre)
                case .genres(let genres): BookGenresPage(genres: genres)
                }
            }
            .arrivesAsPage()
        }
        .onChange(of: query) {
            if query.isEmpty, results != nil {
                results = nil
                searchFailure = nil
                listID += 1
            }
        }
        .deletes($deleting)
        // Get the Ebook or Get the Audiobook on a book's page.
        .onChange(of: shelf.wanted, initial: true) {
            guard let wanted = shelf.wanted else { return }
            shelf.wanted = nil
            get(wanted.format, of: wanted.book)
        }
        // Read again at once when a book stops, for where the person got to. The library not on show again within half
        // a minute: going between tabs reads only the downloads.
        .whileOnShow(id: [store.reloads, Player.shared.reported, gets.sent, showing == .discover ? 1 : 0]) {
            var first = true
            while !Task.isCancelled {
                if library == nil || Store.isOnShow { await load(libraryUnlessReadIn: first ? 30 : 0) }
                if showing == .discover {
                    await discovery.load(reloads: store.reloads, fresh: discovery.isBusy ? 15 : 300)
                    await openForPreview()
                }
                first = false
                try? await Task.sleep(for: .seconds(downloading.isEmpty && !(showing == .discover && discovery.isBusy) ? 60 : 15))
            }
        }
        .task {
            // tests/screens.py starts with a search done and, if asked, a sheet open. Not a search Get the Ebook… on a
            // book's page started as this screen was built: that one runs itself.
            guard Preview.word("search")?.isEmpty == false else { return }
            await search()
            if let n = Preview.number("open"), let results, results.indices.contains(n - 1) { open(results[n - 1]) }
        }
        .sheet(item: $chosen, onDismiss: { Task { await loadTasks() } }) {
            BookSheet(book: $0.book, owned: owned($0.book), opening: $0.format)
        }
    }

    // Sections

    /// The page's title, the order of the covers while they are the whole library, and Library or Discover.
    private var titleRow: some View {
        HStack(alignment: .center, spacing: 22) {
            Text("Books").font(.system(size: 30, weight: .bold)).accessibilityAddTraits(.isHeader)
            Spacer(minLength: 12)
            if showing == .library, query.isEmpty, shown.count > 1 {
                QuietMenu(title: sort.rawValue) {
                    Picker("Sort By", selection: $sort) {
                        ForEach(Sort.allCases, id: \.self) { Text($0.rawValue) }
                    }
                    .pickerStyle(.inline)
                }
            }
            if canDiscover {
                Picker("Show", selection: choice) {
                    ForEach(Shown.allCases, id: \.self) { Text($0.rawValue) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
            }
        }
        .padding(.horizontal, Look.page)
    }

    private var listeningShelf: some View {
        Shelf(title: "Continue Listening") {
            ForEach(listening) { book in
                Button { open(book) } label: {
                    PosterCard(picture: book.picture, symbol: "headphones", title: book.title, subtitle: book.author,
                               note: book.audiobook.map(Downloaded.shared.left) ?? "") {
                        EmptyView()
                    } actions: {
                        HoverCircle(title: "Resume", symbol: "play.fill", playable: book.audiobook.map { .book($0.item) }) { listen(book) }
                    }
                }
                .buttonStyle(Pressable())
                .help([book.title, book.author].filter { !$0.isEmpty }.joined(separator: "\n"))
                .contextMenu { menu(book) }
            }
        }
    }

    /// Shelfmark's downloads still going, then those that failed or were cancelled, as Downloads keeps movies that
    /// didn't import apart.
    @ViewBuilder private var downloadingShelf: some View {
        let (going, failed) = (downloading.filter { !Self.didntFinish($0) }, downloading.filter(Self.didntFinish))
        if !going.isEmpty { downloadShelf("Downloading", going) }
        if !failed.isEmpty { downloadShelf("Didn’t Finish", failed) }
    }

    private static func didntFinish(_ task: BookDownloads.Book) -> Bool { task.state == "error" || task.state == "cancelled" }

    private func downloadShelf(_ title: String, _ tasks: [BookDownloads.Book]) -> some View {
        Shelf(title: title, count: tasks.count) {
            ForEach(tasks) { task in
                let format = BookFormat(rawValue: task.format ?? "") ?? .ebook
                let failed = Self.didntFinish(task)
                PosterCard(picture: task.picture, symbol: format.symbol, title: task.title, subtitle: task.author,
                           note: note(task), lifts: false) {
                    Badge(symbol: failed ? "exclamationmark" : format.symbol, tint: failed ? .orange : .primary)
                }
                .help([task.title, format.name, note(task)].joined(separator: "\n"))
            }
        }
    }

    /// Named only when something sits above it or a search narrows it.
    private var libraryGrid: some View {
        VStack(alignment: .leading, spacing: 16) {
            if !query.isEmpty || !listening.isEmpty || !downloading.isEmpty {
                SectionHeader(query.isEmpty ? "All Books" : "In Your Library", count: shown.count)
            }
            PosterGrid {
                ForEach(shown) { book in
                    Button { open(book) } label: {
                        PosterCard(picture: book.picture, symbol: "book.closed", title: book.title, subtitle: book.author,
                                   progress: book.audiobook.flatMap { audio in
                                       Downloaded.shared.resumeAt(audio).map { $0 / max(audio.duration, 1) }
                                   }) {
                            EmptyView()
                        } actions: {
                            if book.audiobook != nil {
                                HoverCircle(title: "Listen", symbol: "play.fill", playable: book.audiobook.map { .book($0.item) }) { listen(book) }
                            } else {
                                HoverCircle(title: "Read", symbol: "book.fill") { read(book) }
                            }
                        }
                    }
                    .buttonStyle(Pressable())
                    .help([book.title, book.author].filter { !$0.isEmpty }.joined(separator: "\n"))
                    .contextMenu { menu(book) }
                }
            }
        }
        .padding(.horizontal, Look.page)
    }

    /// A cover's right-click menu: what its page's "…" has, with Listen and Read first.
    @ViewBuilder private func menu(_ book: BookLibrary.Book) -> some View {
        if book.audiobook != nil { Button(book.audiobook?.resumeAt == nil ? "Listen" : "Resume", systemImage: "play.fill") { listen(book) } }
        if book.ebook != nil { Button("Read", systemImage: "book") { read(book) } }
        Divider()
        if Reach.shared.isOnline {
            let missing = ServerParts.shared.has("bookDownloads")     // Shelfmark finds them.
                ? BookFormat.allCases.filter { !book.formats.contains($0) } : []
            ForEach(missing, id: \.self) { format in
                Button("Get the \(format.name)…", systemImage: "arrow.down.circle") { get(format, of: book) }
            }
            if !missing.isEmpty { Divider() }
            Button("Delete…", systemImage: "trash", role: .destructive) { deleting = .book(id: book.id) }
        }
    }

    private func resultsGrid(_ results: [BookResults.Book]) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            SectionHeader("Results", count: results.count)
            PosterGrid {
                ForEach(results, id: \.self) { book in
                    Button { open(book) } label: {
                        PosterCard(picture: book.picture, symbol: "book.closed", title: book.title, subtitle: book.byline) {
                            FormatMarks(formats: owned(book))
                        }
                    }
                    .buttonStyle(Pressable())
                    .help(book.title)
                }
            }
        }
        .padding(.horizontal, Look.page)
    }

    /// Nothing else to show while the library can't be read: the reason goes in the middle instead of on a line.
    private var libraryFailed: Bool { library == nil && libraryFailure != nil && query.isEmpty && downloading.isEmpty }

    /// The banner above already says when the server is not answering. Discover's own, once it has rows to show.
    private var failures: [String] {
        guard store.server == .answering else { return [] }
        let discover = showing == .discover && discovery.browse != nil ? discovery.failure : nil
        return [searchFailure, libraryFailed ? nil : libraryFailure, tasksFailure, discover].compactMap(\.self)
            .reduce(into: []) { if !$0.contains($1) { $0.append($1) } }
    }

    /// Something deliberate whenever there are no covers to show.
    @ViewBuilder private var placeholder: some View {
        let nothing = shown.isEmpty && results?.isEmpty != false && (downloading.isEmpty || !query.isEmpty)
        if showing == .discover {
            if isSearching {
                ProgressView().controlSize(.large)
            } else if results?.isEmpty == true {
                ContentUnavailableView.search(text: query)
            } else if !query.isEmpty, results == nil, ServerParts.shared.has("bookDownloads") {
                ContentUnavailableView("Search Every Book", systemImage: "magnifyingglass",
                                       description: Text("Press Return to look for “\(query)”."))
            } else if query.isEmpty, discovery.browse == nil {
                Placeholder(isLoading: discovery.failure == nil, failure: discovery.failure)
            } else if query.isEmpty, let browse = discovery.browse, browse.requests.isEmpty, browse.trending.isEmpty,
                      browse.next.isEmpty, browse.lists.isEmpty {
                ContentUnavailableView("No Requests", systemImage: "books.vertical",
                                       description: Text("Search by title or author to get a book."))
            }
        } else if !Reach.shared.isOnline {
            if shown.isEmpty {
                if query.isEmpty {
                    NothingDownloaded(message: "Download books from their pages to listen and read without \(Helper.serverName).")
                } else {
                    ContentUnavailableView.search(text: query)
                }
            }
        } else if isSearching || (library == nil && tasks == nil && libraryFailure == nil && tasksFailure == nil) {
            ProgressView().controlSize(.large)
        } else if !nothing {
            EmptyView()
        } else if libraryFailed || (library == nil && tasks == nil) {
            Placeholder(isLoading: false, failure: libraryFailure ?? tasksFailure)
        } else if results?.isEmpty == true {
            ContentUnavailableView.search(text: query)
        } else if !query.isEmpty, library != nil {
            ContentUnavailableView("Not in Your Library", systemImage: "magnifyingglass",
                                   description: Text("Press Return to look for “\(query)”."))
        } else if library?.isEmpty == true {
            ContentUnavailableView("No Books", systemImage: "books.vertical", description: Text("Search by title or author."))
        }
    }

    // What the person has

    private func owned(_ book: BookResults.Book) -> Set<BookFormat> {
        (library ?? []).filter { BookMatch.same(title: book.title, authors: book.authors, as: $0) }
            .reduce(into: Set()) { $0.formUnion($1.formats) }
    }

    private func isInLibrary(_ task: BookDownloads.Book) -> Bool {
        let format = BookFormat(rawValue: task.format ?? "") ?? .ebook
        // The sheet sends several authors joined with commas.
        let authors = [task.author] + task.author.components(separatedBy: ", ")
        return (library ?? []).contains { BookMatch.same(title: task.title, authors: authors, as: $0) && $0.formats.contains(format) }
    }

    private func note(_ task: BookDownloads.Book) -> String {
        switch task.state {
        case "complete": "Adding to library"
        case "downloading" where (task.progress ?? 0) > 0:
            "\(task.status) · \((task.progress ?? 0).formatted(.percent.precision(.fractionLength(0))))"
        default: task.status
        }
    }

    /// Opens a result's sheet on the format the person doesn't have yet.
    private func open(_ book: BookResults.Book) {
        chosen = Choice(book: book, format: owned(book).contains(.ebook) && !owned(book).contains(.audiobook) ? .audiobook : .ebook)
    }

    private func open(_ book: BookLibrary.Book) { store.pages.append(BookLink(id: book.id)) }

    private func listen(_ book: BookLibrary.Book) {
        guard let audio = book.audiobook else { return }
        Task { await Player.shared.play(.book(audio.item, picture: book.picture), fromStart: false, opening: openWindow) }
    }

    private func read(_ book: BookLibrary.Book) {
        guard let ebook = book.ebook else { return }
        openWindow(id: "reader")
        Task { await Reader.shared.open(Reader.Book(ebook: ebook.item, audio: book.audiobook?.item, title: book.title)) }
    }

    /// Searches for the book, and opens its sheet when exactly one result is that book.
    private func get(_ format: BookFormat, of book: BookLibrary.Book) {
        query = [book.title, book.authors.first ?? ""].filter { !$0.isEmpty }.joined(separator: " ")
        Task {
            await search()
            let same = (results ?? []).filter { BookMatch.same(title: $0.title, authors: $0.authors, as: book) }
            if same.count == 1 { chosen = Choice(book: same[0], format: format) }
        }
    }

    // Reading

    private func load(libraryUnlessReadIn seconds: TimeInterval = 0) async {
        async let library: Void = shelf.load(for: [store.reloads, Player.shared.reported], unlessReadIn: seconds)
        async let tasks: Void = loadTasks()
        _ = await (library, tasks)
        // tests/screens.py: "select:2" opens the second book's page, as a click on its cover does.
        if store.pages.isEmpty, !openedForPreview, let n = Preview.number("select"), shown.indices.contains(n - 1) {
            openedForPreview = true
            open(shown[n - 1])
        }
    }

    private func loadLibrary() async { await shelf.load() }

    /// tests/screens.py: on Discover, "scroll:next" shows it from Next in Your Series down, "book:446681" opens that
    /// book's page ("after:N" N seconds after the rows came), "list:hugo" a top list and "genre:Fantasy" a genre, as a
    /// click does.
    private func openForPreview() async {
        guard store.pages.isEmpty, !openedForPreview, let browse = discovery.browse else { return }
        openedForPreview = true
        let books = browse.featured.map(\.card) + browse.trending + browse.next
        if let id = Preview.number("book"), let card = books.first(where: { $0.hardcover == id }) {
            // "after:N" opens it N seconds after the rows came, as a click would.
            if let seconds = Preview.number("after") { try? await Task.sleep(for: .seconds(seconds)) }
            store.open(card)
        } else if let id = Preview.word("list"), let list = browse.lists.first(where: { $0.id == id }) {
            store.pages.append(BookPlace.chart(list))
        } else if let genre = Preview.word("genre") {
            store.pages.append(BookPlace.genre(genre.replacingOccurrences(of: "_", with: " ")))
        } else if let row = Preview.word("scroll") {
            try? await Task.sleep(for: .seconds(1))
            position.scrollTo(id: row, anchor: .top)
            try? await Task.sleep(for: .seconds(1))
            position.scrollTo(y: scrolled - 64)     // Its title clear of the toolbar.
        }
    }

    private func loadTasks() async {
        guard ServerParts.shared.has("bookDownloads") else { return }
        do {
            let reply: BookDownloads = try await Helper.call("books", timeout: 40)
            var finished = false
            for task in reply.books {
                if task.state == "complete" {
                    if unfinished.contains(task.id), finishedAt[task.id] == nil { finishedAt[task.id] = .now; finished = true }
                } else if task.state != "error", task.state != "cancelled" {
                    unfinished.insert(task.id)
                }
            }
            if reply.books != tasks { tasks = reply.books }
            tasksFailure = nil
            if finished { await loadLibrary() }
        } catch {
            tasksFailure = error.localizedDescription
        }
    }

    private func search() async {
        let wanted = query.trimmingCharacters(in: .whitespacesAndNewlines)
        // Without Shelfmark, the field only narrows the library.
        guard !wanted.isEmpty, !isSearching, Reach.shared.isOnline, ServerParts.shared.has("bookDownloads") else { return }
        isSearching = true
        defer { isSearching = false }
        do {
            let found: BookResults = try await Helper.call("bookSearch", ["query": wanted], timeout: 60)
            if !query.isEmpty {
                results = found.books
                listID += 1
            }
            searchFailure = nil
        } catch {
            searchFailure = error.localizedDescription
        }
    }
}

/// A mark in a cover's corner for each format the person has.
private struct FormatMarks: View {
    let formats: Set<BookFormat>

    var body: some View {
        HStack(spacing: 4) {
            ForEach(BookFormat.allCases.filter(formats.contains), id: \.self) { format in
                Badge(symbol: format == .ebook ? "book.closed.fill" : "headphones").help(format.name)
            }
        }
    }
}

/// A book's own page on the window's stack: its cover on a blur of itself, the title, the author, one quiet line of
/// facts and Hardcover's score, Listen or Resume (Read for an ebook alone) and a "…" with the rest, Ratings & Reviews
/// beside them (below them in a narrow window), then what Audiobookshelf has of it. It follows the shelf, so it shows
/// where the person got to; a book deleted from its page leaves the stack.
struct BookTitlePage: View {
    let id: String
    @Environment(Store.self) private var store
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismissWindow) private var dismissWindow
    @State private var shelf = BookShelf.shared
    @State private var abouts = BookAbouts.shared
    @State private var deleting: Deletable?
    @State private var reviewing: BookReviewing?
    @State private var width: CGFloat = 1280
    /// Where the KOReader sync server says the person read to.
    @State private var synced: SyncPlace?

    var body: some View {
        let book = shelf.books?.first { $0.id == id }
        Group {
            if let book {
                page(book)
            } else if shelf.books == nil {
                Placeholder(isLoading: shelf.failure == nil, failure: shelf.failure)
            } else {
                ContentUnavailableView("No Longer in Your Library", systemImage: "book.closed")
            }
        }
        .deletes($deleting)
        .sheet(item: $reviewing) { BookReviewsSheet(title: book?.title ?? "", reviewing: $0) }
        .task(id: [store.reloads, Player.shared.reported]) { await shelf.load() }
        .task(id: store.reloads) { await abouts.load(id) }
        .task(id: [String(store.reloads), book?.ebook?.item ?? "", "\(Reader.shared.lastSent ?? .distantPast)"]) {
            synced = await Reader.syncPlace(book?.ebook?.item)
        }
        .onChange(of: shelf.books != nil && book == nil) { _, gone in
            if gone, !store.pages.isEmpty { store.pages.removeLast() }
        }
    }

    private func page(_ book: BookLibrary.Book) -> some View {
        let about = abouts[book.id]
        // Beside the cover and the overview's 560 points, with room between them.
        let beside = width - 2 * Look.page >= 190 + 32 + 560 + 40 + 330
        return TitleScroll { _ in
            VStack(alignment: .leading, spacing: 32) {
                HStack(alignment: .top, spacing: 0) {
                    hero(book, about)
                    if beside, let ratings = about?.ratings {
                        Spacer(minLength: 40)
                        ratingsCard(ratings).frame(width: 330)
                    }
                }
                if !beside, let ratings = about?.ratings { ratingsCard(ratings).frame(maxWidth: 560) }
            }
            .padding(.horizontal, Look.page)
            .padding(.top, 104)     // Clear of the toolbar, which the blur runs under.
            .frame(maxWidth: .infinity, alignment: .leading)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
            .background(alignment: .top) { Backdrop(picture: book.picture).frame(height: 480) }
            if let audio = book.audiobook, let chapters = about?.chapters, chapters.count > 1 {
                BookChapters(chapters: chapters, at: Downloaded.shared.resumeAt(audio), readTo: synced?.listenAt,
                             play: Downloaded.shared.canListen(book) ? { listen(book, from: $0) } : nil)
            }
            Information(rows: information(book, about))
        }
        .navigationTitle(book.title)
        .animation(Motion.appear, value: Pictures.shared.images[book.picture ?? ""] != nil)
        .animation(Motion.appear, value: about?.description)
        .task {
            // tests/screens.py: "delete:ask" asks to delete it, as Delete… in the "…" menu does; "delete:yes" deletes it.
            // "get:on" chooses Get the Ebook… or Get the Audiobook… for the format it lacks. "readalong:1" presses Read
            // Along, once the page knows the book is matched, and prints the reader window's number; "readalong:player"
            // first plays the audiobook in the player window, as Resume does, so Read Along takes it from there.
            // "reviews:1" opens its Hardcover reviews, once the page has its ratings, and "reviews:goodreads" the
            // Goodreads ones the server keeps.
            if Preview.word("delete") != nil {
                try? await Task.sleep(for: .seconds(2))
                deleting = .book(id: book.id)
            } else if Preview.word("get") != nil, let format = BookFormat.allCases.first(where: { !book.formats.contains($0) }) {
                try? await Task.sleep(for: .seconds(2))
                get(format, of: book)
            } else if Preview.word("reviews") != nil {
                reviewing = await BookReviewing.preview { abouts[book.id]?.ratings }
            } else if let word = Preview.word("readalong") {
                try? await Task.sleep(for: .seconds(3))
                if word == "player" {
                    listen(book)
                    try? await Task.sleep(for: .seconds(5))
                }
                readAlong(book)
                try? await Task.sleep(for: .seconds(1))
                if let window = NSApp.windows.first(where: { $0.identifier?.rawValue.hasPrefix("reader") == true }) {
                    print(window.windowNumber)
                    fflush(stdout)
                }
            }
        }
    }

    /// Ratings & Reviews: Hardcover's row, and Goodreads' where the server keeps its reviews, open them over the page.
    private func ratingsCard(_ ratings: BookRatings) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionHeader("Ratings & Reviews")
            BookRatingsCard(ratings: ratings, fill: Color.primary.opacity(0.06)) { reviewing = BookReviewing(ratings: ratings, source: $0) }
        }
    }

    /// The cover, then the title, author, facts, Hardcover's score, description and buttons beside it.
    private func hero(_ book: BookLibrary.Book, _ about: BookAbout?) -> some View {
        HStack(alignment: .bottom, spacing: 32) {
            Picture(id: book.picture, title: book.title, symbol: "book.closed", width: 190)
                .shadow(color: .black.opacity(0.3), radius: 18, y: 10)
            VStack(alignment: .leading, spacing: 0) {
                Text(book.title).font(.system(size: 34, weight: .bold)).lineLimit(3).textSelection(.enabled)
                if !book.subtitle.isEmpty {
                    Text(book.subtitle).font(.system(size: 17)).foregroundStyle(.secondary).lineLimit(2).padding(.top, 4)
                }
                if !book.author.isEmpty { Text(book.author).font(.system(size: 17, weight: .medium)).padding(.top, 10) }
                let facts = facts(book, about)
                if !facts.isEmpty {
                    Text(facts).font(.system(size: 14)).foregroundStyle(.secondary).monospacedDigit().padding(.top, 12)
                }
                if let ratings = about?.ratings, ratings.scored {
                    BookRatingLine(ratings: ratings) { reviewing = BookReviewing(ratings: ratings, source: $0) }.padding(.top, 10)
                }
                if let description = about?.description, !description.isEmpty {
                    Overview(text: description, color: .primary.opacity(0.85), width: 560).padding(.top, 14)
                }
                // Offline, only a book on this Mac opens; the rest of the page stays as last read.
                if Downloaded.shared.isShown(book) {
                    HStack(spacing: 12) {
                        primary(book)
                        if canReadAlong(book, about) {
                            Button { readAlong(book) } label: { Label("Read Along", systemImage: "book.pages") }
                                .buttonStyle(GlassButton())
                                .help("Opens the ebook at the sentence you’re at, and listens on from there")
                        }
                        MoreMenu { more(book, about) }
                    }
                    .padding(.top, 24)
                } else {
                    NotOnThisMac().padding(.top, 24)
                }
                if let place = synced?.place { placeCard(book, about, place).padding(.top, 16) }
            }
            .padding(.bottom, 2)
        }
    }

    /// Where the person read to, from the KOReader sync server, and where they listened to, with Listen from where they
    /// read to when that is ahead and the book has Read Along.
    private func placeCard(_ book: BookLibrary.Book, _ about: BookAbout?, _ place: SyncPlace.Place) -> some View {
        let chapters = about?.chapters ?? [], audio = book.audiobook
        let heard = audio.flatMap { Downloaded.shared.resumeAt($0) }
        let readTo = synced?.listenAt.flatMap { at in canReadAlong(book, about) && at > (heard ?? 0) + 30 ? at : nil }
        let day = { (seconds: Double) in Date(timeIntervalSince1970: seconds).formatted(.dateTime.month(.abbreviated).day()) }
        let percent = { (fraction: Double) in min(fraction, 1).formatted(.percent.precision(.fractionLength(0))) }
        return VStack(alignment: .leading, spacing: 12) {
            PlaceRow(symbol: "book", lead: "Read to \(percent(place.percentage))",
                     rest: [place.chapter, (place.mine ? "this Mac" : place.device) + ", " + day(place.at)]) {
                Text("KOReader Sync")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(.fill.tertiary, in: .capsule)
            }
            // An audiobook not started yet has the row only for Listen from.
            if let audio, audio.duration > 0, heard != nil || readTo != nil {
                let index = heard.flatMap { heard in chapters.lastIndex { $0.start <= heard } }
                PlaceRow(symbol: "headphones", lead: heard.map { "Listened to \(percent($0 / audio.duration))" } ?? "Not started",
                         rest: [index.map { chapters[$0].title.isEmpty ? "Chapter \($0 + 1)" : chapters[$0].title } ?? "",
                                heard != nil && (audio.heard ?? 0) > 0 ? day(audio.heard ?? 0) : ""]) {
                    if let readTo, let from = chapters.lastIndex(where: { $0.start <= readTo }) {
                        Button("Listen from \(chapters[from].title.isEmpty ? "Chapter \(from + 1)" : chapters[from].title)") { listen(book, from: readTo) }
                            .lineLimit(1)
                            .buttonStyle(.plain)
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(.tint)
                    }
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .frame(maxWidth: 560, alignment: .leading)
        .background(Color.primary.opacity(0.06), in: .rect(cornerRadius: 12))
    }

    /// "Sherlock Holmes 1 · 1887 · Mystery · Ebook and Audiobook · 21 hr 6 min · On This
    /// Mac", leaving out what is unknown.
    private func facts(_ book: BookLibrary.Book, _ about: BookAbout?) -> String {
        let audio = book.audiobook
        return [book.about, about?.genres.first ?? "",
                BookFormat.allCases.filter(book.formats.contains).map(\.name).joined(separator: " and "),
                runtime(Int((audio?.duration ?? 0) / 60)),
                audio?.finished == true ? "Finished" : "",
                Downloaded.shared.isKept(book) ? "On This Mac" : ""]
            .filter { !$0.isEmpty }.joined(separator: " · ")
    }

    @ViewBuilder private func primary(_ book: BookLibrary.Book) -> some View {
        if let audio = book.audiobook, Downloaded.shared.canListen(book) {
            let resumeAt = Downloaded.shared.resumeAt(audio)
            Button { listen(book, fromStart: false) } label: {
                PlayLabel(title: resumeAt == nil ? "Listen" : "Resume", left: resumeAt == nil ? "" : Downloaded.shared.left(audio))
                    .waitsToPlay(.book(audio.item))
            }
            .buttonStyle(PrimaryButton())
            .disabled(Player.shared.isBusy(besides: .book(audio.item)))
        } else if Downloaded.shared.canRead(book) {
            Button { read(book) } label: { Label("Read", systemImage: "book.fill") }
                .buttonStyle(PrimaryButton())
        }
    }

    @ViewBuilder private func more(_ book: BookLibrary.Book, _ about: BookAbout?) -> some View {
        let downloads = Downloaded.shared
        if let audio = book.audiobook, downloads.canListen(book), downloads.resumeAt(audio) != nil {
            Button("Listen from Beginning", systemImage: "arrow.counterclockwise") { listen(book, fromStart: true) }
        }
        if downloads.canListen(book), downloads.canRead(book) {
            Button(canReadAlong(book, about) ? "Read Without Listening" : "Read", systemImage: "book") { read(book) }
        }
        Divider()
        BookDownloadItems(book: book)
        if Reach.shared.isOnline {
            Divider()
            let missing = ServerParts.shared.has("bookDownloads")     // Shelfmark finds them.
                ? BookFormat.allCases.filter { !book.formats.contains($0) } : []
            ForEach(missing, id: \.self) { format in
                Button("Get the \(format.name)…", systemImage: "arrow.down.circle") { get(format, of: book) }
            }
            if !missing.isEmpty { Divider() }
            Button("Delete…", systemImage: "trash", role: .destructive) { deleting = .book(id: book.id) }
        }
    }

    private func information(_ book: BookLibrary.Book, _ about: BookAbout?) -> [(String, String)] {
        let audio = book.audiobook, downloads = Downloaded.shared
        let day = { (seconds: Double) in Date(timeIntervalSince1970: seconds).formatted(.dateTime.month().day().year()) }
        let progress: String = {
            guard let audio else { return "" }
            if audio.finished == true { return "Finished" }
            guard let at = downloads.resumeAt(audio), audio.duration > 0 else { return "" }
            return min(at / audio.duration, 0.99).formatted(.percent.precision(.fractionLength(0))) + " · " + downloads.left(audio)
        }()
        let files = about.map { $0.audioFiles > 1 ? "\($0.audioFiles) files" : "" } ?? ""
        let format = about?.ebookFormat.uppercased() ?? ""
        let genres = about?.genres ?? []
        return [("Narrated By", audio?.narrators.joined(separator: ", ") ?? ""),
                ("Series", [book.series, book.volume.isEmpty ? "" : "Book \(book.volume)"].filter { !$0.isEmpty }.joined(separator: ", ")),
                (genres.count > 1 ? "Genres" : "Genre", genres.joined(separator: ", ")),
                ("Published", about?.publishedName ?? ""),
                ("Publisher", about?.publisher ?? ""),
                ("Language", about?.languageName ?? ""),
                ("Length", runtime(Int((audio?.duration ?? 0) / 60))),
                ("Progress", progress),
                ("Last Listened", (audio?.heard ?? 0) > 0 ? day(audio?.heard ?? 0) : ""),
                ("Read Along", book.ebook != nil && audio != nil ? about.map { readAlongName($0.readAlong) } ?? "" : ""),
                ("Audiobook", audio.map { [fileSize($0.size), files].filter { !$0.isEmpty }.joined(separator: " · ") } ?? ""),
                ("Ebook", book.ebook.map { [fileSize($0.size), format].filter { !$0.isEmpty }.joined(separator: " · ") } ?? ""),
                ("ISBN", about?.isbn ?? ""),
                ("Added", day(book.added))]
    }

    /// Whether Read Along can open from here: matched, and both formats open on this Mac now.
    private func canReadAlong(_ book: BookLibrary.Book, _ about: BookAbout?) -> Bool {
        about?.readAlong == .ready && Downloaded.shared.canListen(book) && Downloaded.shared.canRead(book)
    }

    /// From where the person left it, the start, or a chapter's start.
    private func listen(_ book: BookLibrary.Book, fromStart: Bool = false, from position: Double? = nil) {
        guard let audio = book.audiobook else { return }
        Task { await Player.shared.play(.book(audio.item, picture: book.picture), fromStart: fromStart, at: position, opening: openWindow) }
    }

    /// The ebook at the sentence the person is at in the audiobook, which plays on from there under the text. One
    /// playing in the player window moves to the reader, and that window closes.
    private func readAlong(_ book: BookLibrary.Book) {
        guard let ebook = book.ebook, let audio = book.audiobook else { return }
        let player = Player.shared
        let isPlaying = player.playback?.id == audio.item
        if isPlaying {
            player.hand(to: .reader)
            dismissWindow(id: "player")
        }
        openWindow(id: "reader")
        let time = (isPlaying ? player.time : nil) ?? Downloaded.shared.resumeAt(audio) ?? 0
        Task { await Reader.shared.readAlong(Reader.Book(ebook: ebook.item, audio: audio.item, title: book.title), from: time) }
    }

    private func read(_ book: BookLibrary.Book) {
        guard let ebook = book.ebook else { return }
        openWindow(id: "reader")
        Task { await Reader.shared.open(Reader.Book(ebook: ebook.item, audio: book.audiobook?.item, title: book.title)) }
    }

    /// Books looks for the format and opens its sheet.
    private func get(_ format: BookFormat, of book: BookLibrary.Book) {
        shelf.wanted = .init(format: format, book: book)
        store.pages = NavigationPath()
        store.section = .books
    }
}

/// A book's reviews over its page: Hardcover's or the Goodreads ones the server keeps, picked under
/// the title where both have some.
struct BookReviewsSheet: View {
    let title: String
    let ratings: BookRatings
    private let sources: [RatingSource.Kind]
    @State private var source: RatingSource.Kind
    /// How tall the reviews are, once laid out: a book with none gets a short sheet.
    @State private var height: CGFloat?
    @Environment(\.dismiss) private var dismiss

    init(title: String, reviewing: BookReviewing) {
        (self.title, ratings, sources) = (title, reviewing.ratings, reviewing.sources)
        _source = State(initialValue: reviewing.first)
    }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Reviews").font(.title.bold())
                        Text(title).font(.title3).foregroundStyle(.secondary).lineLimit(2)
                    }
                    if sources.count > 1 {
                        Picker("Reviews", selection: $source) {
                            ForEach(sources, id: \.self) { Text($0.name).tag($0) }
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        .fixedSize()
                    }
                    BookReviewsList(ratings: ratings, source: source)
                }
                .padding(28)
            }
            .onScrollGeometryChange(for: CGFloat.self) { $0.contentSize.height } action: { height = $1 }
            .frame(height: min(height ?? 610, 610))
            Divider()
            HStack {
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
            .controlSize(.large)
            .padding(16)
        }
        .frame(width: 620)
    }
}

/// The audiobook's chapters on its page: the one Resume picks up in is marked, with how far through it the person is,
/// and a click plays from a chapter's start. Six at first, from just before where the person is; Show All has the rest.
private struct BookChapters: View {
    let chapters: [BookAbout.Chapter]
    /// Where Resume picks up, if the person started it.
    let at: Double?
    /// When the sentence the person read to is read in the audiobook, with KOReader sync and Read Along.
    let readTo: Double?
    /// Nil while the audiobook can't play, as offline when it isn't on this Mac.
    let play: ((Double) -> Void)?
    @State private var showsAll = false

    private static let few = 6

    var body: some View {
        let current = at.flatMap { at in chapters.lastIndex { $0.start <= at } }
        let read = readTo.flatMap { at in chapters.lastIndex { $0.start <= at } }
        let first = max(0, min((current ?? 0) - 1, chapters.count - Self.few))
        let rows = showsAll ? Array(chapters.indices) : Array(first..<min(first + Self.few, chapters.count))
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                SectionHeader("Chapters", count: chapters.count)
                Spacer()
                if chapters.count > Self.few {
                    Button(showsAll ? "Show Fewer" : "Show All") { withAnimation(Motion.layout) { showsAll.toggle() } }
                        .buttonStyle(.plain)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: 720)
            VStack(spacing: 0) {
                ForEach(rows, id: \.self) { index in
                    ChapterRow(number: index + 1, chapter: chapters[index], at: index == current ? at : nil, isReadTo: index == read, play: play)
                    if index != rows.last { Divider().padding(.leading, 48) }
                }
            }
            .frame(maxWidth: 720, alignment: .leading)
        }
        .padding(.horizontal, Look.page)
    }
}

/// One line of a book's place card: a symbol, how far, then the rest quieter, and what goes at its end.
private struct PlaceRow<End: View>: View {
    let symbol, lead: String
    let rest: [String]
    @ViewBuilder let end: End

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: symbol).font(.system(size: 14)).foregroundStyle(.secondary).frame(width: 20)
            Text("\(Text(lead).fontWeight(.semibold))\(Text(([""] + [rest.filter { !$0.isEmpty }.joined(separator: " · ")]).joined(separator: ", ")).foregroundStyle(.secondary))")
                .font(.system(size: 14))
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 12)
            end
        }
    }
}

/// One chapter: its number, or Play under the pointer, its title, and its length, or what is
/// left of it where the person is.
private struct ChapterRow: View {
    let number: Int
    let chapter: BookAbout.Chapter
    /// Where the person is, when that is in this chapter.
    let at: Double?
    /// Whether the person read to this chapter, on the KOReader sync server.
    let isReadTo: Bool
    let play: ((Double) -> Void)?
    @State private var isHovered = false

    var body: some View {
        let length = max(chapter.end - chapter.start, 0)
        let shows = isHovered && play != nil
        Button { play?(chapter.start) } label: {
            HStack(spacing: 12) {
                ZStack {
                    Text("\(number)").opacity(shows ? 0 : 1)
                    Image(systemName: "play.fill").opacity(shows ? 1 : 0)
                }
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
                .monospacedDigit()
                .frame(width: 28)
                VStack(alignment: .leading, spacing: 6) {
                    Text(chapter.title.isEmpty ? "Chapter \(number)" : chapter.title)
                        .font(.system(size: 13, weight: at == nil && !isReadTo ? .regular : .semibold))
                        .lineLimit(1)
                    if let at, length > 0 { ThinBar(value: (at - chapter.start) / length).frame(maxWidth: 200) }
                }
                Spacer(minLength: 12)
                if isReadTo, at == nil {
                    Text("You read to here").font(.system(size: 13, weight: .medium)).foregroundStyle(.tint)
                } else {
                    Text(at.map { timeLeft(chapter.end - $0) } ?? runtime(max(1, Int((length / 60).rounded()))))
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
            }
            .padding(.vertical, 9)
            .padding(.horizontal, 8)
            .contentShape(.rect)
            .background(shows ? Color.primary.opacity(0.06) : .clear, in: .rect(cornerRadius: 8))
        }
        .buttonStyle(.plain)
        .disabled(play == nil)
        .onHover { isHovered = $0 }
        .animation(Motion.hover, value: isHovered)
        .help(play == nil ? "" : "Listen from here")
        .accessibilityLabel("\(chapter.title.isEmpty ? "Chapter \(number)" : chapter.title), \(runtime(max(1, Int((length / 60).rounded()))))")
    }
}

/// Both formats of one book. Downloads only a release someone picked, for the format on show, at most once per format.
struct BookSheet: View {
    let book: BookResults.Book
    /// The formats already in the library.
    let owned: Set<BookFormat>
    let opening: BookFormat
    @Environment(\.dismiss) private var dismiss
    @Environment(Store.self) private var store
    @State private var picked: BookFormat?
    /// Each format's releases, kept apart so a list that arrives late never shows under the other format.
    @State private var releases: [BookFormat: [BookReleases.Release]] = [:]
    @State private var failures: [BookFormat: String] = [:]
    @State private var added: Set<BookFormat> = []
    @State private var selection: String?
    @State private var order = [KeyPathComparator(\BookReleases.Release.seeders, order: .reverse)]
    @State private var sendFailure: String?
    @State private var isSending = false

    private var format: BookFormat { picked ?? opening }

    private func fields(_ format: BookFormat) -> [String: Any] {
        ["provider": book.provider, "id": book.id, "title": book.title, "author": book.author, "format": format.rawValue,
         "picture": book.picture ?? NSNull()]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .bottom, spacing: 20) {
                Picture(id: book.picture, title: book.title, symbol: format.symbol, width: 110)
                    .shadow(color: .black.opacity(0.3), radius: 14, y: 8)
                VStack(alignment: .leading, spacing: 6) {
                    Text(book.title).font(.title.bold()).lineLimit(3).textSelection(.enabled)
                    if !book.byline.isEmpty { Text(book.byline).font(.title3).foregroundStyle(.secondary) }
                    HStack(spacing: 12) {
                        Picker("Format", selection: Binding(get: { format }, set: { choose($0) })) {
                            ForEach(BookFormat.allCases, id: \.self) { Text($0.name) }
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        .fixedSize()
                        .disabled(isSending)
                        if owned.contains(format) {
                            Label("Already in your library", systemImage: "checkmark.circle.fill")
                                .foregroundStyle(.secondary)
                                .transition(.opacity)
                        }
                    }
                    .padding(.top, 8)
                }
                .padding(.bottom, 6)
            }
            .padding(24)

            copies
                .frame(height: 260)
                .background(.background, in: .rect(cornerRadius: Look.cardRadius))
                .clipShape(.rect(cornerRadius: Look.cardRadius))
                .overlay { RoundedRectangle(cornerRadius: Look.cardRadius, style: .continuous).strokeBorder(.separator) }
                .padding(.horizontal, 24)

            HStack(spacing: 12) {
                if added.contains(format) || sendFailure != nil {
                    Label(added.contains(format) ? "Added" : sendFailure ?? "",
                          systemImage: added.contains(format) ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                        .symbolRenderingMode(.multicolor)
                        .fontWeight(.medium)
                        .transition(.opacity)
                }
                Spacer()
                if isSending { ProgressView().controlSize(.small) }
                Button(added.isEmpty ? "Cancel" : "Done") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .disabled(isSending)
                if !added.contains(format) {
                    Button("Download") { Task { await send() } }
                        .buttonStyle(.borderedProminent)
                        .keyboardShortcut(.defaultAction)
                        .disabled(selection == nil || isSending)
                }
            }
            .controlSize(.large)
            .padding(24)
            .animation(Motion.appear, value: added)
            .animation(Motion.appear, value: sendFailure)
        }
        .frame(width: 840)
        .background(alignment: .top) { Backdrop(picture: book.picture).frame(height: 240) }
        .animation(Motion.appear, value: Pictures.shared.images[book.picture ?? ""] != nil)
        .animation(Motion.appear, value: format)
        .interactiveDismissDisabled(isSending)
        .task(id: "\(format) \(store.reloads)") { await load(format) }     // Try Again reads a failed one again.
    }

    @ViewBuilder private var copies: some View {
        if let releases = releases[format] {
            if releases.isEmpty {
                ContentUnavailableView(format == .ebook ? "No Ebooks Found" : "No Audiobooks Found", systemImage: "magnifyingglass")
            } else {
                Table(releases.sorted(using: order), selection: $selection, sortOrder: $order) {
                    TableColumn("Release", value: \.title) { Text($0.title).help($0.title) }.width(min: 260)
                    // Often missing. The release's name usually says them.
                    if releases.contains(where: { !$0.format.isEmpty }) {
                        TableColumn("Format", value: \.format) { Text($0.format.uppercased()) }.width(60)
                    }
                    if releases.contains(where: { !$0.language.isEmpty }) {
                        TableColumn("Language", value: \.language) { Text($0.language) }.width(70)
                    }
                    TableColumn("Size") { Text($0.size).monospacedDigit() }.width(70)
                    TableColumn("Seeds", value: \.seeders) { Text($0.seeders, format: .number).monospacedDigit() }.width(56)
                    TableColumn("Source", value: \.indexer) { Text($0.indexer) }.width(min: 90, ideal: 110)
                }
                .alternatingRowBackgrounds(.disabled)
                .disabled(isSending || added.contains(format))
                .id(format)
            }
        } else if let failure = failures[format] {
            Placeholder(isLoading: false, failure: failure)
        } else {
            ProgressView("Looking for copies. This can take up to a minute.")
                .controlSize(.large)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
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
