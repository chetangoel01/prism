import SwiftUI

/// Books on the iPad, as the Mac's: the page's title with the order and Library | Discover beside it, Continue
/// Listening, then a wall of covers. A cover opens its book's page; holding it offers Listen, Read and Delete. Offline,
/// only what is on this iPad. Discover (BookDiscover.swift) has books to get, pushed on this tab's stack.
struct PadBooks: View {
    enum Sort: String, CaseIterable { case added = "Recently Added", title = "Title", author = "Author" }

    @Environment(Store.self) private var store
    @State private var sort = Sort.added
    @State private var path = NavigationPath()
    @State private var deleting: Deletable?
    @State private var reading: Reader.Book?
    /// Library or Discover, as this iPad last showed it.
    @AppStorage("booksShown") private var savedShown = BooksScreen.Shown.library
    /// tests/phone-screens.py's "books:discover" picks one without changing what this iPad remembers.
    @State private var previewShown = Preview.word("books").flatMap { BooksScreen.Shown(rawValue: $0.capitalized) }
    @State private var position = ScrollPosition()

    private var canDiscover: Bool {
        Reach.shared.isOnline && (ServerParts.shared.has("hardcover") || ServerParts.shared.has("bookDownloads"))
    }
    private var isDiscover: Bool { canDiscover && (previewShown ?? savedShown) == .discover }
    private var choice: Binding<BooksScreen.Shown> {
        Binding(get: { isDiscover ? .discover : .library }, set: { if previewShown != nil { previewShown = $0 } else { savedShown = $0 } })
    }

    private var books: [BookLibrary.Book] {
        let all = (store.books?.books ?? []).filter { store.isShown($0) }
        let byTitle = { (a: BookLibrary.Book, b: BookLibrary.Book) in a.title.localizedStandardCompare(b.title) == .orderedAscending }
        return switch sort {
        case .added: all.sorted { $0.added > $1.added }
        case .title: all.sorted(by: byTitle)
        case .author: all.sorted { $0.author == $1.author ? byTitle($0, $1) : $0.author.localizedStandardCompare($1.author) == .orderedAscending }
        }
    }

    var body: some View {
        let books = books, listening = store.listening, isDiscover = isDiscover
        NavigationStack(path: $path) {
            ScrollView {
                VStack(alignment: .leading, spacing: PadLook.section) {
                    OfflineNote(margin: PadLook.page)
                    if !books.isEmpty || canDiscover {
                        HStack(alignment: .firstTextBaseline, spacing: 24) {
                            Text("Books").font(.largeTitle.bold()).accessibilityAddTraits(.isHeader)
                            Spacer(minLength: 12)
                            if !isDiscover, books.count > 1 {
                                PadQuietMenu(title: sort.rawValue) {
                                    Picker("Sort By", selection: $sort) {
                                        ForEach(Sort.allCases, id: \.self) { Text($0.rawValue) }
                                    }
                                    .pickerStyle(.inline)
                                }
                            }
                            if canDiscover {
                                Picker("Show", selection: choice) {
                                    ForEach(BooksScreen.Shown.allCases, id: \.self) { Text($0.rawValue) }
                                }
                                .pickerStyle(.segmented)
                                .fixedSize()
                            }
                        }
                        .padding(.horizontal, PadLook.page)
                    }
                    if isDiscover {
                        BookDiscover(position: $position)
                    } else if !listening.isEmpty {
                        continueListening(listening)
                    }
                    if !isDiscover, !books.isEmpty {
                        VStack(alignment: .leading, spacing: 16) {
                            if !listening.isEmpty { SectionTitle("All Books") }
                            PadPosterGrid {
                                ForEach(books) { book in
                                    NavigationLink(value: book) {
                                        PadPoster(picture: book.picture, title: book.title, subtitle: book.author, symbol: "book.closed",
                                                  progress: book.audiobook.flatMap { audio in
                                                      Downloaded.shared.resumeAt(audio).map { $0 / max(audio.duration, 1) }
                                                  })
                                    }
                                    .buttonStyle(Pressable())
                                    .contextMenu { menu(book) }
                                }
                            }
                        }
                    }
                }
                .padding(.vertical, 16)
            }
            .scrollPosition($position)
            .overlay { if !isDiscover { placeholder(isEmpty: books.isEmpty) } }
            .overlay(alignment: .bottom) { if isDiscover { QuickRequestBar() } }
            .refreshable {
                await store.pulled("books") {
                    if isDiscover { await BookDiscovery.shared.load(again: true) }
                    await store.loadBooks()
                }
            }
            .task { if store.books == nil { await store.loadBooks() } }
            .task(id: store.books != nil) {
                // tests/phone-screens.py: "open:N" opens the Nth cover, as on the phone.
                if path.isEmpty, let number = Preview.number("open"), number > 0, let book = books.dropFirst(number - 1).first {
                    path.append(book)
                }
            }
            .deletes($deleting)
            .fullScreenCover(item: $reading) { _ in ReaderScreen() }
            .onChange(of: reading) { if let reading { Task { await Reader.shared.open(reading) } } }
            .serverItem()
            .libraryDestinations()
            .bookPlaces()
        }
        .environment(\.openTitle) { path.append($0) }
        .pageHistory($path)
        .environment(\.openBook, OpenBookAction { place in
            if case .book(let card) = place, let book = store.books?.book(card) { path.append(book) } else { path.append(place) }
        })
    }

