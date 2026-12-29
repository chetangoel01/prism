import SwiftUI

/// What's going on: what needs attention, what the person is part way through, what is
/// downloading, what just arrived and the person's own videos. With no movie or show yet, it says so, and how to get
/// one, rather than show nothing; on a server for books alone, with no book yet or none started.
struct HomeScreen: View {
    let openDownloads: () -> Void
    let openDiscover: () -> Void
    var openBooks: () -> Void = {}
    @Environment(Store.self) private var store
    /// The page Settings opens on, while it is open.
    @State private var settings = Preview.word("settings").map { SettingsPage(rawValue: $0)?.path ?? [] }
    @State private var reading: Reader.Book?
    @State private var path = NavigationPath()

    var body: some View {
        NavigationStack(path: $path) {
            ScrollViewReader { scroller in
                ScrollView {
                    VStack(alignment: .leading, spacing: 30) {
                        if store.isAwaitingDownloads {
                            // Until the downloads list comes with the screen's reply, so Needs Attention is there first.
                            ProgressView().frame(maxWidth: .infinity).padding(.top, 120)
                        } else {
                            attention
                            noTitles
                            continueWatching
                            continueListening
                            onThisDevice.id("downloaded")
                            downloading
                            recentlyAdded
                            HomeVideosShelf(videos: Array((store.library?.videos ?? []).prefix(20)))
                            if store.library == nil, store.libraryFailure != nil, store.downloads == nil {
                                EmptyScreen(title: "\(Helper.serverName) Isn’t Answering", symbol: "wifi.exclamationmark",
                                            message: "Check that Tailscale is on, on this \(UIDevice.current.model), and that \(Helper.serverName) is awake.",
                                            action: ("Try Again", { Task { await store.refreshEverything() } }))
                            } else if store.library == nil, store.downloads == nil {
                                // Until the screen's reply comes, as on the iPad and the Mac.
                                ProgressView().frame(maxWidth: .infinity).padding(.top, 120)
                            }
                        }
                    }
                    .padding(.vertical, 8)
                }
                .task {
                    // "section:downloaded" scrolls to On This iPhone, for tests/phone-screens.py.
                    guard Preview.word("section") == "downloaded" else { return }
                    try? await Task.sleep(for: .seconds(4))
                    withAnimation { scroller.scrollTo("downloaded", anchor: .top) }
                }
            }
            .navigationTitle("Home")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Settings", systemImage: "gearshape") { settings = [] }
                }
            }
            .fullScreenCover(item: $reading) { _ in ReaderScreen() }
            .onChange(of: reading) { if let reading { Task { await Reader.shared.open(reading) } } }
            .refreshable { await store.pulled("home") { await store.refreshEverything() } }
            .task { await store.refreshEverything() }
            .task {
                // Downloads move quickly; the rest is read when the screen opens or is pulled down.
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(5))
                    await store.loadDownloads()
                }
            }
            .libraryDestinations()
        }
        // Around the stack: inside it, Settings goes back to its first page as the offline screen comes or goes.
        .sheet(isPresented: Binding(get: { settings != nil }, set: { if !$0 { settings = nil } })) { SettingsScreen(opening: settings) }
        .opensTitles(on: $path)
        // A tapped notification about the server.
        .onChange(of: store.following, initial: true) {
            guard store.following == .server else { return }
            store.followed()
            settings = SettingsPage.server.path
        }
    }

    // MARK: Needs attention

    /// A row each, which opens the place that puts it right: a download's page, a title's that no copy was found for,
    /// Downloads, or the server's parts in Settings.
    @ViewBuilder private var attention: some View {
        let problems = store.problems
        if !problems.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                ShelfHeader("Needs Attention")
                VStack(spacing: 0) {
                    ForEach(problems) { problem in
                        LeadingRow(title: problem.title) { open(problem) } content: {
                            HStack(spacing: 12) {
                                Image(systemName: problem.symbol).font(.title3).keepsToItsRoom()
                                    .foregroundStyle(.orange).frame(width: 28)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(problem.name).font(.subheadline.weight(.semibold)).lineLimit(1)
                                    Text(problem.line).font(.footnote).foregroundStyle(.secondary).lineLimit(2)
                                }
                                .multilineTextAlignment(.leading)
                            }
                            .padding(.vertical, 4)
                        }
                        if problem.id != problems.last?.id { Divider().padding(.leading, 54) }
                    }
                }
                .background(.background.secondary, in: .rect(cornerRadius: 22, style: .continuous))
                .pageMargins()
            }
        }
    }

    private func open(_ problem: Problem) {
        if problem.place == .server {
            settings = SettingsPage.services.path
        } else if let download = store.downloads?.downloads.first(where: { $0.hash == problem.id }) {
            path.append(DownloadRoute(hash: download.hash))
        } else {
            openDownloads()
        }
    }

    // MARK: Nothing yet

    /// No movie or show to show: why, and the way to one. With nothing read from the server at all, the screen says
    /// that it isn't answering instead, below.
    @ViewBuilder private var noTitles: some View {
        let parts = ServerParts.shared
        if !parts.offersVideo {
            noBooks
        } else if let library = store.library {
            if (library.movies ?? []).isEmpty, (library.shows ?? []).isEmpty {
                let silent = parts.managers.filter { library.errors.contains($0.id) }.map(\.name)
                let nothing = parts.nothingYet
                if !silent.isEmpty {
                    EmptyScreen(title: "Couldn’t Read Your Library", symbol: "exclamationmark.triangle",
                                message: silent.count == 1 ? "\(silent[0]) isn’t answering." : "Radarr and Sonarr aren’t answering.",
                                action: ("Open Settings", { settings = SettingsPage.services.path }))
                } else {
                    let screen = EmptyScreen(title: nothing.title, symbol: nothing.symbol,
                                             message: coming.isEmpty ? "\(nothing.find) It shows here once it has downloaded."
                                                                     : "What’s downloading shows here once it’s done.",
                                             action: ("Go to Discover", openDiscover))
                    if coming.isEmpty, (library.videos ?? []).isEmpty {
                        // Most of the screen, so it sits in the middle, as on the iPad and the Mac. With something
                        // coming or videos to show, at the top, above them.
                        screen.containerRelativeFrame(.vertical) { length, _ in length * 0.8 }
                    } else {
                        screen
                    }
                }
            }
        } else if let failure = store.libraryFailure, store.downloads != nil {
            EmptyScreen(title: "Couldn’t Load Your Library", symbol: "exclamationmark.triangle", message: failure,
                        action: ("Try Again", { Task { await store.refreshEverything() } }))
        }
    }

    /// On a server for books alone, with nothing started or on its way: that there's no book yet, or none started,
    /// and the way to Books. In most of the screen, so it sits in the middle.
    @ViewBuilder private var noBooks: some View {
        if let books = store.books?.books, store.listening.isEmpty, coming.isEmpty {
            let nothing = ServerParts.shared.nothingYet
            let screen = books.isEmpty
                ? EmptyScreen(title: nothing.title, symbol: nothing.symbol,
                              message: "\(nothing.find) It shows here once it has downloaded.", action: ("Go to Books", openBooks))
                : EmptyScreen(title: "Nothing Started Yet", symbol: "books.vertical",
                              message: "The books you read or listen to show here.", action: ("Go to Books", openBooks))
            screen.containerRelativeFrame(.vertical) { length, _ in length * 0.8 }
        }
    }

    // MARK: Continue

    /// A movie or a show's next episode.
    private enum Watching: Identifiable {
        case movie(Library.Movie), episode(Store.UpNext)
        var id: String {
            switch self {
            case .movie(let movie): "movie-\(movie.tmdbId)"
            case .episode(let next): "episode-\(next.id)"
            }
        }
        /// When it was last played, for the row's order.
        var last: Double {
            switch self {
            case .movie(let movie): movie.viewing?.last ?? 0
            case .episode(let next): next.last
            }
        }
    }

    /// Movies and shows together, the last played first.
    private var watching: [Watching] {
        let movies = (store.library?.movies ?? []).filter { resumePoint($0.viewing) != nil && !Watched.shared.hides($0) }
        let shows = store.upNext.filter { !Watched.shared.hides($0.show, played: $0.last) }
        return (movies.map(Watching.movie) + shows.map(Watching.episode)).sorted { $0.last > $1.last }
    }

    @ViewBuilder private var continueWatching: some View {
        let items = watching
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                ShelfHeader("Continue Watching")
                Shelf {
                    ForEach(items) { item in
                        switch item {
                        case .movie(let movie):
                            let at = resumePoint(movie.viewing) ?? 0, total = Double(movie.runtime * 60)
                            Button {
                                Task { await Player.shared.play(.movie(movie.tmdbId, picture: movie.picture), fromStart: false) }
                            } label: {
                                WatchCard(backdrop: movie.backdrop, poster: movie.picture, title: movie.title,
                                          subtitle: total > 0 ? timeLeft(total - at) : "", symbol: "film",
                                          progress: total > 0 ? at / total : nil)
                            }
                            .waitsToPlay(over: .movie(movie.tmdbId))
                            .buttonStyle(.plain)
                            .frame(width: 300)
                            .contextMenu {
                                Button("Play from Beginning", systemImage: "arrow.counterclockwise") {
                                    Task { await Player.shared.play(.movie(movie.tmdbId, picture: movie.picture), fromStart: true) }
                                }
                                NavigationLink(value: movie) { Label("Go to Movie", systemImage: "film") }
                                Divider()
                                WatchedItems(playable: .movie(movie.tmdbId), viewing: movie.viewing) { Watched.shared.leave(movie: movie.tmdbId) }
                            }
                        case .episode(let next):
                            let episode = next.episode
                            Button {
                                Task { await Player.shared.play(.episode(episode.id, picture: next.show.picture), fromStart: false) }
                            } label: {
                                WatchCard(backdrop: next.show.backdrop, poster: next.show.picture, title: next.show.title,
                                          subtitle: "S\(episode.season) E\(episode.number)"
                                              + (episode.position > 0 ? " · " + timeLeft(Double(episode.runtime) - episode.position) : ""),
                                          symbol: "tv",
                                          progress: episode.position > 0 && episode.runtime > 0 ? episode.position / Double(episode.runtime) : nil)
                            }
                            .waitsToPlay(over: .episode(episode.id))
                            .buttonStyle(.plain)
                            .frame(width: 300)
                            .contextMenu {
                                Button("Play from Beginning", systemImage: "arrow.counterclockwise") {
                                    Task { await Player.shared.play(.episode(episode.id, picture: next.show.picture), fromStart: true) }
                                }
                                NavigationLink(value: next.show) { Label("Go to Show", systemImage: "tv") }
                                Divider()
                                WatchedItems(playable: .episode(episode.id), viewing: Viewing(position: episode.position, played: episode.played),
                                             name: "S\(episode.season) E\(episode.number)") { Watched.shared.leave(show: next.show.tvdbId) }
                            }
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder private var continueListening: some View {
        let books = store.listening
        if !books.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                ShelfHeader("Continue Listening")
                Shelf {
                    ForEach(books) { ListeningTile(book: $0).posterWidth(150) }
                }
            }
        }
    }

    // MARK: On this iPhone

    /// What is downloaded to this phone, to watch without the server, and what is on its way.
    @ViewBuilder private var onThisDevice: some View {
        let downloads = Downloaded.shared
        let coming = downloads.waiting + downloads.arrivals.map(\.waiting)
        let kept = downloads.titles.sorted { $0.added > $1.added }
        let ebooks = downloads.ebooksAlone
        if !coming.isEmpty || !kept.isEmpty || !ebooks.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                ShelfHeader("On This \(UIDevice.current.model)")
                Shelf {
                    ForEach(coming) { wanted in
                        PosterCell(picture: wanted.picture, title: wanted.title, subtitle: downloads.status(of: wanted),
                                   symbol: wanted.playable.kind.symbol)
                            .posterWidth(128)
                            .contextMenu {
                                Button("Stop Download", systemImage: "stop.circle", role: .destructive) { downloads.cancel(wanted.playable) }
                            }
                    }
                    ForEach(kept) { title in
                        let place = title.place > 0 && title.place < title.kept.duration * 0.9 ? title.place / title.kept.duration : nil
                        Button {
                            Task { await Player.shared.play(title.playable, fromStart: false) }
                        } label: {
                            PosterCell(picture: title.picture, title: title.kept.title, subtitle: title.kept.subtitle,
                                       symbol: title.playable.kind.symbol, progress: place)
                        }
                        .waitsToPlay(over: title.playable)
                        .buttonStyle(.plain)
                        .posterWidth(128)
                        .modifier(RemovingMenu(name: title.name) { downloads.remove(title) } items: {
                            if place != nil {
                                Button("Play from Beginning", systemImage: "arrow.counterclockwise") {
                                    Task { await Player.shared.play(title.playable, fromStart: true) }
                                }
                            }
                        })
                    }
                    ForEach(ebooks) { book in
                        if let ebook = book.ebook {
                            Button {
                                reading = Reader.Book(ebook: ebook.item, audio: book.audiobook?.item, title: book.title, picture: book.picture)
                            } label: {
                                PosterCell(picture: book.picture, title: book.title, subtitle: book.author, symbol: "book.closed")
                            }
                            .buttonStyle(.plain)
                            .posterWidth(128)
                            .contextMenu {
                                Button("Remove Download", systemImage: "trash", role: .destructive) { Reader.shared.forget(ebook.item) }
                            }
                        }
                    }
                }
            }
        }
    }

    // MARK: Downloading

    private enum Coming: Identifiable {
        case finding(Finding), server(Download)
        var id: String {
            switch self {
            case .finding(let finding): "finding:" + finding.id
            case .server(let download): "server:" + download.hash
            }
        }
    }

    /// What the server is getting: the title the selector is busy finding a copy of, the downloads, what is moving
    /// first, then the titles waiting their turn or for a copy to turn up.
    private var coming: [Coming] {
        let going = (store.downloads?.downloads ?? []).filter { $0.isUnfinished && $0.group != .problem }
            .sorted { ($0.group == .active ? 0 : 1, $0.queuePosition) < ($1.group == .active ? 0 : 1, $1.queuePosition) }
        let looking = store.downloads?.looking ?? []
        return looking.filter(\.isWorking).map(Coming.finding) + going.map(Coming.server)
            + looking.filter { !$0.isWorking }.map(Coming.finding)
    }

    @ViewBuilder private var downloading: some View {
        let list = coming
        if !list.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                ShelfHeader("Downloading Now", action: openDownloads)
                VStack(spacing: 0) {
                    ForEach(list.prefix(4)) { item in
                        switch item {
                        case .finding(let finding):
                            LeadingRow(title: finding.listed, otherwise: openDownloads) { FindingRow(finding: finding) }
                        case .server(let download):
                            LeadingRow { path.append(DownloadRoute(hash: download.hash)) } content: {
                                DownloadRow(download: download, picture: store.pictures[download.hash])
                            }
                        }
                        if item.id != list.prefix(4).last?.id { Divider().padding(.leading, 14) }
                    }
                }
                .background(.background.secondary, in: .rect(cornerRadius: 22, style: .continuous))
                .pageMargins()
                if let downloads = store.downloads, downloads.downloadSpeed > 0 {
                    Text("\(speed(downloads.downloadSpeed)) in all · \(fileSize(downloads.freeSpace)) free on \(Helper.serverName)")
                        .font(.footnote).foregroundStyle(.secondary).pageMargins()
                }
            }
        }
    }

    // MARK: Recently added

    private enum Added: Identifiable {
        case movie(Library.Movie), show(Library.Show)
        var id: String {
            switch self {
            case .movie(let movie): "movie-\(movie.tmdbId)"
            case .show(let show): "show-\(show.tvdbId)"
            }
        }
        var added: Double {
            switch self {
            case .movie(let movie): movie.added ?? 0
            case .show(let show): show.added ?? 0
            }
        }
    }

    @ViewBuilder private var recentlyAdded: some View {
        let items = ((store.library?.movies ?? []).map(Added.movie) + (store.library?.shows ?? []).map(Added.show))
            .sorted { $0.added > $1.added }.prefix(16)
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                ShelfHeader("Recently Added")
                Shelf {
                    ForEach(Array(items)) { item in
                        switch item {
                        case .movie(let movie):
                            NavigationLink(value: movie) {
                                PosterCell(picture: movie.picture, title: movie.title, subtitle: movie.year > 0 ? String(movie.year) : "",
                                           symbol: "film", isWatched: movie.isWatched)
                            }
                            .buttonStyle(.plain).posterWidth(128)
                        case .show(let show):
                            NavigationLink(value: show) {
                                PosterCell(picture: show.picture, title: show.title, subtitle: "TV Show", symbol: "tv")
                            }
                            .buttonStyle(.plain).posterWidth(128)
                        }
                    }
                }
            }
        }
    }
}

