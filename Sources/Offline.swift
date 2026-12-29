import SwiftUI

// How the window looks while the server can't be reached (Reach): one page of what is on this Mac, over the tabs' screens
// and the pages on them, which are there again as they were once it answers (Store.stack). As the iPhone's Offline.swift.

/// The offline page's place on the window's stack.
struct OfflinePlace: Hashable {}

/// A show on the offline page, which opens its episodes over it.
struct OfflineShow: Hashable {
    let name: String
}

extension Downloaded {
    /// Whether the book's ebook opens: online, or downloaded.
    func canRead(_ book: BookLibrary.Book) -> Bool {
        book.ebook.map { Reach.shared.isOnline || Reader.shared.kept.contains($0.item) } ?? false
    }

    /// Whether every format the book has is on this Mac.
    func isKept(_ book: BookLibrary.Book) -> Bool {
        book.audiobook.map { title(for: .book($0.item)) != nil } != false && book.ebook.map { Reader.shared.kept.contains($0.item) } != false
    }

    /// Where to resume a title on this Mac, by where the person got to here: the library's place is as last read.
    func resumePoint(of playable: Playable) -> Double? {
        guard let title = title(for: playable), title.place > 0, title.place < title.kept.duration * 0.9 else { return nil }
        return title.place
    }

    /// What is on this Mac part way through, the last watched first.
    var partWay: [Title] {
        titles.filter { resumePoint(of: $0.playable) != nil }.sorted { ($0.unsent ?? $0.added) > ($1.unsent ?? $1.added) }
    }

    /// The books on this Mac by their ebook alone, by title. One with its audiobook is among the titles.
    var ebooksAlone: [BookLibrary.Book] {
        (BookShelf.shared.books ?? []).filter { book in
            book.ebook.map { Reader.shared.kept.contains($0.item) } == true && book.audiobook.flatMap { title(for: .book($0.item)) } == nil
        }
        .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }
}

/// A book's Download, Stop Download or Remove Download, as a movie's (DownloadItems): one Download keeps every format
/// it has, the audiobook with the downloads and the ebook with the reader.
struct BookDownloadItems: View {
    let book: BookLibrary.Book

    var body: some View {
        let downloads = Downloaded.shared
        let audio = book.audiobook.map { Playable.book($0.item, picture: book.picture) }
        let state = audio.map(downloads.state(of:)) ?? .none
        if let audio, state != .none, state != .kept {
            Button("Stop Download", systemImage: "stop.circle") { downloads.cancel(audio) }
        } else if downloads.isKept(book) {
            if let title = audio.flatMap(downloads.title(for:)) {
                // The ebook goes with it.
                Button("Remove Download…", systemImage: "minus.circle") { downloads.removing = Removal(title) }
            } else if let ebook = book.ebook {
                Button("Remove Download", systemImage: "minus.circle") { Reader.shared.forget(ebook.item) }
            }
        } else {
            Button("Download to This Mac", systemImage: "arrow.down.circle") {
                if let audio, state == .none { downloads.download(audio, title: book.title, subtitle: book.author, height: 0) }
                if let ebook = book.ebook, !Reader.shared.kept.contains(ebook.item) {
                    Task { await Reader.shared.keep(ebook.item, audio: book.audiobook?.item, title: book.title) }
                }
            }
        }
    }
}

/// "Last answered 2:41 PM", or with its day when that wasn't today.
func lastAnswered(_ date: Date) -> String {
    "Last answered " + (Calendar.current.isDateInToday(date) ? date.formatted(date: .omitted, time: .shortened)
                                                             : date.formatted(date: .abbreviated, time: .shortened))
}

// MARK: The offline page

/// While the server can't be reached, over the tabs' screens: what is on this Mac, as Home shows it, with the server's
/// state where the tabs were (OfflineStatus). What the person was last watching fills the top of the window, then shelves
/// of what waits to download, what is part way through, the movies, the shows (each opens its episodes) and the books. A
/// click plays; Remove, in a picture's menu, asks first, as nothing downloads again until the server is back. Back never
/// leaves it: the server answering brings the tabs back, with the page that was open.
struct OfflinePage: View {
    @Environment(Store.self) private var store
    @Environment(\.openWindow) private var openWindow
    /// The window's height, which the picture at the top takes most of.
    @State private var height: CGFloat = 800
    @State private var openedForPreview = false

