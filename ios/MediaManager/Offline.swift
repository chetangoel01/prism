import SwiftUI

// How the app looks while the server can't be reached (Reach): one screen of what is on this phone over the tabs
// (OfflineScreen), and what is known of each title from this phone alone.

/// A book's download button, as a movie's (DownloadButton): one Download keeps every format it has, the audiobook
/// with the downloads and the ebook with the reader.
struct BookDownloadButton: View {
    let book: BookLibrary.Book

    var body: some View {
        if let audio = book.audiobook {
            DownloadButton(playable: .book(audio.item, picture: book.picture), title: book.title, subtitle: book.authors.joined(separator: ", "),
                           choices: [], round: true, ebook: book.ebook?.item)
        } else if let ebook = book.ebook?.item {
            let reader = Reader.shared
            Group {
                if reader.kept.contains(ebook) {
                    Menu {
                        Button("Remove Download", systemImage: "trash", role: .destructive) { reader.forget(ebook) }
                    } label: {
                        DownloadButton.look(Image(systemName: "checkmark"))
                    }
                    .accessibilityLabel("Downloaded")
                } else if reader.keeping.contains(ebook) {
                    DownloadButton.look(ProgressView())
                } else {
                    Button { Task { await reader.keep(ebook, audio: nil, title: book.title) } } label: {
                        DownloadButton.look(Image(systemName: "arrow.down"))
                    }
                    .accessibilityLabel("Download")
                }
            }
            .buttonStyle(.plain)
        }
    }
}

extension Playable.Kind {
    /// What stands for it where it has no picture.
    var symbol: String {
        switch self {
        case .movie: "film"
        case .episode: "tv"
        case .video: "video"
        case .book: "headphones"
        }
    }
}

extension Store {
    /// Whether the book's ebook opens: online, or downloaded.
    func canRead(_ book: BookLibrary.Book) -> Bool {
        book.ebook.map { Reach.shared.isOnline || Reader.shared.kept.contains($0.item) } ?? false
    }

    /// The audiobooks part way through, the last listened to first.
    var listening: [BookLibrary.Book] {
        (books?.books ?? []).filter { $0.audiobook?.resumeAt != nil && ($0.audiobook?.heard ?? 1) > 0 }
            .sorted { ($0.audiobook?.heard ?? 0) > ($1.audiobook?.heard ?? 0) }
    }

    /// Pulled down: read everything again. A screen named has its answers read anew in one reply first, which `read`'s
    /// calls are then answered with (Screens).
    func pulled(_ screen: String? = nil, _ read: () async -> Void) async {
        if let screen { await Screens.shared.load([screen], fresh: true) }
        await read()
    }
}

extension Downloaded {
    /// Where to resume a title on this phone, by where the person got to here: the library's place is as last read.
    func resumePoint(of playable: Playable) -> Double? {
        guard let title = title(for: playable), title.place > 0, title.place < title.kept.duration * 0.9 else { return nil }
        return title.place
    }

    /// Whether every format the book has is on this phone.
    func isKept(_ book: BookLibrary.Book) -> Bool {
        book.audiobook.map { title(for: .book($0.item)) != nil } != false && book.ebook.map { Reader.shared.kept.contains($0.item) } != false
    }

    /// What is on this phone part way through, the last watched first.
    var partWay: [Title] {
        titles.filter { resumePoint(of: $0.playable) != nil }.sorted { ($0.unsent ?? $0.added) > ($1.unsent ?? $1.added) }
    }

    /// The books on this phone by their ebook alone, by title. One with its audiobook is among the titles.
    var ebooksAlone: [BookLibrary.Book] {
        (Store.shared.books?.books ?? []).filter { book in
            book.ebook.map { Reader.shared.kept.contains($0.item) } == true && book.audiobook.flatMap { title(for: .book($0.item)) } == nil
        }
        .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }
}

/// "Last answered 2:41 PM", or with its day when that wasn't today.
func lastAnswered(_ date: Date) -> String {
    "Last answered " + (Calendar.current.isDateInToday(date) ? date.formatted(date: .omitted, time: .shortened)
                                                             : date.formatted(date: .abbreviated, time: .shortened))
}