    private func continueListening(_ books: [BookLibrary.Book]) -> some View {
        PadShelf(title: "Continue Listening") {
            ForEach(books) { book in
                if let audiobook = book.audiobook {
                    let downloads = Downloaded.shared
                    Button { listen(book, fromStart: false) } label: {
                        PadPoster(picture: book.picture, title: book.title, subtitle: downloads.left(audiobook), symbol: "headphones",
                                  progress: (downloads.resumeAt(audiobook) ?? 0) / max(audiobook.duration, 1), aspect: 1)
                    }
                    .waitsToPlay(over: .book(audiobook.item))
                    .buttonStyle(Pressable())
                    .frame(width: PadLook.poster)
                    .contextMenu {
                        Button("Go to Book", systemImage: "book.closed") { path.append(book) }
                        menu(book)
                    }
                }
            }
        }
    }

    /// A cover's menu: what its page's "…" has, with Listen and Read first.
    @ViewBuilder private func menu(_ book: BookLibrary.Book) -> some View {
        if let audio = book.audiobook, store.canListen(book) {
            Button(Downloaded.shared.resumeAt(audio) == nil ? "Listen" : "Resume", systemImage: "play.fill") { listen(book, fromStart: false) }
        }
        if store.canRead(book) { Button("Read", systemImage: "book") { reading = Reader.Book(book) } }
        Divider()
        BookDownloadItems(book: book)
        if Reach.shared.isOnline {
            Divider()
            Button("Delete…", systemImage: "trash", role: .destructive) { deleting = .book(id: book.id) }
        }
    }

    private func listen(_ book: BookLibrary.Book, fromStart: Bool) {
        guard let audio = book.audiobook else { return }
        Task { await Player.shared.play(.book(audio.item, picture: book.picture), fromStart: fromStart) }
    }

    @ViewBuilder private func placeholder(isEmpty: Bool) -> some View {
        if isEmpty {
            if !Reach.shared.isOnline {
                NothingDownloaded(message: "Download books from their pages to listen and read without \(Helper.serverName).")
            } else if let failure = store.booksFailure {
                EmptyScreen(title: "Audiobookshelf Isn’t Answering", symbol: "exclamationmark.triangle", message: failure)
            } else if store.books == nil {
                ProgressView()
            } else {
                EmptyScreen(title: "No Books Yet", symbol: "books.vertical", message: "Books you get show here.")
            }
        }
    }
}

/// A book's page on the iPad: its cover over a blur of itself under the bars, the title, the author, one quiet line of
/// facts and Hardcover's score, Listen or Resume (Read for an ebook alone) and a "…" with the rest, Ratings & Reviews
/// beside them on a 13-inch iPad held sideways (below them otherwise), then what Audiobookshelf has of it. Offline, only a book on this iPad opens;
/// the rest of the page stays as last read.
struct PadBook: View {
    let book: BookLibrary.Book
    @Environment(Store.self) private var store
    @State private var abouts = BookAbouts.shared
    @State private var deleting: Deletable?
    @State private var reviewing: BookReviewing?
    @State private var width: CGFloat = 1180
    @State private var reading: Reader.Book?
    /// Read Along's place in the audiobook, for the reader about to open.
    @State private var along: Double?
    @State private var position = ScrollPosition(edge: .top)
    /// Where the KOReader sync server says the person read to.
    @State private var synced: SyncPlace?