    var body: some View {
        let shelf = OfflineShelf(), lead = OfflineShelf.lead, heroHeight = max(height - 300, 380)
        ScrollView {
            VStack(alignment: .leading, spacing: Look.section) {
                if let lead { hero(lead, height: heroHeight) }
                OfflineShelves(shelf: shelf, lead: lead)
            }
            .padding(.top, lead == nil ? Look.page / 2 : 0)
            .padding(.bottom, Look.page)
            .frame(maxWidth: .infinity, alignment: .topLeading)
        }
        // In the middle of the window, as every empty page's words are.
        .overlay {
            if shelf.isEmpty {
                let titles = ServerParts.shared.has("books") ? "movies, episodes and books" : "movies and episodes"
                ContentUnavailableView("Nothing Downloaded", systemImage: "arrow.down.circle",
                                       description: Text("Download \(titles) from their pages, once \(Helper.serverName) is back, to have them here."))
            }
        }
        .scrollIndicators(.never)
        // The picture runs under the toolbar, with the server's state on it.
        .ignoresSafeArea(.container, edges: lead == nil ? [] : .top)
        .pictureUnderToolbar(lead != nil, until: heroHeight - 120)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
        // Nothing to go back to from here. Hidden for good, a show opened over it would have no Back button either.
        .navigationBarBackButtonHidden(store.awayShows.isEmpty)
        .task {
            // tests/offline.py: "open:1" opens the first show's episodes.
            guard !openedForPreview, let n = Preview.number("open"), n > 0 else { return }
            openedForPreview = true
            try? await Task.sleep(for: .seconds(1))
            if let show = OfflineShelf().shows.dropFirst(n - 1).first { store.awayShows = [OfflineShow(name: show.name)] }
        }
    }

    /// What the person was last watching, or the newest download, on its backdrop, with Resume.
    private func hero(_ title: Downloaded.Title, height: CGFloat) -> some View {
        let (name, number) = OfflineShelf.names(title)
        let place = Downloaded.shared.resumePoint(of: title.playable)
        let item = OfflineShelf.item(title)
        return Hero(backdrop: OfflineShelf.backdrop(title), height: height) {
            Text(place == nil ? "On This Mac" : "Continue Watching")
                .font(.system(size: 12, weight: .semibold))
                .textCase(.uppercase)
                .tracking(1.2)
                .foregroundStyle(.white.opacity(0.7))
                .readableOnPicture()
            HeroMark(logo: item.logo, asking: false, title: name).padding(.top, 12)
            Text([number, place.map { timeLeft(title.kept.duration - $0) } ?? runtime(Int(title.kept.duration / 60)), item.facts]
                .filter { !$0.isEmpty }.joined(separator: " · "))
                .font(.system(size: 15)).foregroundStyle(.white.opacity(0.75)).monospacedDigit().readableOnPicture().padding(.top, 14)
            let overview = firstSentence(item.overview)
            if !overview.isEmpty {
                Text(overview).font(.system(size: 15)).foregroundStyle(.white.opacity(0.92))
                    .lineLimit(3)
                    .readableOnPicture()
                    .frame(maxWidth: 480, alignment: .leading)
                    .padding(.top, 12)
            }
            HStack(spacing: 12) {
                Button { play(title) } label: {
                    Label(place == nil ? "Play" : "Resume", systemImage: "play.fill").waitsToPlay(title.playable)
                }
                .buttonStyle(PrimaryButton())
                .disabled(Player.shared.isBusy(besides: title.playable))
                if title.playable.kind == .episode {
                    Button("Episodes") { store.awayShows = [OfflineShow(name: name)] }.buttonStyle(GlassButton())
                }
            }
            .padding(.top, 26)
        }
        .accessibilityElement(children: .contain)
    }

    private func play(_ title: Downloaded.Title) {
        Task { await Player.shared.play(title.playable, fromStart: false, opening: openWindow) }
    }
}

/// A download that Remove Download was chosen for, which asks first: a movie, an episode or an audiobook takes as long to
/// come again as it did the first time, and nothing comes again while the server is away. An ebook alone is back in
/// moments, so with the server there it goes at once.
struct Removal: Identifiable {
    let id: String
    let name: String
    let remove: () -> Void

    init(id: String, name: String, remove: @escaping () -> Void) { (self.id, self.name, self.remove) = (id, name, remove) }

    /// An episode goes by its show: "Slow Horses · S1 E3".
    init(_ title: Downloaded.Title) {
        let byShow = title.playable.kind == .episode && !title.kept.subtitle.isEmpty
        self.init(id: title.id, name: byShow ? title.kept.subtitle : title.kept.title) { Downloaded.shared.remove(title) }
    }
}