// MARK: The offline screen

/// While the server can't be reached, over the tabs: what is on this phone, as Home shows it, under a card that
/// says the server is away. What waits for the server to download, what the person is part way through on its
/// pictures, then shelves of the movies, the shows (each opens its episodes) and the books. A tap plays. The server
/// answering brings the tabs back (AppTabs).
struct OfflineScreen: View {
    /// The ebook open in the reader, which AppTabs shows, so that the server coming back doesn't close it.
    @Binding var reading: Reader.Book?
    @State private var path: [OfflineShow] = []
    @State private var isShowingSettings = Preview.word("settings") != nil
    @Environment(\.pageMargin) private var pageMargin

    var body: some View {
        NavigationStack(path: $path) {
            ScrollView {
                VStack(alignment: .leading, spacing: 30) {
                    // The iPad's pages draw their own names: the system's stands further left than what is under it.
                    if OfflineShelves.isPad {
                        Text("Offline").font(.largeTitle.bold()).accessibilityAddTraits(.isHeader)
                            .pageMargins()
                            .padding(.bottom, -14)
                    }
                    OfflineStatus().pageMargins()
                    OfflineShelves(reading: $reading)
                }
                .padding(.vertical, OfflineShelves.isPad ? 16 : 8)
            }
            .scrollEdgeEffectStyle(.soft, for: .top)
            .modifier(OfflineMiniPlayer())
            .navigationTitle(OfflineShelves.isPad ? "" : "Offline")
            .navigationDestination(for: OfflineShow.self) { show in
                OfflineShowScreen(name: show.name).modifier(OfflineMiniPlayer())
            }
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Settings", systemImage: "gearshape") { isShowingSettings = true }
                }
            }
            .refreshable { await Reach.shared.check() }
            .task {
                // tests/offline.py: "open:1" opens the first show's episodes, "read:1" the first book's ebook.
                guard Preview.number("open") != nil || Preview.word("read") != nil else { return }
                try? await Task.sleep(for: .seconds(1))
                let shelf = OfflineShelf()
                if let n = Preview.number("open"), n > 0, let show = shelf.shows.dropFirst(n - 1).first { path = [OfflineShow(name: show.name)] }
                if Preview.word("read") != nil, let ebook = shelf.books.compactMap(\.ebook).first { reading = ebook }
            }
        }
        .environment(\.pageMargin, OfflineShelves.isPad ? PadLook.page : pageMargin)
        .sheet(isPresented: $isShowingSettings) { SettingsScreen().presentationSizing(.page) }
    }
}

/// A show on the offline screen, which opens its episodes.
struct OfflineShow: Hashable {
    let name: String
}

/// The book playing, over the bottom of an offline screen, which scrolls clear of it.
private struct OfflineMiniPlayer: ViewModifier {
    @State private var player = Player.shared

    func body(content: Content) -> some View {
        content
            .safeAreaInset(edge: .bottom) {
                if player.book != nil {
                    MiniPlayer()
                        .frame(height: 56)
                        .glassEffect(.regular.interactive(), in: .capsule)
                        .frame(maxWidth: 600)
                        .padding(.horizontal, 16)
                        .padding(.bottom, 4)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .animation(Motion.layout, value: player.book != nil)
    }
}

/// What the offline screen says first: that the server can't be reached, when it last answered, and Try Again.
private struct OfflineStatus: View {
    var body: some View {
        let reach = Reach.shared
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: "icloud.slash")
                .font(.title2.weight(.medium))
                .keepsToItsRoom()
                .foregroundStyle(.secondary)
                .frame(width: 50, height: 50)
                .background(.fill.tertiary, in: .circle)
                .accessibilityHidden(true)     // Else VoiceOver reads the symbol's own name, "Not Uploaded to iCloud".
            VStack(alignment: .leading, spacing: 3) {
                Text("Can’t Reach \(Helper.serverName)").font(.headline)
                Text(["Your downloads still play.", reach.since.map { lastAnswered($0) + "." }].compactMap { $0 }.joined(separator: " "))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Group {
                    if reach.isChecking {
                        ProgressView().frame(height: 34)
                    } else {
                        Button("Try Again") { Task { await reach.check() } }
                            .buttonStyle(.glass)
                    }
                }
                .padding(.top, 8)
            }
            Spacer(minLength: 0)
        }
        .padding(16)
        .frame(maxWidth: 640, alignment: .leading)
        .background(.background.secondary, in: .rect(cornerRadius: 22, style: .continuous))
    }
}