    /// The latest read, so where the person got to moves after listening.
    private var current: BookLibrary.Book { store.books?.books.first { $0.id == book.id } ?? book }

    var body: some View {
        let book = current
        let audio = book.audiobook
        let about = abouts[book.id]
        PadHeroPage(below: 300, position: $position) { _ in
            // Beside the cover and a column wide enough for the buttons, with room between them: so on a 13-inch iPad
            // held sideways, and below on an 11-inch one.
            let beside = width - 2 * PadLook.page >= 210 + 32 + 520 + 40 + 380
            VStack(alignment: .leading, spacing: 32) {
                HStack(alignment: .top, spacing: 0) {
                    HStack(alignment: .bottom, spacing: 32) {
                        Artwork(id: book.picture, title: book.title, symbol: "book.closed",
                                aspect: audio != nil && book.ebook == nil ? 1 : 2.0 / 3, radius: 8)
                            .frame(width: 210)
                            .shadow(color: .black.opacity(0.35), radius: 18, y: 10)
                        VStack(alignment: .leading, spacing: 0) {
                            Text(book.title).font(.largeTitle.bold()).lineLimit(3).minimumScaleFactor(0.7).accessibilityAddTraits(.isHeader)
                            if !book.subtitle.isEmpty {
                                Text(book.subtitle).font(.title3).foregroundStyle(.white.opacity(0.75)).lineLimit(2).padding(.top, 4)
                            }
                            if !book.author.isEmpty { Text(book.author).font(.headline).padding(.top, 10) }
                            PadFacts(parts: [book.about, about?.genres.first ?? "",
                                             BookFormat.allCases.filter(book.formats.contains).map(\.name).joined(separator: " and "),
                                             runtime(Int((audio?.duration ?? 0) / 60)), audio?.finished == true ? "Finished" : "",
                                             Downloaded.shared.isKept(book) ? "On This iPad" : ""])
                            if let ratings = about?.ratings, ratings.scored {
                                BookRatingLine(ratings: ratings, font: .subheadline.weight(.semibold)) { reviewing = BookReviewing(ratings: ratings, source: $0) }
                                    .padding(.top, 10)
                            }
                            if let description = about?.description, !description.isEmpty {
                                PadOverview(text: description).padding(.top, 14)
                            }
                            if store.isShown(book) {
                                HStack(spacing: 12) {
                                    primary(book)
                                    if canReadAlong(book, about) {
                                        Button { readAlong(book) } label: { Label("Read Along", systemImage: "book.pages") }
                                            .buttonStyle(PadGlassButton())
                                    }
                                    PadMoreButton { more(book, about) }
                                }
                                .padding(.top, 26)
                            } else {
                                NotOnThisDevice(onPicture: true).padding(.top, 26)
                            }
                            if let synced, let place = synced.place {
                                BookPlaceCard(book: book, about: about, synced: synced, place: place, listen: canReadAlong(book, about) ? { start in
                                    Task { await Player.shared.play(.book(book.audiobook?.item ?? "", picture: book.picture), fromStart: false, at: start) }
                                } : nil, isPad: true)
                                .padding(.top, 16)
                            }
                        }
                        .padding(.bottom, 2)
                    }
                    if beside, let ratings = about?.ratings {
                        Spacer(minLength: 40)
                        ratingsCard(ratings).frame(width: 380)
                    }
                }
                if !beside, let ratings = about?.ratings { ratingsCard(ratings).frame(maxWidth: 560) }
            }
            .foregroundStyle(.white)
            .environment(\.colorScheme, .dark)
            .padding(.horizontal, PadLook.page)
            .padding(.top, 130)     // Clear of the bars, which the blur runs under.
            .padding(.bottom, 40)
            .frame(maxWidth: .infinity, alignment: .leading)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
            .background { CoverBackdrop(picture: book.picture) }
            if let audio, let chapters = about?.chapters, chapters.count > 1 {
                BookChapterList(chapters: chapters, at: Downloaded.shared.resumeAt(audio), readTo: synced?.listenAt, play: store.canListen(book) ? { start in
                    Task { await Player.shared.play(.book(audio.item, picture: book.picture), fromStart: false, at: start) }
                } : nil, isPad: true)
                .id("chapters")
            }
            PadInformation(rows: bookInformation(book, about))
        }
        .navigationBarTitleDisplayMode(.inline)
        .serverItem()
        .deletes($deleting)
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
            // from its chapters down. "reviews:1" opens its Hardcover reviews, "reviews:goodreads" the
            // Goodreads ones the server keeps.
            if Preview.word("page") == "chapters" {
                try? await Task.sleep(for: .seconds(2))
                position.scrollTo(id: "chapters", anchor: UnitPoint(x: 0.5, y: 0.1))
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
            guard Preview.word("read") != nil, book.ebook != nil else { return }
            try? await Task.sleep(for: .seconds(1))
            reading = Reader.Book(book)
            // The cover over this page ends this task, so the rest runs on its own.
            Task {
                try? await Task.sleep(for: .seconds(3))
                await Reader.shared.turnForPreview()
                if Preview.word("listen") != nil { Reader.shared.listen() }
            }
        }
    }