extension View {
    /// The main window asks for whatever menu Remove Download was chosen in (`Downloaded.removing`).
    func asksToRemove(_ removing: Binding<Removal?>) -> some View {
        confirmationDialog("Remove “\(removing.wrappedValue?.name ?? "")” from this Mac?", item: removing) { removal in
            Button("Remove Download", role: .destructive) { removal.remove() }
        } message: { _ in
            Text(Reach.shared.isOnline ? "Downloading it again takes about as long as it did the first time. It stays on \(Helper.serverName)."
                                       : "It can download again once \(Helper.serverName) is back.")
        }
    }
}

/// Where the tabs were: that the server can't be reached, when it last answered, and Try Again.
struct OfflineStatus: View {
    var body: some View {
        let reach = Reach.shared
        HStack(spacing: 10) {
            Image(systemName: "icloud.slash")
                .font(.system(size: 14, weight: .medium))
                .accessibilityHidden(true)     // Else VoiceOver reads the symbol's own name, "Not Uploaded to iCloud".
            Text("Can’t Reach \(Helper.serverName)").font(.system(size: 13, weight: .semibold))
            if let since = reach.since {
                Text(lastAnswered(since)).font(.system(size: 13)).foregroundStyle(.secondary)
            }
            if reach.isChecking {
                ProgressView().controlSize(.small)
            } else {
                Button("Try Again") { Task { await reach.check() } }
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.capsule)
                    .controlSize(.small)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.primary)
            }
        }
        .lineLimit(1)
        .padding(.leading, 14)
        .padding(.trailing, 6)
        .fixedSize()
    }
}

/// Server Details while the server can't be reached.
struct ServerAway: View {
    var body: some View {
        let reach = Reach.shared
        ContentUnavailableView {
            Label("Can’t Reach \(Helper.serverName)", systemImage: "icloud.slash")
        } description: {
            if let since = reach.since { Text(lastAnswered(since)) }
        } actions: {
            Button("Try Again") { Task { await reach.check() } }.disabled(reach.isChecking)
        }
    }
}