/// The offline screen's shelves: what waits to download, under the card that says why, then what is part way through,
/// the movies, the shows and the books. Nothing Downloaded when there is none of that.
private struct OfflineShelves: View {
    @Binding var reading: Reader.Book?

    static let isPad = UIDevice.current.userInterfaceIdiom == .pad
    private static let poster: CGFloat = isPad ? PadLook.poster : 128
    private static let cover: CGFloat = isPad ? 170 : 150
    private static let wide: CGFloat = isPad ? PadLook.wide : 300

    var body: some View {
        let shelf = OfflineShelf()
        if shelf.isEmpty {
            EmptyScreen(title: "Nothing Downloaded", symbol: "arrow.down.circle",
                        message: "Download movies\(ServerParts.shared.has("books") ? ", episodes and books" : " and episodes") from their pages, once \(Helper.serverName) is back, to have them here.")
                .padding(.top, 40)
        }
        if !shelf.waiting.isEmpty {
            row("Waiting to Download") {
                ForEach(shelf.waiting) { wanted in
                    let (name, number) = OnThisIPad.names(wanted.title, wanted.subtitle, wanted.playable.kind)
                    WatchCard(backdrop: OfflineShelf.backdrop(wanted.playable, name: name), poster: wanted.picture, title: name,
                              subtitle: [number, Downloaded.shared.status(of: wanted)].filter { !$0.isEmpty }.joined(separator: " · "),
                              symbol: wanted.playable.kind.symbol, progress: Downloaded.shared.soFar[wanted.id])
                        .frame(width: Self.wide)
                        .contextMenu {
                            Button("Stop Download", systemImage: "stop.circle", role: .destructive) { Downloaded.shared.cancel(wanted.playable) }
                        }
                }
            }
        }
        let watching = shelf.continuing.filter { $0.playable.kind != .book }
        if !watching.isEmpty {
            row("Continue Watching") {
                ForEach(watching) { title in
                    let (name, number) = OfflineShelf.names(title)
                    Button { play(title, fromStart: false) } label: {
                        WatchCard(backdrop: OfflineShelf.backdrop(title), poster: title.picture, title: name,
                                  subtitle: [number, timeLeft(title.kept.duration - title.place)].filter { !$0.isEmpty }.joined(separator: " · "),
                                  symbol: title.playable.kind.symbol, progress: title.place / max(title.kept.duration, 1))
                    }
                    .waitsToPlay(over: title.playable)
                    .buttonStyle(.plain)
                    .frame(width: Self.wide)
                    .modifier(menu(title, name: name))
                }
            }
        }
        let listening = shelf.continuing.compactMap { title in shelf.books.first { $0.audio?.id == title.id } }
        if !listening.isEmpty {
            row("Continue Listening") {
                ForEach(listening) { book in bookCell(book, line: book.audio.map { timeLeft($0.kept.duration - $0.place) } ?? "") }
            }
        }
        if !shelf.movies.isEmpty {
            row("Movies") {
                ForEach(shelf.movies) { title in
                    Button { play(title, fromStart: false) } label: {
                        PosterCell(picture: title.picture, title: title.kept.title,
                                   subtitle: [length(title.kept.duration), fileSize(title.bytes)].joined(separator: " · "),
                                   symbol: "film", progress: Downloaded.shared.resumePoint(of: title.playable).map { $0 / max(title.kept.duration, 1) },
                                   isWatched: title.isWatched)
                    }
                    .waitsToPlay(over: title.playable)
                    .buttonStyle(.plain)
                    .frame(width: Self.poster)
                    .modifier(menu(title, name: title.kept.title))
                }
            }
        }
        if !shelf.shows.isEmpty {
            row("TV Shows") {
                ForEach(shelf.shows) { show in
                    NavigationLink(value: OfflineShow(name: show.name)) {
                        PosterCell(picture: show.episodes.first?.picture, title: show.name,
                                   subtitle: show.episodes.count == 1 ? "1 episode" : "\(show.episodes.count) episodes", symbol: "tv")
                    }
                    .buttonStyle(.plain)
                    .frame(width: Self.poster)
                }
            }
        }
        if !shelf.books.isEmpty {
            row("Books") {
                ForEach(shelf.books) { book in bookCell(book, line: book.author) }
            }
        }
    }

