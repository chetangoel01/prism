import SwiftUI

/// The helper's `library` reply: what Radarr and Sonarr have files for. `errors` names each app that did not answer, or
/// Jellyfin; its part is then as the helper last read it. A list is nil only when it never was.
nonisolated struct Library: Codable, Equatable {
    struct Movie: Codable, Identifiable, Hashable {
        struct Video: Codable, Hashable { let resolution, range, codec: String }
        struct Audio: Codable, Hashable {
            let codec, channels: String
            let languages: [String]
        }
        let id, tmdbId, year, size, runtime: Int
        let title, quality, label, certification, overview: String
        /// The poster, and the backdrop for the top of its page.
        let picture, backdrop: String?
        let added: Double?
        /// Empty when Radarr has not read the file's details.
        let video: Video?
        let audio: Audio?
        let subtitles, genres: [String]
        /// Nil when Jellyfin hasn't added it, or didn't answer.
        let viewing: Viewing?
        /// What a download of it can be; empty when Jellyfin hasn't added it.
        let choices: [DownloadChoice]
        /// False while Jellyfin, which plays it, is still adding its file, in the first minutes after it downloaded. Nil
        /// from a helper older than Dec 23.
        var ready: Bool?
        /// Taken off Continue Watching and not played since. Nil from a helper older than Dec 23.
        var left: Bool?
        /// Why it came as a lesser copy (LesserNote), while its file is the one the server's media selector took as nothing
        /// better was shared. Nil for any other, and from a helper older than release 10.
        var note: String?
    }
    /// A video of the person's own that Jellyfin plays and Radarr doesn't know, by Jellyfin's ID. `picture` is one
    /// Jellyfin made from the video ("video:" and its ID), if it made one.
    struct Video: Codable, Identifiable, Hashable {
        let id, title: String
        let year, runtime: Int
        let added: Double?
        let viewing: Viewing?
        let picture: String?
        var playable: Playable { .video(id, picture: picture) }
    }
    struct Show: Codable, Identifiable, Hashable {
        /// Episodes that have aired or are in the library. Season 0, the specials, only lists what is there.
        struct Season: Codable, Hashable, Identifiable {
            let number, owned, total, size: Int
            /// Why some or all of its episodes came as lesser copies, as Movie's `note`.
            var note: String?
            var id: Int { number }
        }
        let id, tvdbId, year, size, owned, total: Int
        let title, status, overview: String
        /// The poster, the backdrop for the top of its page, and the show's name as a picture to go over it.
        let picture, backdrop, logo: String?
        let added: Double?
        let genres: [String]
        let seasons: [Season]
        /// For its ratings. Nil from a helper older than Dec 7, or when Sonarr doesn't know it.
        var tmdbId: Int?
    }
    let movies: [Movie]?
    let shows: [Show]?
    /// Nil from a helper older than release 12, and when Jellyfin was never read.
    var videos: [Video]?
    let errors: [String]
}

extension Library.Movie {
    /// "4K Dolby Vision", "4K HDR", "4K", or nothing.
    var qualityNote: String { pictureQuality(label: label, range: video?.range ?? "") }
}

/// Movies or TV shows in the library, as a wall of posters under the page's title, with a filter and an order beside
/// it. A poster opens its title's page; under the pointer it shows Play.
struct LibraryView: View {
    /// What the grid, the filter, the sort and the search need from a movie or a show.
    private struct Item: Identifiable {
        let id, year, size: Int
        let title: String
        let picture: String?
        let added: Double
        let genres: [String]
        let page: TitleLink
        /// How far through, for a movie part way through, and whether it has been watched.
        let progress: Double?
        var isWatched = false
        let matches: Set<LibraryOrder.Filter>
    }

    let kind: LibraryKind