/// A title the person is part way through, as the TV app's Up Next: its backdrop at 16:9 with how far they are along
/// the bottom of it, then its name and what is left.
struct WatchCard: View {
    let backdrop: String?
    let poster: String?
    let title, subtitle, symbol: String
    let progress: Double?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Artwork(id: backdrop.map { "wide:" + $0 } ?? poster, title: title, symbol: symbol, aspect: 16.0 / 9, radius: 12)
                .overlay(alignment: .bottom) {
                    if let progress {
                        Progress(fraction: progress, tint: .white)
                            .padding(.horizontal, 12)
                            .padding(.bottom, 10)
                            .background(alignment: .bottom) {
                                LinearGradient(colors: [.clear, .black.opacity(0.45)], startPoint: .top, endPoint: .bottom)
                                    .frame(height: 44)
                            }
                            .clipShape(.rect(cornerRadius: 12, style: .continuous))
                            .environment(\.colorScheme, .dark)
                    }
                }
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.subheadline.weight(.medium)).lineLimit(1)
                if !subtitle.isEmpty {
                    Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }
        }
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
    }
}

/// A row in one of Home's cards: a tap opens the title it is about, else does what is given, and its chevron says so.
private struct LeadingRow<Content: View>: View {
    var title: SearchResults.Title?
    let otherwise: () -> Void
    @ViewBuilder let content: () -> Content
    @Environment(\.openTitle) private var openTitle

    var body: some View {
        Button { if let title { openTitle(title) } else { otherwise() } } label: {
            HStack(spacing: 12) {
                content().frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: "chevron.forward").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 14).padding(.vertical, 10)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }
}