    /// A titled shelf at the screen's margin.
    private func row(_ title: String, @ViewBuilder content: @escaping () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.title2.bold()).lineLimit(1).pageMargins().accessibilityAddTraits(.isHeader)
            Shelf(spacing: Self.isPad ? 18 : 12, content: content)
        }
    }

    /// A book's cover: a tap plays its audiobook, or opens its ebook when that is all there is. A book with both has
    /// Read under it, apart from the cover.
    private func bookCell(_ book: OfflineShelf.Book, line: String) -> some View {
        let audio = book.audio
        let place = audio.flatMap { audio in Downloaded.shared.resumePoint(of: audio.playable).map { $0 / max(audio.kept.duration, 1) } }
        return VStack(alignment: .leading, spacing: 8) {
            let cover = Button {
                if let audio { play(audio, fromStart: false) } else { reading = book.ebook }
            } label: {
                PosterCell(picture: book.picture, title: book.title, subtitle: line,
                           symbol: audio == nil ? "book.closed" : "headphones", progress: place, aspect: 1)
            }
            .buttonStyle(.plain)
            if let audio { cover.waitsToPlay(over: audio.playable) } else { cover }
            if audio != nil, let ebook = book.ebook {
                Button("Read", systemImage: "book") { reading = ebook }
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.capsule)
                    .controlSize(.small)
            }
        }
        .frame(width: Self.cover, alignment: .leading)
        .modifier(RemovingMenu(name: book.title) {
            if let audio { Downloaded.shared.remove(audio) }
            if let ebook = book.ebook { Reader.shared.forget(ebook.ebook) }     // A book's one Download kept both.
        } items: {
            if let audio {
                Button("Listen", systemImage: "play.fill") { play(audio, fromStart: false) }
                if place != nil {
                    Button("Listen from Beginning", systemImage: "arrow.counterclockwise") { play(audio, fromStart: true) }
                }
            }
            if let ebook = book.ebook { Button("Read", systemImage: "book") { reading = ebook } }
        })
    }

    /// Play, Play from Beginning when part way through, and Remove.
    private func menu(_ title: Downloaded.Title, name: String) -> some ViewModifier {
        RemovingMenu(name: name) { Downloaded.shared.remove(title) } items: {
            Button("Play", systemImage: "play.fill") { play(title, fromStart: false) }
            if Downloaded.shared.resumePoint(of: title.playable) != nil {
                Button("Play from Beginning", systemImage: "arrow.counterclockwise") { play(title, fromStart: true) }
            }
        }
    }

    private func play(_ title: Downloaded.Title, fromStart: Bool) {
        Task { await Player.shared.play(title.playable, fromStart: fromStart) }
    }
}