    /// Ratings & Reviews over the blur: Hardcover's row, and Goodreads' where the server keeps its reviews, open them.
    private func ratingsCard(_ ratings: BookRatings) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Ratings & Reviews").font(.title3.bold())
            BookRatingsCard(ratings: ratings, fill: Color.white.opacity(0.1)) { reviewing = BookReviewing(ratings: ratings, source: $0) }
        }
    }

    @ViewBuilder private func primary(_ book: BookLibrary.Book) -> some View {
        let downloads = Downloaded.shared
        if let audio = book.audiobook, store.canListen(book) {
            let resumeAt = downloads.resumeAt(audio)
            Button { listen(book, fromStart: false) } label: {
                PadPlayLabel(title: resumeAt == nil ? "Listen" : "Resume", left: resumeAt == nil ? "" : downloads.left(audio))
                    .waitsToPlay(.book(audio.item))
            }
            .buttonStyle(PadPrimaryButton())
            .disabled(Player.shared.isBusy(besides: .book(audio.item)))
        } else if store.canRead(book) {
            Button { reading = Reader.Book(book) } label: { Label("Read", systemImage: "book.fill") }
                .buttonStyle(PadPrimaryButton())
        }
    }

    @ViewBuilder private func more(_ book: BookLibrary.Book, _ about: BookAbout?) -> some View {
        if let audio = book.audiobook, store.canListen(book), Downloaded.shared.resumeAt(audio) != nil {
            Button("Listen from Beginning", systemImage: "arrow.counterclockwise") { listen(book, fromStart: true) }
        }
        if store.canListen(book), store.canRead(book) {
            Button(canReadAlong(book, about) ? "Read Without Listening" : "Read", systemImage: "book") { reading = Reader.Book(book) }
        }
        Divider()
        BookDownloadItems(book: book)
        if Reach.shared.isOnline {
            Divider()
            Button("Delete…", systemImage: "trash", role: .destructive) { deleting = .book(id: book.id) }
        }
    }

    private func listen(_ book: BookLibrary.Book, fromStart: Bool) {
        guard let audio = book.audiobook else { return }
        Task { await Player.shared.play(.book(audio.item, picture: book.picture), fromStart: fromStart) }
    }

    private func canReadAlong(_ book: BookLibrary.Book, _ about: BookAbout?) -> Bool {
        about?.readAlong == .ready && store.canListen(book) && store.canRead(book)
    }

    /// The ebook at the sentence the person is at in the audiobook, which plays on from there under the text.
    private func readAlong(_ book: BookLibrary.Book) {
        guard let reader = Reader.Book(book), let audio = book.audiobook else { return }
        along = readAlongTime(audio)
        reading = reader
    }
}

/// A book not in the library on the iPad, pushed as PadBook is: its cover over a blur of itself under the bars, the
/// title, the author, one quiet line of facts and Hardcover's score, its description, Get Ebook and Get Audiobook with
/// Choose a Copy under them, Ratings & Reviews beside them or below, then the other books of its series.
struct PadBookToGet: View {
    let card: BookCard
    @Environment(\.openBook) private var openBook
    @State private var loaded: BookDetails?
    /// Read ahead with Discover's rows, so the page opens filled in; then as last read.
    private var details: BookDetails? { loaded ?? Screens.shared.peek("bookDetails", ["hardcover": card.hardcover]) }
    @State private var failure: String?
    @State private var reviewing: BookReviewing?
    @State private var copies = BookCopies()
    @State private var gets = BookGets.shared
    @State private var width: CGFloat = 1180

