import SwiftUI

/// Home: the newest addition large at the top, then what the person is part way through, then the rest of what was
/// added lately. As the iPad's Home, for the remote.
struct HomeScreen: View {
    /// A movie, or a show's next episode, part way through or up next.
    enum Watching: Identifiable {
        case movie(Library.Movie), episode(Store.UpNext)
        var id: String {
            switch self {
            case .movie(let movie): "movie-\(movie.tmdbId)"
            case .episode(let next): "episode-\(next.id)"
            }
        }
        var last: Double {
            switch self {
            case .movie(let movie): movie.viewing?.last ?? 0
            case .episode(let next): next.last
            }
        }
    }

    enum Added: Identifiable, Hashable {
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
        var backdrop: String? {
            switch self {
            case .movie(let movie): movie.backdrop
            case .show(let show): show.backdrop
            }
        }
        /// Something on the server to play now: Home doesn't lead with a title whose Play can't be chosen.
        var canPlay: Bool {
            switch self {
            case .movie(let movie): movie.canPlay
            case .show(let show): show.owned > 0
            }
        }
    }

    @Environment(Store.self) private var store
    @State private var path = NavigationPath()
    /// Coming from the sidebar, the focus lands on the newest addition's Play, as Apple's TV app does.
    @FocusState private var isHeroFocused: Bool

    private var added: [Added] {
        ((store.library?.movies ?? []).map(Added.movie) + (store.library?.shows ?? []).map(Added.show)).sorted { $0.added > $1.added }
    }

    private var watching: [Watching] {
        let movies = (store.library?.movies ?? []).filter { resumePoint($0.viewing) != nil && !Watched.shared.hides($0) }
        let shows = store.upNext.filter { !Watched.shared.hides($0.show, played: $0.last) }
        return (movies.map(Watching.movie) + shows.map(Watching.episode)).sorted { $0.last > $1.last }
    }

    var body: some View {
        NavigationStack(path: $path) {
            ScrollView {
                VStack(alignment: .leading, spacing: 70) {
                    if let hero = added.first(where: { $0.backdrop != nil && $0.canPlay }) { Hero(item: hero, isPlayFocused: $isHeroFocused) }
                    if !watching.isEmpty { continueWatching }
                    recentlyAdded
                }
                .padding(.bottom, 80)
            }
            // A scroll view on the TV is as wide as what it holds: with nothing in it, what says why would have no room.
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .ignoresSafeArea(edges: [.top, .horizontal])
            .defaultFocus($isHeroFocused, true, priority: .userInitiated)
            .overlay {
                if let library = store.library {
                    // Nothing to show yet: said, rather than a screen that looks as if it broke.
                    if (library.movies ?? []).isEmpty, (library.shows ?? []).isEmpty {
                        let parts = ServerParts.shared, nothing = parts.nothingYet
                        let silent = parts.managers.filter { library.errors.contains($0.id) }.map(\.name)
                        if !silent.isEmpty {
                            ContentUnavailableView("Couldn’t Read Your Library", systemImage: "exclamationmark.triangle",
                                                   description: Text(silent.count == 1 ? "\(silent[0]) isn’t answering." : "Radarr and Sonarr aren’t answering."))
                        } else {
                            ContentUnavailableView(nothing.title, systemImage: nothing.symbol,
                                                   description: Text("\(nothing.find) It shows here once it has downloaded."))
                        }
                    }
                } else if let failure = store.libraryFailure {
                    ContentUnavailableView("Couldn’t Load Your Library", systemImage: "exclamationmark.triangle", description: Text(failure))
                } else {
                    ProgressView()
                }
            }
            .libraryDestinations()
        }
        .task { await opened() }
    }

    private var continueWatching: some View {
        Shelf(title: "Continue Watching") {
            ForEach(watching) { item in
                switch item {
                case .movie(let movie):
                    let at = resumePoint(movie.viewing) ?? 0, total = Double(movie.runtime * 60)
                    Button { play(.movie(movie.tmdbId, picture: movie.picture)) } label: {
                        WideCard(picture: movie.backdrop.map { "wide:" + $0 } ?? movie.picture, title: movie.title,
                                 subtitle: total > at ? timeLeft(total - at) : "", progress: total > 0 ? at / total : nil)
                    }
                    .buttonStyle(.borderless)
                    .contextMenu {
                        Button("Go to Movie", systemImage: "film") { path.append(movie) }
                        Button("Play from Beginning", systemImage: "arrow.counterclockwise") {
                            Task { await Player.shared.play(.movie(movie.tmdbId, picture: movie.picture), fromStart: true) }
                        }
                        WatchedItems(playable: .movie(movie.tmdbId), viewing: movie.viewing) { Watched.shared.leave(movie: movie.tmdbId) }
                    }
                case .episode(let next):
                    let episode = next.episode, total = Double(episode.runtime)
                    Button { play(.episode(episode.id, picture: next.show.picture)) } label: {
                        WideCard(picture: episode.still.map { "wide:" + $0 } ?? next.show.backdrop.map { "wide:" + $0 },
                                 title: next.show.title,
                                 subtitle: facts(["S\(episode.season) E\(episode.number)",
                                                  episode.position > 0 && total > episode.position ? timeLeft(total - episode.position) : episode.title]),
                                 progress: episode.position > 0 && total > 0 ? episode.position / total : nil)
                    }
                    .buttonStyle(.borderless)
                    .contextMenu {
                        Button("Go to Show", systemImage: "tv") { path.append(next.show) }
                        WatchedItems(playable: .episode(episode.id), viewing: Viewing(position: episode.position, played: episode.played),
                                     name: "S\(episode.season) E\(episode.number)") { Watched.shared.leave(show: next.show.tvdbId) }
                    }
                }
            }
        }
    }

