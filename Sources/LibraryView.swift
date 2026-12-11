import SwiftUI

/// The helper's `library` reply: what Radarr and Sonarr have files for. A list is empty when its app did not
/// answer, and `errors` names that app.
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
    }
    struct Show: Codable, Identifiable, Hashable {
        /// Episodes that have aired or are in the library. Season 0, the specials, only lists what is there.
        struct Season: Codable, Hashable, Identifiable {
            let number, owned, total, size: Int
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
    let errors: [String]
}

extension Library.Movie {
    /// "4K Dolby Vision", "4K HDR", "4K", or nothing.
    var qualityNote: String { pictureQuality(label: label, range: video?.range ?? "") }
}

/// Movies or TV shows in the library, as a wall of posters under the page's title, with a filter and an order beside
/// it. A poster opens its title's page; under the pointer it shows Play.
struct LibraryView: View {
    enum Kind {
        case movies, shows
        var title: String { self == .movies ? "Movies" : "TV Shows" }
        var symbol: String { self == .movies ? "film" : "tv" }
        var source: String { self == .movies ? "radarr" : "sonarr" }
        var product: String { self == .movies ? "Radarr" : "Sonarr" }
    }

    enum Sort: String, CaseIterable {
        case added = "Recently Added", title = "Title", year = "Year", size = "Size"
    }

    /// Which titles show. A show has no place kept for it, so the shows' filter is by genre alone.
    enum Filter: Hashable {
        case all, unwatched, inProgress, fourK, onThisMac, genre(String)

        func name(_ kind: Kind) -> String {
            switch self {
            case .all: kind == .movies ? "All Movies" : "All Shows"
            case .unwatched: "Unwatched"
            case .inProgress: "In Progress"
            case .fourK: "4K"
            case .onThisMac: "On This Mac"
            case .genre(let genre): genre
            }
        }

        /// The empty grid's title when nothing matches: "No Unwatched Movies", "Nothing on This Mac".
        func nothing(_ kind: Kind) -> String {
            let titles = kind == .movies ? "Movies" : "Shows"
            return switch self {
            case .all: "No \(titles)"
            case .unwatched: "No Unwatched \(titles)"
            case .inProgress: "No \(titles) in Progress"
            case .fourK: "No 4K \(titles)"
            case .onThisMac: "Nothing on This Mac"
            case .genre(let genre): "No \(genre) \(titles)"
            }
        }

        /// tests/screens.py: "filter:inProgress", or "filter:Drama" for a genre.
        static var preview: Filter {
            guard let word = Preview.word("filter") else { return .all }
            return [.unwatched, .inProgress, .fourK, .onThisMac].first { "\($0)" == word } ?? .genre(word)
        }
    }

    /// What the grid, the filter, the sort and the search need from a movie or a show.
    private struct Item: Identifiable {
        let id, year, size: Int
        let title: String
        let picture: String?
        let added: Double
        let genres: [String]
        let page: TitleLink
        /// How far through, for a movie part way through.
        let progress: Double?
        let matches: Set<Filter>
    }

    let kind: Kind

    @Environment(Store.self) private var store
    @Environment(\.openWindow) private var openWindow
    @State private var sort = Sort.allCases.first { "\($0)" == Preview.word("sort") } ?? .added
    @State private var filter = Filter.preview
    @State private var search = Preview.word("search") ?? ""
    @State private var deleting: Deletable?
    @State private var height: CGFloat = 600
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var library: Library? { LibraryStore.shared.library }
    /// Whether this screen's app did not answer the last read.
    private var isMissing: Bool { library?.errors.contains(kind.source) ?? false }
    /// How many this screen's app has. Nil until it has answered once.
    private var count: Int? { kind == .movies ? library?.movies?.count : library?.shows?.count }

    private var all: [Item] {
        kind == .movies
            ? (library?.movies ?? []).filter(Downloaded.shared.isShown).map { movie in
                let playable = Playable.movie(movie.tmdbId)
                let at = resumeAt(movie.viewing, playable)
                var matches: Set<Filter> = [.all]
                if movie.viewing?.played != true, at == nil { matches.insert(.unwatched) }
                if at != nil { matches.insert(.inProgress) }
                if movie.label == "4K" { matches.insert(.fourK) }
                if Downloaded.shared.state(of: playable) == .kept { matches.insert(.onThisMac) }
                matches.formUnion(movie.genres.map(Filter.genre))
                return Item(id: movie.id, year: movie.year, size: movie.size, title: movie.title, picture: movie.picture,
                            added: movie.added ?? 0, genres: movie.genres, page: .movie(movie.id),
                            progress: at.flatMap { movie.runtime > 0 ? $0 / Double(movie.runtime * 60) : nil },
                            matches: matches)
            }
            : (library?.shows ?? []).filter(Downloaded.shared.isShown).map { show in
                Item(id: show.id, year: show.year, size: show.size, title: show.title, picture: show.picture, added: show.added ?? 0,
                     genres: show.genres, page: .show(show.id), progress: nil, matches: Set([Filter.all] + show.genres.map(Filter.genre)))
            }
    }

    /// The genres in use, by name.
    private var genres: [String] { Set(all.flatMap(\.genres)).sorted { $0.localizedStandardCompare($1) == .orderedAscending } }

    /// Only what the filter and the search leave on show, in the chosen order.
    private var items: [Item] {
        let query = search.trimmingCharacters(in: .whitespaces)
        let shown = all.filter { item in
            item.matches.contains(filter) && (query.isEmpty || item.title.localizedStandardContains(query)
                || String(item.year).contains(query) || item.genres.contains { $0.localizedStandardContains(query) })
        }
        return switch sort {
        case .added: shown.sorted { ($0.added, $0.id) > ($1.added, $1.id) }
        case .title: shown.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        case .year: shown.sorted { ($0.year, $0.added) > ($1.year, $1.added) }
        case .size: shown.sorted { ($0.size, $0.id) > ($1.size, $1.id) }
        }
    }

    var body: some View {
        let items = items
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                OfflineNote().padding(.horizontal, -Look.page)
                if (count ?? 0) > 0 {
                    HStack(alignment: .firstTextBaseline, spacing: 22) {
                        Text(kind.title).font(.system(size: 30, weight: .bold)).accessibilityAddTraits(.isHeader)
                        Spacer(minLength: 12)
                        QuietMenu(title: filter.name(kind)) {
                            Picker(kind.title, selection: $filter) {
                                Text(Filter.all.name(kind)).tag(Filter.all)
                                if kind == .movies {
                                    ForEach([Filter.unwatched, .inProgress, .fourK, .onThisMac], id: \.self) { Text($0.name(kind)).tag($0) }
                                }
                            }
                            .pickerStyle(.inline)
                            Picker("Genre", selection: $filter) {
                                ForEach(genres, id: \.self) { Text($0).tag(Filter.genre($0)) }
                            }
                            .pickerStyle(.inline)
                        }
                        QuietMenu(title: sort.rawValue) {
                            Picker("Sort By", selection: $sort) {
                                ForEach(Sort.allCases, id: \.self) { Text($0.rawValue) }
                            }
                            .pickerStyle(.inline)
                        }
                    }
                }
                if isMissing, count != nil, let read = LibraryStore.shared.answered[kind.source] {
                    Label("\(kind.product) isn’t answering. This list is from \(read.formatted(date: .omitted, time: .shortened)).",
                          systemImage: "exclamationmark.triangle.fill")
                        .symbolRenderingMode(.multicolor)
                        .foregroundStyle(.secondary)
                }
                PosterGrid {
                    ForEach(items) { item in
                        Button { store.pages.append(item.page) } label: {
                            PosterCard(picture: item.picture, symbol: kind.symbol, title: item.title,
                                       subtitle: item.year > 0 ? String(item.year) : "", progress: item.progress) {
                                EmptyView()
                            } actions: {
                                HoverCircle(title: "Play", symbol: "play.fill", playable: playable(item)) { play(item, fromStart: false) }
                            }
                        }
                        .buttonStyle(Pressable())
                        .help(item.title)
                        .contextMenu { menu(item) }
                    }
                }
            }
            .padding([.horizontal, .bottom], Look.page)
            .padding(.top, Look.page / 2)
            .frame(maxWidth: .infinity, minHeight: height, alignment: .topLeading)
            // Not while searching: nothing moves in answer to a key press.
            .animation(search.isEmpty && !reduceMotion ? Motion.layout : nil, value: items.map(\.id))
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
        .overlay { placeholder(isEmpty: items.isEmpty) }
        .findable($search, prompt: kind == .movies ? "Search movies" : "Search TV shows")
        .deletes($deleting)
        // A genre no title has any more is no filter.
        .onChange(of: genres) { if case .genre(let genre) = filter, !genres.contains(genre) { filter = .all } }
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
                Button("Play", systemImage: "play.fill") { play(item, fromStart: false) }
                if movie.viewing.flatMap(resumePoint) != nil {
                    Button("Play from Beginning", systemImage: "arrow.counterclockwise") { play(item, fromStart: true) }
                }
                Divider()
                DownloadItems(playable: .movie(movie.tmdbId, picture: movie.picture), title: movie.title,
                              subtitle: movie.year > 0 ? String(movie.year) : "", choices: movie.choices)
                if Reach.shared.isOnline {
                    Divider()
                    Button("Delete…", systemImage: "trash", role: .destructive) { deleting = .movie(tmdb: movie.tmdbId) }
                }
            }
        case .show(let id):
            if let show = library?.shows?.first(where: { $0.id == id }) {
                if show.owned > 0 { Button("Play", systemImage: "play.fill") { play(item, fromStart: false) } }
                if Reach.shared.isOnline {
                    Divider()
                    Button("Delete…", systemImage: "trash", role: .destructive) { deleting = .show(tvdb: show.tvdbId) }
                }
            }
        case .request: EmptyView()     // The grids hold only the library's titles.
        }
    }

    /// A movie from where the person got to; a show from its next episode.
    /// What an item's Play starts, for its spinner: a show's episode is looked up once pressed.
    private func playable(_ item: Item) -> Playable? {
        switch item.page {
        case .movie(let id): library?.movies?.first { $0.id == id }.map { .movie($0.tmdbId) }
        case .show(let id): library?.shows?.first { $0.id == id }.map { .show(picture: $0.picture) }
        case .request: nil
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
        case .request: break
        }
    }

    /// Something deliberate whenever there are no posters to show.
    @ViewBuilder private func placeholder(isEmpty: Bool) -> some View {
        let failure = LibraryStore.shared.failure
        if !Reach.shared.isOnline, isEmpty, search.isEmpty, filter == .all {
            NothingDownloaded()
        } else if count == nil, isMissing {
            ContentUnavailableView {
                Label("\(kind.product) Isn’t Answering", systemImage: "exclamationmark.triangle")
            } actions: {
                Button("Server Details…") { openWindow(id: "server") }
            }
        } else if count == nil {
            Placeholder(isLoading: failure == nil, failure: failure)
        } else if count == 0 {
            ContentUnavailableView {
                Label(kind == .movies ? "No Movies Yet" : "No TV Shows Yet", systemImage: kind.symbol)
            } description: {
                Text(kind == .movies ? "A movie appears here once it has downloaded."
                                     : "A show appears here once one of its episodes has downloaded.")
            } actions: {
                Button(kind == .movies ? "Request a Movie" : "Request a Show") { store.section = .requests }
            }
        } else if isEmpty, !search.isEmpty {
            ContentUnavailableView.search(text: search)
        } else if isEmpty {
            ContentUnavailableView {
                Label(filter.nothing(kind), systemImage: kind.symbol)
            } actions: {
                Button(kind == .movies ? "Show All Movies" : "Show All Shows") { filter = .all }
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