    var body: some View {
        // As it was asked for, with what Shelfmark has of it now.
        let shown = details?.card ?? card
        PadHeroPage(below: 300) { _ in
            // Beside the cover and a column wide enough for the buttons, as on PadBook.
            let beside = width - 2 * PadLook.page >= 210 + 32 + 520 + 40 + 380
            VStack(alignment: .leading, spacing: 32) {
                HStack(alignment: .top, spacing: 0) {
                    HStack(alignment: .bottom, spacing: 32) {
                        Artwork(id: shown.picture, title: shown.title, symbol: "book.closed", radius: 8)
                            .frame(width: 210)
                            .shadow(color: .black.opacity(0.35), radius: 18, y: 10)
                        VStack(alignment: .leading, spacing: 0) {
                            Text(shown.title).font(.largeTitle.bold()).lineLimit(3).minimumScaleFactor(0.7).accessibilityAddTraits(.isHeader)
                            // A card that says whether the book has a subtitle lays out the title, the subtitle and the
                            // author from the first frame; one that doesn't keeps a line for the subtitle until the
                            // details come.
                            let known = card.subtitle != nil
                            if known {
                                subtitle(card.subtitle)
                                author(shown)
                            }
                            // What the page's answer brings, in room kept from the first frame (the facts, the ratings
                            // and three lines of description, drawn with the views that show them, so the room is as
                            // tall as they are), so the title, the cover and the buttons stay put as it comes.
                            ZStack(alignment: .topLeading) {
                                VStack(alignment: .leading, spacing: 0) {
                                    if !known {
                                        Text(" ").font(.title3).padding(.top, 4)
                                        Text(" ").font(.headline).padding(.top, 10)
                                    }
                                    PadFacts(parts: [" "])
                                    HStack(spacing: 7) { RatingMark(kind: .hardcover); Image(systemName: "star.fill").imageScale(.small); Text(" ") }
                                        .font(.subheadline.weight(.semibold)).padding(.top, 10)
                                    PadOverview(text: " \n \n ").padding(.top, 14)
                                }
                                .hidden()
                                if let details {
                                    VStack(alignment: .leading, spacing: 0) {
                                        if !known {
                                            subtitle(details.card.subtitle)
                                            author(shown)
                                        }
                                        PadFacts(parts: [shown.year.map(String.init) ?? "", details.genre ?? "",
                                                         details.pages.map { "\($0) pages" } ?? "", shown.place ?? ""])
                                        if let ratings = details.ratings, ratings.scored {
                                            BookRatingLine(ratings: ratings, font: .subheadline.weight(.semibold)) { reviewing = BookReviewing(ratings: ratings, source: $0) }
                                                .padding(.top, 10)
                                        }
                                        if let description = details.description, !description.isEmpty {
                                            PadOverview(text: description).padding(.top, 14)
                                        }
                                    }
                                    .transition(.opacity)
                                } else {
                                    VStack(alignment: .leading, spacing: 0) {
                                        if !known { author(shown) }
                                        PadFacts(parts: [shown.year.map(String.init) ?? "", shown.place ?? ""])
                                        if failure == nil { PendingLines(widths: [150, 520, 520, 340], tops: [10, 14, 0, 0], line: 20) }
                                    }
                                    .transition(.opacity)
                                }
                            }
                            .animation(.easeOut(duration: 0.2), value: details == nil)
                            PadBookGetButtons(card: shown).padding(.top, 26)
                            if shown.library == nil, ServerParts.shared.has("bookDownloads"), Reach.shared.isOnline {
                                ChooseACopy(copies: copies, card: shown, onPicture: true).padding(.top, 12)
                            }
                        }
                        .padding(.bottom, 2)
                    }
                    if beside, let ratings = details?.ratings {
                        Spacer(minLength: 40)
                        ratingsCard(ratings).frame(width: 380)
                    }
                }
                if !beside, let ratings = details?.ratings { ratingsCard(ratings).frame(maxWidth: 560) }
            }
            .foregroundStyle(.white)
            .environment(\.colorScheme, .dark)
            .padding(.horizontal, PadLook.page)
            .padding(.top, 130)     // Clear of the bars, which the blur runs under.
            .padding(.bottom, 40)
            .frame(maxWidth: .infinity, alignment: .leading)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
            .background { CoverBackdrop(picture: shown.picture) }
            if let books = details?.seriesBooks, books.count > 1, let series = shown.series {
                PadShelf(title: series) {
                    ForEach(books) { book in
                        BookTile(book: book, subtitle: book.score.map { "★ \($0.formatted(.number.precision(.fractionLength(1))))" } ?? "",
                                 tag: book.number ?? "")
                            .frame(width: PadLook.poster)
                    }
                }
                // Not this page again.
                .environment(\.openBook, OpenBookAction { place in
                    if case .book(let other) = place, other.hardcover == card.hardcover, other.library == nil { return }
                    openBook(place)
                })
            }
            if details == nil, let failure {
                Label(failure, systemImage: "exclamationmark.triangle.fill").symbolRenderingMode(.multicolor)
                    .padding(.horizontal, PadLook.page)
            }
        }
        .navigationBarTitleDisplayMode(.inline)
        .serverItem()
        .overlay(alignment: .bottom) { QuickRequestBar() }
        .sheet(item: $reviewing) { BookReviewsSheet(reviewing: $0) }
        .sheet(item: $copies.found) { BookCopiesSheet(book: $0, opening: .ebook) }
        .task { await load() }
        .onChange(of: gets.sent) { Task { await load() } }
        .task {
            // tests/phone-screens.py: "get:ebook" presses Get Ebook, "copies:1" Choose a Copy, "reviews:goodreads" opens
            // the Goodreads reviews the server keeps ("reviews:1" Hardcover's).
            try? await Task.sleep(for: .seconds(2))
            if let format = Preview.word("get").flatMap(BookFormat.init(rawValue:)) { gets.get(card, format) }
            if Preview.word("copies") != nil { await copies.find(card) }
            if Preview.word("reviews") != nil { reviewing = await BookReviewing.preview { details?.ratings } }
        }
    }