/// The offline page's shelves: what waits to download, what is part way through (besides what the picture at the top
/// shows), the movies, the shows and the books.
private struct OfflineShelves: View {
    let shelf: OfflineShelf
    let lead: Downloaded.Title?
    @Environment(Store.self) private var store
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        if !shelf.waiting.isEmpty {
            Shelf(title: "Waiting to Download") {
                ForEach(shelf.waiting, id: \.card) { wanted in
                    let downloads = Downloaded.shared
                    let (name, number) = OnThisMac.names(wanted.title, wanted.subtitle, wanted.playable.kind)
                    let soFar = downloads.soFar(of: wanted.playable)
                    WideCard(backdrop: OnThisMac.backdrop(wanted.playable, show: name), poster: wanted.playable.picture,
                             symbol: OnThisMac.symbol(wanted.playable.kind), title: name,
                             note: [number, soFar.map(percentDone), downloads.waitingWords(for: wanted)]
                                 .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · "),
                             progress: soFar) {
                        EmptyView()
                    } actions: {
                        EmptyView()
                    }
                    .contextMenu { Button("Stop Download", systemImage: "stop.circle") { downloads.cancel(wanted.playable) } }
                }
            }
        }
        let watching = shelf.continuing.filter { $0.playable.kind != .book && $0.id != lead?.id }
        if !watching.isEmpty {
            Shelf(title: "Continue Watching") {
                ForEach(watching) { title in
                    let (name, number) = OfflineShelf.names(title)
                    WatchCard(wide: OfflineShelf.backdrop(title).map { "wide:" + $0 }, poster: title.picture,
                              symbol: OnThisMac.symbol(title.playable.kind), title: name,
                              note: [number, timeLeft(title.kept.duration - title.place)].filter { !$0.isEmpty }.joined(separator: " · "),
                              progress: title.place / max(title.kept.duration, 1), playable: title.playable) {
                        play(title, fromStart: false)
                    }
                    .contextMenu { menu(title) }
                }
            }
        }
        let listening = shelf.continuing.compactMap { title in shelf.books.first { $0.audio?.id == title.id } }
        if !listening.isEmpty {
            Shelf(title: "Continue Listening") {
                ForEach(listening) { book in bookCard(book, note: book.audio.map { timeLeft($0.kept.duration - $0.place) } ?? "") }
            }
        }
        if !shelf.movies.isEmpty {
            Shelf(title: "Movies") {
                ForEach(shelf.movies) { title in
                    Button { play(title, fromStart: false) } label: {
                        PosterCard(picture: title.picture, symbol: "film", title: title.kept.title,
                                   subtitle: [runtime(Int(title.kept.duration / 60)), fileSize(title.bytes)].filter { !$0.isEmpty }.joined(separator: " · "),
                                   progress: Downloaded.shared.resumePoint(of: title.playable).map { $0 / max(title.kept.duration, 1) }) {
                            if title.isWatched { WatchedTick() }
                        } actions: {
                            HoverCircle(title: "Play", symbol: "play.fill", playable: title.playable) { play(title, fromStart: false) }
                        }
                    }
                    .buttonStyle(Pressable())
                    .help(title.kept.title)
                    .contextMenu { menu(title) }
                }
            }
        }
        if !shelf.shows.isEmpty {
            Shelf(title: "TV Shows") {
                ForEach(shelf.shows) { show in
                    Button { store.awayShows = [OfflineShow(name: show.name)] } label: {
                        PosterCard(picture: show.episodes.first?.picture, symbol: "tv", title: show.name,
                                   subtitle: show.episodes.count == 1 ? "1 episode" : "\(show.episodes.count) episodes")
                    }
                    .buttonStyle(Pressable())
                    .help(show.name)
                }
            }
        }
        if !shelf.books.isEmpty {
            Shelf(title: "Books") {
                ForEach(shelf.books) { book in bookCard(book, note: "") }
            }
        }
    }

    /// A book's cover: a click plays its audiobook, or opens its ebook when that is all there is. Under the pointer,
    /// Listen and Read apart.
    private func bookCard(_ book: OfflineShelf.Book, note: String) -> some View {
        let audio = book.audio
        let place = audio.flatMap { audio in Downloaded.shared.resumePoint(of: audio.playable).map { $0 / max(audio.kept.duration, 1) } }
        let removal = Removal(id: book.id, name: book.title) {
            if let audio { Downloaded.shared.remove(audio) }
            if let ebook = book.ebook { Reader.shared.forget(ebook.ebook) }     // A book's one Download kept both.
        }
        return Button {
            if let audio { play(audio, fromStart: false) } else if let ebook = book.ebook { read(ebook) }
        } label: {
            PosterCard(picture: book.picture, symbol: audio == nil ? "book.closed" : "headphones", title: book.title,
                       subtitle: book.author, note: note, progress: place) {
                EmptyView()
            } actions: {
                HStack(spacing: 12) {
                    if let audio { HoverCircle(title: "Listen", symbol: "play.fill", playable: audio.playable) { play(audio, fromStart: false) } }
                    if let ebook = book.ebook { HoverCircle(title: "Read", symbol: "book.fill") { read(ebook) } }
                }
            }
        }
        .buttonStyle(Pressable())
        .help([book.title, book.author].filter { !$0.isEmpty }.joined(separator: "\n"))
        .contextMenu {
            if let audio {
                Button("Listen", systemImage: "play.fill") { play(audio, fromStart: false) }
                if place != nil {
                    Button("Listen from Beginning", systemImage: "arrow.counterclockwise") { play(audio, fromStart: true) }
                }
            }
            if let ebook = book.ebook { Button("Read", systemImage: "book") { read(ebook) } }
            Button("Remove Download…", systemImage: "minus.circle") { Downloaded.shared.removing = removal }
        }
    }

    /// Play, Play from Beginning when part way through, and Remove, which asks first.
    @ViewBuilder private func menu(_ title: Downloaded.Title) -> some View {
        Button("Play", systemImage: "play.fill") { play(title, fromStart: false) }
        if Downloaded.shared.resumePoint(of: title.playable) != nil {
            Button("Play from Beginning", systemImage: "arrow.counterclockwise") { play(title, fromStart: true) }
        }
        Button("Remove Download…", systemImage: "minus.circle") { Downloaded.shared.removing = Removal(title) }
    }

    private func play(_ title: Downloaded.Title, fromStart: Bool) {
        Task { await Player.shared.play(title.playable, fromStart: fromStart, opening: openWindow) }
    }

    private func read(_ book: Reader.Book) {
        openWindow(id: "reader")
        Task { await Reader.shared.open(book) }
    }
}