    @Environment(Store.self) private var store
    @Environment(\.openWindow) private var openWindow
    @State private var search = Preview.word("search") ?? ""
    @State private var deleting: Deletable?
    @State private var height: CGFloat = 600
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var order: LibraryOrder { .of(kind) }
    private var library: Library? { LibraryStore.shared.library }
    /// Whether this screen's app did not answer the last read.
    private var isMissing: Bool { library?.errors.contains(kind.source) ?? false }
    /// How many this screen's app has. Nil until it has answered once.
    private var count: Int? { kind == .movies ? library?.movies?.count : library?.shows?.count }
    /// The person's own videos that Jellyfin plays and Radarr doesn't know, under the movies, as the search leaves them.
    private var videos: [Library.Video] { kind == .movies ? (library?.videos ?? []).filter { $0.matches(query) } : [] }
    private var hasVideos: Bool { kind == .movies && !(library?.videos ?? []).isEmpty }

    private var all: [Item] {
        kind == .movies
            ? (library?.movies ?? []).map { movie in
                Item(id: movie.id, year: movie.year, size: movie.size, title: movie.title, picture: movie.picture,
                     added: movie.added ?? 0, genres: movie.genres, page: .movie(movie.id),
                     progress: movie.viewing.flatMap(resumePoint).flatMap { movie.runtime > 0 ? $0 / Double(movie.runtime * 60) : nil },
                     isWatched: movie.isWatched, matches: movie.filters)
            }
            : (library?.shows ?? []).map { show in
                Item(id: show.id, year: show.year, size: show.size, title: show.title, picture: show.picture, added: show.added ?? 0,
                     genres: show.genres, page: .show(show.id), progress: nil, matches: show.filters)
            }
    }

    private var genres: [String] { library?.genres(kind) ?? [] }

    private var query: String { search.trimmingCharacters(in: .whitespaces) }

    /// Whether the search finds it, by its title, its year or a genre. Everything does while there is none.
    private func isFound(_ item: Item) -> Bool {
        query.isEmpty || item.title.localizedStandardContains(query) || String(item.year).contains(query)
            || item.genres.contains { $0.localizedStandardContains(query) }
    }

    /// Only what the filter and the search leave on show, in the chosen order.
    private var items: [Item] {
        let filter = order.filter
        let shown = all.filter { $0.matches.contains(filter) && isFound($0) }
        return switch order.sort {
        case .added: shown.sorted { ($0.added, $0.id) > ($1.added, $1.id) }
        case .title: shown.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        case .year: shown.sorted { ($0.year, $0.added) > ($1.year, $1.added) }
        case .size: shown.sorted { ($0.size, $0.id) > ($1.size, $1.id) }
        }
    }