    /// Ratings & Reviews over the blur: Hardcover's row, and Goodreads' where the server keeps its reviews, open them.
    private func ratingsCard(_ ratings: BookRatings) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Ratings & Reviews").font(.title3.bold())
            BookRatingsCard(ratings: ratings, fill: Color.white.opacity(0.1)) { reviewing = BookReviewing(ratings: ratings, source: $0) }
        }
    }

    @ViewBuilder private func subtitle(_ subtitle: String?) -> some View {
        if let subtitle, !subtitle.isEmpty {
            Text(subtitle).font(.title3).foregroundStyle(.white.opacity(0.75)).lineLimit(2).padding(.top, 4)
        }
    }

    @ViewBuilder private func author(_ card: BookCard) -> some View {
        if !card.author.isEmpty { Text(card.author).font(.headline).padding(.top, 10) }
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

/// The month's trending book at the top of Discover on the iPad, as the Mac's: on a blur of its cover, what it is, how
/// it is rated, the start of its description, and Get Ebook and Get Audiobook. Its cover and title open its page.
struct PadFeaturedBook: View {
    let details: BookDetails
    @Environment(\.openBook) private var openBook
    @State private var reviewing: BookReviewing?

    var body: some View {
        let card = details.card
        HStack(alignment: .bottom, spacing: 28) {
            Button { openBook(.book(card)) } label: {
                Artwork(id: card.picture, title: card.title, symbol: "book.closed", radius: 8)
                    .frame(width: 150)
                    .shadow(color: .black.opacity(0.35), radius: 14, y: 8)
            }
            .buttonStyle(Pressable())
            .accessibilityLabel(card.title)
            VStack(alignment: .leading, spacing: 0) {
                if let rank = details.rank {
                    Text("Trending on Hardcover · #\(rank) This Month")
                        .font(.caption.weight(.semibold))
                        .textCase(.uppercase)
                        .tracking(1.2)
                        .foregroundStyle(.white.opacity(0.7))
                        .padding(.bottom, 8)
                }
                Button { openBook(.book(card)) } label: {
                    Text(card.title).font(.largeTitle.bold()).lineLimit(2).minimumScaleFactor(0.7).multilineTextAlignment(.leading)
                }
                .buttonStyle(.plain)
                if !card.author.isEmpty { Text(card.author).font(.headline).padding(.top, 6) }
                PadFacts(parts: [card.year.map(String.init) ?? "", details.genre ?? "", details.pages.map { "\($0) pages" } ?? "",
                                 card.place ?? ""])
                    .padding(.top, -6)
                if let ratings = details.ratings, ratings.scored {
                    BookRatingLine(ratings: ratings, font: .subheadline.weight(.semibold)) { reviewing = BookReviewing(ratings: ratings, source: $0) }.padding(.top, 10)
                }
                if let description = details.description, !description.isEmpty {
                    // Hardcover's descriptions often run to several paragraphs; the first is enough here.
                    PadOverview(text: description.components(separatedBy: "\n\n").first ?? description).padding(.top, 12)
                }
                PadBookGetButtons(card: card).padding(.top, 22)
            }
            Spacer(minLength: 0)
        }
        .foregroundStyle(.white)
        .environment(\.colorScheme, .dark)
        .padding(28)
        .background {
            Color.black.overlay {
                if let image = card.picture.flatMap({ Pictures.shared.images[$0] }) {
                    Image(uiImage: image).resizable().scaledToFill().blur(radius: 60, opaque: true).opacity(0.7).transition(.opacity)
                }
            }
            .clipped()
            .accessibilityHidden(true)
        }
        .clipShape(.rect(cornerRadius: 24, style: .continuous))
        .padding(.horizontal, PadLook.page)
        .animation(.easeOut(duration: 0.25), value: card.picture.flatMap { Pictures.shared.images[$0] } != nil)
        .sheet(item: $reviewing) { BookReviewsSheet(reviewing: $0) }
    }
}

/// Get Ebook in the white button and Get Audiobook in glass, on a book's picture; where each stands once asked for. A
/// book in the library has Open in Library instead.
private struct PadBookGetButtons: View {
    let card: BookCard
    @Environment(\.openBook) private var openBook
    @State private var gets = BookGets.shared

    var body: some View {
        HStack(spacing: 12) {
            if card.library != nil {
                PadStatus(state: "In your library")
                Button { openBook(.book(card)) } label: { Label("Open in Library", systemImage: "books.vertical") }
                    .buttonStyle(PadGlassButton())
            } else if ServerParts.shared.has("bookDownloads"), Reach.shared.isOnline {
                ForEach(BookFormat.allCases, id: \.self) { format in
                    if gets.isAsked(card, format) {
                        let waiting = gets.isWaiting(card, format) || gets.isSending(card, format)
                        Label(waiting ? "Getting \(format.name)" : "\(format.name) Requested", systemImage: waiting ? "ellipsis" : "clock")
                            .font(.headline)
                            .padding(.horizontal, 26)
                            .frame(minHeight: 48)
                            .glassEffect(.regular, in: .capsule)
                    } else if format == .ebook {
                        Button { gets.get(card, format) } label: { Label("Get Ebook", systemImage: "plus") }
                            .buttonStyle(PadPrimaryButton())
                    } else {
                        Button { gets.get(card, format) } label: { Label("Get Audiobook", systemImage: format.symbol) }
                            .buttonStyle(PadGlassButton())
                    }
                }
            }
        }
        .animation(.smooth, value: BookFormat.allCases.map { gets.isAsked(card, $0) })
    }
}

/// A cover blurred from edge to edge, darkened for the words over it and fading into the page at the foot.
private struct CoverBackdrop: View {
    let picture: String?
    @Environment(\.barsOverPicture) private var bars

    private var image: UIImage? { picture.flatMap { Pictures.shared.images[$0] } }

    var body: some View {
        Color.black
            .overlay {
                // In an overlay, so the picture filling it can't make it taller.
                if let image {
                    Image(uiImage: image).resizable().scaledToFill().blur(radius: 60, opaque: true).opacity(0.7).transition(.opacity)
                }
            }
            .overlay {
                LinearGradient(stops: [.init(color: Color(.systemBackground).opacity(0), location: 0.55),
                                       .init(color: Color(.systemBackground), location: 1)], startPoint: .top, endPoint: .bottom)
            }
            .clipped()
        .padding(.bottom, -60)     // On under the start of what follows.
        .stretchesOnPull(under: bars)
        .animation(.easeOut(duration: 0.25), value: image != nil)
        .accessibilityHidden(true)
    }
}

/// A book's page on the iPad's stacks; the phone's elsewhere.
struct BookDestination: View {
    let book: BookLibrary.Book
    @Environment(Pad.self) private var pad: Pad?

    var body: some View {
        if pad != nil { PadBook(book: book) } else { BookDetail(book: book) }
    }
}

extension Reader.Book {
    /// The book's ebook, read along with its audiobook when it has one.
    init?(_ book: BookLibrary.Book) {
        guard let ebook = book.ebook else { return nil }
        self.init(ebook: ebook.item, audio: book.audiobook?.item, title: book.title, picture: book.picture)
    }
}