/// A show's episodes on this phone, in order. A tap plays one from where the person got to.
private struct OfflineShowScreen: View {
    let name: String
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let episodes = OfflineShelf().shows.first { $0.name == name }?.episodes ?? []
        List {
            // Apart from the episodes: in one section with them, its round corners met their square ones.
            if let first = episodes.first {
                Section {
                    Artwork(id: OfflineShelf.backdrop(first).map { "wide:" + $0 } ?? first.picture, title: name, symbol: "tv",
                            aspect: 16.0 / 9, radius: 22)
                        .listRowInsets(EdgeInsets())
                        .listRowBackground(Color.clear)
                        .accessibilityHidden(true)
                }
            }
            ForEach(episodes) { episode in
                let place = Downloaded.shared.resumePoint(of: episode.playable)
                let number = OfflineShelf.names(episode).1
                Button { play(episode, fromStart: false) } label: {
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(episode.kept.title).lineLimit(2)
                            Text([number, place.map { timeLeft(episode.kept.duration - $0) } ?? length(episode.kept.duration),
                                  fileSize(episode.bytes)].filter { !$0.isEmpty }.joined(separator: " · "))
                                .font(.subheadline).foregroundStyle(.secondary).monospacedDigit()
                            if let place {
                                Progress(fraction: place / max(episode.kept.duration, 1)).frame(maxWidth: 160).padding(.top, 3)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        if episode.isWatched { WatchedTick() }
                    }
                    .padding(.vertical, 2)
                    .contentShape(.rect)
                }
                .tint(.primary)
                .modifier(RemovingMenu(name: [name, number].filter { !$0.isEmpty }.joined(separator: " · "), swipes: true) {
                    Downloaded.shared.remove(episode)
                } items: {
                    Button("Play", systemImage: "play.fill") { play(episode, fromStart: false) }
                    if place != nil {
                        Button("Play from Beginning", systemImage: "arrow.counterclockwise") { play(episode, fromStart: true) }
                    }
                })
            }
        }
        .listStyle(.insetGrouped)
        .listSectionSpacing(.compact)
        .navigationTitle(name)
        .navigationBarTitleDisplayMode(.inline)
        // Its last episode removed: back to the list.
        .onChange(of: episodes.isEmpty) { if episodes.isEmpty { dismiss() } }
    }

    private func play(_ episode: Downloaded.Title, fromStart: Bool) {
        Task { await Player.shared.play(episode.playable, fromStart: fromStart) }
    }
}

/// What is on this phone, as the offline screen lists it. As the Mac's.
struct OfflineShelf {
    /// A show by its name, with its episodes here in order.
    struct Show: Identifiable {
        let name: String
        let episodes: [Downloaded.Title]
        var id: String { name }
    }

    /// A book on this phone: by its audiobook, its ebook, or both.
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
        let library = Store.shared.books?.books ?? []
        let heard = titles.filter { $0.playable.kind == .book }.map { title in
            let book = library.first { $0.audiobook?.item == title.playable.id }
            let ebook = book.flatMap { book in book.ebook.flatMap { Reader.shared.kept.contains($0.item) ? Reader.Book(book) : nil } }
            return Book(id: title.id, title: book?.title ?? title.kept.title, author: book?.author ?? title.kept.subtitle,
                        picture: book?.picture ?? title.picture, audio: title, ebook: ebook)
        }
        let read = downloads.ebooksAlone.compactMap { book in
            Reader.Book(book).map { Book(id: "ebook:" + $0.ebook, title: book.title, author: book.author, picture: book.picture, audio: nil, ebook: $0) }
        }
        books = (heard + read).sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        waiting = downloads.waiting + downloads.arrivals.map(\.waiting)
    }

    /// A movie's or a book's name; an episode's show, with "S1 E3", from the "Slow Horses · S1 E3" it was kept with.
    static func names(_ title: Downloaded.Title) -> (String, String) {
        OnThisIPad.names(title.kept.title, title.kept.subtitle, title.playable.kind)
    }

    /// A movie's backdrop, or an episode's show's, as the library was last read.
    @MainActor static func backdrop(_ title: Downloaded.Title) -> String? { backdrop(title.playable, name: names(title).0) }

    /// A movie's backdrop, or the show's by its name for an episode.
    @MainActor static func backdrop(_ playable: Playable, name: String) -> String? {
        let library = Store.shared.library
        return switch playable.kind {
        case .movie: library?.movies?.first { String($0.tmdbId) == playable.id }?.backdrop
        case .episode: library?.shows?.first { $0.title == name }?.backdrop
        case .video, .book: nil
        }
    }

    /// Where an episode comes in its show: by its season, then its number.
    private static func order(_ episode: Downloaded.Title) -> (Int, Int) {
        let numbers = names(episode).1.split { !$0.isNumber }.compactMap { Int($0) }
        return (numbers.first ?? 0, numbers.dropFirst().first ?? 0)
    }
}