/// A show on the offline page, as its page in the library: its backdrop with Play for the episode to go on with, then its
/// episodes on this Mac, a row for each season.
struct OfflineShowPage: View {
    private let name: String
    @Environment(Store.self) private var store
    @Environment(\.openWindow) private var openWindow
    /// Its episodes as the server last had them, for their stills and what happens in them.
    @State private var known: [String: Episodes.Episode] = [:]

    init(name: String) { self.name = name }

    var body: some View {
        let episodes = OfflineShelf().shows.first { $0.name == name }?.episodes ?? []
        let next = episodes.first { Downloaded.shared.resumePoint(of: $0.playable) != nil } ?? episodes.first { !$0.isWatched } ?? episodes.first
        TitleScroll(below: 300) { height in
            if let next {
                let item = OfflineShelf.item(next)
                Hero(backdrop: OfflineShelf.backdrop(next), height: height, bottom: 24) {
                    HeroMark(logo: item.logo, asking: false, title: name, width: 360, height: 140)
                    FactsLine(parts: [item.facts, "\(episodes.count) \(episodes.count == 1 ? "episode" : "episodes") on this Mac"])
                    if !item.overview.isEmpty { Overview(text: item.overview).padding(.top, 14) }
                    let place = Downloaded.shared.resumePoint(of: next.playable)
                    Button { play(next, fromStart: false) } label: {
                        PlayLabel(title: (place == nil ? "Play " : "Resume ") + OfflineShelf.names(next).1,
                                  left: place.map { timeLeft(next.kept.duration - $0) } ?? "")
                            .waitsToPlay(next.playable)
                    }
                    .buttonStyle(PrimaryButton())
                    .disabled(Player.shared.isBusy(besides: next.playable))
                    .padding(.top, 26)
                }
            }
            let seasons = episodes.reduce(into: [Int]()) { if $0.last != OfflineShelf.number($1).season { $0.append(OfflineShelf.number($1).season) } }
            ForEach(seasons, id: \.self) { season in
                Shelf(title: season == 0 ? "Specials" : "Season \(season)") {
                    ForEach(episodes.filter { OfflineShelf.number($0).season == season }, content: card)
                }
            }
        }
        .navigationTitle(name)
        .task(id: name) {
            guard let tvdb = LibraryStore.shared.library?.shows?.first(where: { $0.title == name })?.tvdbId,
                  let list: Episodes = Remembered.value("episodes", ["tvdb": tvdb]) else { return }
            known = Dictionary(list.episodes.map { ($0.id, $0) }) { $1 }
        }
        // Its last episode removed: back to the offline page.
        .onChange(of: episodes.isEmpty) { if episodes.isEmpty { store.goBack() } }
    }

    private func card(_ episode: Downloaded.Title) -> some View {
        let place = Downloaded.shared.resumePoint(of: episode.playable), number = OfflineShelf.number(episode)
        let about = known[episode.playable.id]
        return EpisodeTile(playable: episode.playable, still: about?.still,
                           fallback: OfflineShelf.backdrop(episode).map { "wide:" + $0 } ?? episode.picture,
                           facts: ["\(number.season == 0 ? "Special" : "Episode") \(number.episode)",
                                   place.map { timeLeft(episode.kept.duration - $0) } ?? runtime(Int(episode.kept.duration / 60)),
                                   fileSize(episode.bytes)],
                           title: episode.kept.title, overview: about?.overview,
                           progress: place.map { $0 / max(episode.kept.duration, 1) }, isWatched: episode.isWatched) {
            Button("Play", systemImage: "play.fill") { play(episode, fromStart: false) }
            if place != nil {
                Button("Play from Beginning", systemImage: "arrow.counterclockwise") { play(episode, fromStart: true) }
            }
            Button("Remove Download…", systemImage: "minus.circle") { Downloaded.shared.removing = Removal(episode) }
        }
    }

    private func play(_ episode: Downloaded.Title, fromStart: Bool) {
        Task { await Player.shared.play(episode.playable, fromStart: fromStart, opening: openWindow) }
    }
}

/// What is on this Mac, as the offline page lists it. As the iPhone's.
struct OfflineShelf {
    /// A show by its name, with its episodes here in order.
    struct Show: Identifiable {
        let name: String
        let episodes: [Downloaded.Title]
        var id: String { name }
    }

    /// A book on this Mac: by its audiobook, its ebook, or both.
    struct Book: Identifiable {
        let id, title, author: String
        let picture: String?
        let audio: Downloaded.Title?
        let ebook: Reader.Book?
    }