    var body: some View {
        let items = items, videos = videos
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                if (count ?? 0) > 0 || hasVideos {
                    HStack(alignment: .firstTextBaseline, spacing: 22) {
                        Text(kind.title).font(.system(size: 30, weight: .bold)).accessibilityAddTraits(.isHeader)
                        Spacer(minLength: 12)
                        QuietMenu(title: order.filter.name(kind)) { LibraryFilterPicker(kind: kind, genres: genres, order: order) }
                        QuietMenu(title: order.sort.rawValue) { LibrarySortPicker(order: order) }
                    }
                }
                if count != nil, let note = library?.lastListNote(kind.product) {
                    Outcome(note).foregroundStyle(.secondary)
                }
                PosterGrid {
                    ForEach(items) { item in
                        Button { store.pages.append(item.page) } label: {
                            PosterCard(picture: item.picture, symbol: kind.symbol, title: item.title,
                                       subtitle: item.year > 0 ? String(item.year) : "", progress: item.progress) {
                                if item.isWatched { WatchedTick() }
                            } actions: {
                                if canPlay(item) {
                                    HoverCircle(title: "Play", symbol: "play.fill", playable: playable(item)) { play(item, fromStart: false) }
                                }
                            }
                        }
                        .buttonStyle(Pressable())
                        .help(item.title)
                        .contextMenu { menu(item) }
                    }
                }
                if !videos.isEmpty { homeVideos(videos) }
            }
            .padding([.horizontal, .bottom], Look.page)
            .padding(.top, Look.page / 2)
            .frame(maxWidth: .infinity, minHeight: height, alignment: .topLeading)
            // Not while searching: nothing moves in answer to a key press.
            .animation(search.isEmpty && !reduceMotion ? Motion.layout : nil, value: items.map(\.id))
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
        .overlay { placeholder(isEmpty: items.isEmpty && videos.isEmpty) }
        .findable($search, prompt: kind == .movies ? "Search movies" : "Search TV shows") { if isUnknown { lookInDiscover() } }
        .deletes($deleting)
        .onChange(of: genres, initial: true) { order.drop(unless: genres) }
        // On show, then every minute while a window can be seen, and at once when something stops playing, for
        // where the person got to. Not on show again within half a minute: going between tabs reads nothing.
        .whileOnShow(id: [store.reloads, Player.shared.reported]) {
            var first = true
            while !Task.isCancelled {
                if first || Store.isOnShow {
                    await LibraryStore.shared.load(for: [store.reloads, Player.shared.reported], unlessReadIn: first ? 30 : 0)
                }
                first = false
                try? await Task.sleep(for: .seconds(60))
            }
        }
    }

    @ViewBuilder private func menu(_ item: Item) -> some View {
        switch item.page {
        case .movie(let id):
            if let movie = library?.movies?.first(where: { $0.id == id }) {
                if movie.canPlay {
                    Button("Play", systemImage: "play.fill") { play(item, fromStart: false) }
                    if movie.viewing.flatMap(resumePoint) != nil {
                        Button("Play from Beginning", systemImage: "arrow.counterclockwise") { play(item, fromStart: true) }
                    }
                    Divider()
                }
                WatchedItems(playable: .movie(movie.tmdbId), viewing: movie.viewing)
                DownloadItems(playable: .movie(movie.tmdbId, picture: movie.picture), title: movie.title,
                              subtitle: movie.year > 0 ? String(movie.year) : "", choices: movie.choices)
                Divider()
                Button("Delete…", systemImage: "trash", role: .destructive) { deleting = .movie(tmdb: movie.tmdbId) }
            }
        case .show(let id):
            if let show = library?.shows?.first(where: { $0.id == id }) {
                if show.owned > 0 { Button("Play", systemImage: "play.fill") { play(item, fromStart: false) } }
                Divider()
                Button("Delete…", systemImage: "trash", role: .destructive) { deleting = .show(tvdb: show.tvdbId) }
            }
        case .title, .request: EmptyView()     // The grids hold only the library's titles.
        }
    }

    /// Not a movie that has just downloaded, until Jellyfin has added it.
    private func canPlay(_ item: Item) -> Bool {
        guard case .movie(let id) = item.page else { return true }
        return library?.movies?.first { $0.id == id }?.canPlay ?? false
    }

    /// A movie from where the person got to; a show from its next episode.
    /// What an item's Play starts, for its spinner: a show's episode is looked up once pressed.
    private func playable(_ item: Item) -> Playable? {
        switch item.page {
        case .movie(let id): library?.movies?.first { $0.id == id }.map { .movie($0.tmdbId) }
        case .show(let id): library?.shows?.first { $0.id == id }.map { .show(picture: $0.picture) }
        case .title, .request: nil
        }
    }

    private func play(_ item: Item, fromStart: Bool) {
        switch item.page {
        case .movie(let id):
            guard let movie = library?.movies?.first(where: { $0.id == id }) else { return }
            Task { await Player.shared.play(.movie(movie.tmdbId, picture: movie.picture), fromStart: fromStart, opening: openWindow) }
        case .show(let id):
            guard let show = library?.shows?.first(where: { $0.id == id }) else { return }
            Task {
                do {
                    guard let episode = try await nextEpisode(of: show) else { return }
                    await Player.shared.play(.episode(episode.id, picture: show.picture), fromStart: fromStart, opening: openWindow)
                } catch {
                    store.alert = error.localizedDescription
                }
            }
        case .title, .request: break
        }
    }

    /// Whether the search is for something the library has under no filter, which Discover may know.
    private var isUnknown: Bool { !query.isEmpty && count != nil && !all.contains(where: isFound) && videos.isEmpty }

    // Home videos

    /// Under the movies, wide as they are: each plays at once, as it has no page of its own.
    private func homeVideos(_ videos: [Library.Video]) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Home Videos").font(.title2.weight(.semibold)).accessibilityAddTraits(.isHeader)
            // Columns as wide as a card, from the page's edge: wider ones would set each card in the middle of its own.
            let width = WideCard<EmptyView, EmptyView>.width
            LazyVGrid(columns: [GridItem(.adaptive(minimum: width, maximum: width), spacing: Look.gap, alignment: .top)],
                      alignment: .leading, spacing: Look.rowGap) {
                ForEach(videos) { video in
                    Button { play(video, fromStart: false) } label: {
                        WideCard(backdrop: video.picture, poster: nil, symbol: "video", title: video.title, note: video.note,
                                 progress: video.progress) {
                            if video.isWatched { WatchedTick() }
                        } actions: {
                            HoverCircle(title: "Play", symbol: "play.fill", playable: video.playable) { play(video, fromStart: false) }
                        }
                    }
                    .buttonStyle(Pressable())
                    .help(video.title)
                    .contextMenu {
                        Button("Play", systemImage: "play.fill") { play(video, fromStart: false) }
                        if video.resume != nil {
                            Button("Play from Beginning", systemImage: "arrow.counterclockwise") { play(video, fromStart: true) }
                        }
                        Divider()
                        WatchedItems(playable: video.playable, viewing: video.viewing)
                    }
                }
            }
        }
        .padding(.top, (count ?? 0) > 0 ? 12 : 0)
    }

    private func play(_ video: Library.Video, fromStart: Bool) {
        Task { await Player.shared.play(video.playable, fromStart: fromStart, opening: openWindow) }
    }

    private func lookInDiscover() {
        store.toDiscover = query
        store.section = .requests
    }

    /// Something deliberate whenever there are no posters to show.
    @ViewBuilder private func placeholder(isEmpty: Bool) -> some View {
        let failure = LibraryStore.shared.failure
        if count == nil, isMissing {
            ContentUnavailableView {
                Label("\(kind.product) Isn’t Answering", systemImage: "exclamationmark.triangle")
            } actions: {
                Button("Server Details…") { openWindow(id: "server") }
            }
        } else if count == nil {
            Placeholder(isLoading: failure == nil, failure: failure)
        } else if count == 0, !hasVideos {
            ContentUnavailableView {
                Label(kind == .movies ? "No Movies Yet" : "No TV Shows Yet", systemImage: kind.symbol)
            } description: {
                Text(kind == .movies ? "A movie appears here once it has downloaded."
                                     : "A show appears here once one of its episodes has downloaded.")
            } actions: {
                Button(kind == .movies ? "Request a Movie" : "Request a Show") { store.section = .requests }
            }
        } else if isUnknown {
            ContentUnavailableView {
                Label("Not in Your Library", systemImage: "magnifyingglass")
            } description: {
                Text("Press Return to look for “\(query)” in Discover.")
            } actions: {
                Button("Look in Discover", action: lookInDiscover)
            }
        } else if isEmpty, order.filter == .all {
            ContentUnavailableView.search(text: query)
        } else if isEmpty {
            ContentUnavailableView {
                Label(order.filter.nothing(kind, matching: query), systemImage: kind.symbol)
            } actions: {
                Button(kind == .movies ? "Show All Movies" : "Show All Shows") { order.filter = .all }
            }
        }
    }
}

nonisolated private struct LogoReply: Decodable { let logo: String? }

/// Each movie's name as a picture by TMDB number, once the server has answered (nil inside: it has none). Radarr keeps
/// no logos, so the helper asks Jellyfin for TMDB's.
@Observable final class MovieLogos {
    static let shared = MovieLogos()
    private(set) var found: [Int: String?] = [:]
    /// Asked for, whatever the answer, so a failed read shows the title instead of waiting for ever.
    private(set) var asked: Set<Int> = []

    /// One that came with a screen, so the page opens with it in place.
    func keep(_ logo: String?, for tmdb: Int) {
        if found[tmdb] == nil { found[tmdb] = .some(logo) }
        asked.insert(tmdb)
    }

    func load(_ tmdb: Int) async {
        guard found[tmdb] == nil else { return }
        if let read: LogoReply = try? await Helper.call("movieLogo", ["tmdb": tmdb], timeout: 8) { found[tmdb] = .some(read.logo) }
        asked.insert(tmdb)
    }
}

/// Where to resume, if the person stopped part way. Jellyfin keeps no point near either end.
func resumePoint(_ viewing: Viewing) -> Double? { viewing.position > 0 && !viewing.played ? viewing.position : nil }