    @ViewBuilder private var recentlyAdded: some View {
        let items = Array(added.prefix(20))
        if !items.isEmpty {
            Shelf(title: "Recently Added") {
                ForEach(items) { item in
                    switch item {
                    case .movie(let movie):
                        NavigationLink(value: movie) {
                            PosterCard(picture: movie.picture, title: movie.title, subtitle: movie.year > 0 ? String(movie.year) : "")
                        }
                        .buttonStyle(.borderless)
                    case .show(let show):
                        NavigationLink(value: show) {
                            PosterCard(picture: show.picture, title: show.title, subtitle: seasonCount(show), symbol: "tv")
                        }
                        .buttonStyle(.borderless)
                    }
                }
            }
        }
    }

    private func play(_ playable: Playable) {
        Task { await Player.shared.play(playable, fromStart: false) }
    }

    /// A preview's "open:movie" or "open:show" opens the first of those, and "play:movie" or "play:episode" plays the
    /// first part way through, else the first.
    private func opened() async {
        guard Preview.isOn, path.isEmpty else { return }
        while store.library == nil { try? await Task.sleep(for: .milliseconds(200)) }
        switch Preview.word("open") {
        case "movie": if let movie = store.library?.movies?.first { path.append(movie) }
        case "show": if let show = store.library?.shows?.first(where: { $0.owned > 0 }) { path.append(show) }
        default: break
        }
        switch Preview.word("play") {
        case "movie":
            if let movie = store.library?.movies?.first(where: { resumePoint($0.viewing) != nil }) ?? store.library?.movies?.first {
                play(.movie(movie.tmdbId, picture: movie.picture))
            }
        case "episode":
            try? await Task.sleep(for: .seconds(2))     // Up Next comes once the episodes are read.
            if let next = store.upNext.first { play(.episode(next.episode.id, picture: next.show.picture)) }
        default: break
        }
    }
}

/// The newest addition, from edge to edge: its logo or name, what it is, and Play and Details.
private struct Hero: View {
    let item: HomeScreen.Added
    var isPlayFocused: FocusState<Bool>.Binding
    @Environment(Store.self) private var store

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            Backdrop(backdrop: item.backdrop)
            VStack(alignment: .leading, spacing: 18) {
                Text("New in Your Library").font(.callout.weight(.semibold)).foregroundStyle(.secondary)
                TitleMark(logo: logo, title: title)
                Text(line).font(.callout).foregroundStyle(.secondary)
                Text(overview).font(.callout).lineLimit(3).frame(maxWidth: 900, alignment: .leading)
                HStack(spacing: 30) {
                    switch item {
                    case .movie(let movie):
                        Button { Task { await Player.shared.play(.movie(movie.tmdbId, picture: movie.picture), fromStart: false) } } label: {
                            Label(resumePoint(movie.viewing) == nil ? "Play" : "Resume", systemImage: "play.fill")
                        }
                        .disabled(!movie.canPlay)
                        .focused(isPlayFocused)
                        NavigationLink("Details", value: movie)
                    case .show(let show):
                        Button { playNext(of: show, store: store) } label: { Label("Play", systemImage: "play.fill") }
                            .disabled(show.owned == 0)
                            .focused(isPlayFocused)
                        NavigationLink("Details", value: show)
                    }
                }
                .padding(.top, 12)
            }
            .padding(.horizontal, TVLook.margin)
            .padding(.bottom, 60)
        }
        .frame(height: 860)
        .focusSection()
        .task(id: item.id) {
            if case .movie(let movie) = item { await store.loadLogo(movie.tmdbId) }
        }
    }

    private var title: String {
        switch item {
        case .movie(let movie): movie.title
        case .show(let show): show.title
        }
    }

    private var logo: String? {
        switch item {
        case .movie(let movie): store.movieLogos[movie.tmdbId] ?? nil
        case .show(let show): show.logo
        }
    }

    private var line: String {
        switch item {
        case .movie(let movie):
            facts([movie.year > 0 ? String(movie.year) : "", movie.genres.first ?? "", runtime(movie.runtime), movie.qualityNote])
        case .show(let show):
            facts([show.year > 0 ? String(show.year) : "", show.genres.first ?? "", seasonCount(show)])
        }
    }

    private var overview: String {
        switch item {
        case .movie(let movie): movie.overview
        case .show(let show): show.overview
        }
    }
}

/// A show's episode up next, or its first when it hasn't been started.
func playNext(of show: Library.Show, store: Store) {
    Task {
        if let next = store.upNext.first(where: { $0.show.tvdbId == show.tvdbId }) {
            return await Player.shared.play(.episode(next.episode.id, picture: show.picture), fromStart: false)
        }
        if store.episodes[show.tvdbId] == nil { await store.loadEpisodes(show) }
        guard let list = store.episodes[show.tvdbId], let episode = list.episodes.first(where: { $0.id == list.next }) ?? list.episodes.first
        else { return }
        await Player.shared.play(.episode(episode.id, picture: show.picture), fromStart: false)
    }
}