    /// Part way through, the last played first: movies, episodes and audiobooks.
    let continuing: [Downloaded.Title]
    let movies: [Downloaded.Title]
    let shows: [Show]
    let books: [Book]
    /// Asked for, and waiting for the server to send.
    let waiting: [Downloaded.Waiting]

    var isEmpty: Bool { continuing.isEmpty && movies.isEmpty && shows.isEmpty && books.isEmpty && waiting.isEmpty }

    @MainActor init() {
        let downloads = Downloaded.shared, titles = downloads.titles
        continuing = downloads.partWay
        movies = titles.filter { $0.playable.kind == .movie }.sorted { $0.kept.title.localizedStandardCompare($1.kept.title) == .orderedAscending }
        shows = Dictionary(grouping: titles.filter { $0.playable.kind == .episode }) { Self.names($0).0 }
            .map { Show(name: $0.key, episodes: $0.value.sorted { Self.order($0) < Self.order($1) }) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        let library = BookShelf.shared.books ?? []
        let heard = titles.filter { $0.playable.kind == .book }.map { title in
            let book = library.first { $0.audiobook?.item == title.playable.id }
            let ebook = book.flatMap { book in
                book.ebook.flatMap { Reader.shared.kept.contains($0.item) ? Reader.Book(ebook: $0.item, audio: title.playable.id, title: book.title) : nil }
            }
            return Book(id: title.id, title: book?.title ?? title.kept.title, author: book?.author ?? title.kept.subtitle,
                        picture: book?.picture ?? title.picture, audio: title, ebook: ebook)
        }
        let read = downloads.ebooksAlone.compactMap { book in
            book.ebook.map {
                Book(id: "ebook:" + $0.item, title: book.title, author: book.author, picture: book.picture, audio: nil,
                     ebook: Reader.Book(ebook: $0.item, audio: book.audiobook?.item, title: book.title))
            }
        }
        books = (heard + read).sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        waiting = downloads.waiting
    }

    /// A movie's name; a book's, with its author; an episode's show, with "S1 E3", from the "Slow Horses · S1 E3" it was
    /// kept with.
    static func names(_ title: Downloaded.Title) -> (String, String) {
        OnThisMac.names(title.kept.title, title.kept.subtitle, title.playable.kind)
    }

    /// What the picture at the top of the offline page shows: what was last watched part way through, else the newest
    /// download, either with a backdrop. None without one.
    @MainActor static var lead: Downloaded.Title? {
        let downloads = Downloaded.shared
        let candidates = downloads.partWay + downloads.titles.sorted { $0.added > $1.added }
        return candidates.first { $0.playable.kind != .book && backdrop($0) != nil }
    }

    /// A movie's backdrop, or an episode's show's, as the library was last read.
    @MainActor static func backdrop(_ title: Downloaded.Title) -> String? {
        OnThisMac.backdrop(title.playable, show: names(title).0)
    }

    /// A movie's or a show's logo, facts and overview, as the library was last read.
    @MainActor static func item(_ title: Downloaded.Title) -> (logo: String?, facts: String, overview: String) {
        let library = LibraryStore.shared.library
        switch title.playable.kind {
        case .movie:
            guard let movie = library?.movies?.first(where: { String($0.tmdbId) == title.playable.id }) else { return (nil, "", "") }
            return (MovieLogos.shared.found[movie.tmdbId] ?? nil, [movie.year > 0 ? String(movie.year) : "", movie.genres.first ?? ""]
                .filter { !$0.isEmpty }.joined(separator: " · "), movie.overview)
        case .episode:
            guard let show = library?.shows?.first(where: { $0.title == names(title).0 }) else { return (nil, "", "") }
            return (show.logo, show.genres.first ?? "", show.overview)
        case .video, .book:
            return (nil, "", "")
        }
    }

    /// An episode's season, 0 for the specials, and its number in it.
    static func number(_ episode: Downloaded.Title) -> (season: Int, episode: Int) {
        let numbers = names(episode).1.split { !$0.isNumber }.compactMap { Int($0) }
        return (numbers.first ?? 0, numbers.dropFirst().first ?? 0)
    }

    /// Where an episode comes in its show, the specials last, as on its page in the library.
    private static func order(_ episode: Downloaded.Title) -> (Int, Int) {
        let (season, episode) = number(episode)
        return (season == 0 ? .max : season, episode)
    }
}
