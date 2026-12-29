import SwiftUI

/// What's going on: the newest additions as a picture filling the top of the window, then what needs attention, what
/// is part way through, what is downloading, what just arrived and the person's own videos. The window opens on it.
/// With no movie or show yet, it says so where the picture would be, and how to get one, rather than show nothing.
struct HomeView: View {
    /// A show's episode up next, for a show that has been started.
    private struct UpNext: Identifiable {
        let show: Library.Show
        let episode: Episodes.Episode
        /// When any of its episodes was last played, or 0 from a helper older than Dec 23.
        let last: Double
        var id: String { episode.id }
    }

    /// A title part way through: a movie, or a show's next episode.
    private enum Watching: Identifiable {
        case movie(Library.Movie), episode(UpNext)
        var id: String {
            switch self {
            case .movie(let movie): "movie-\(movie.id)"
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

    /// A movie or a show, newest first.
    private enum Added: Identifiable {
        case movie(Library.Movie), show(Library.Show)
        var id: String {
            switch self {
            case .movie(let movie): "movie-\(movie.id)"
            case .show(let show): "show-\(show.id)"
            }
        }
        var title: String {
            switch self {
            case .movie(let movie): movie.title
            case .show(let show): show.title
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
    }

    @Environment(Store.self) private var store
    @Environment(\.openWindow) private var openWindow
    @State private var shelf = BookShelf.shared
    @State private var upNext: [UpNext] = []
    @State private var upNextRead: (reason: [Int], at: Date)?
    @State private var logos = MovieLogos.shared
    /// The window's height, which the picture at the top takes most of.
    @State private var height: CGFloat = 800
    /// Which of the newest additions the picture shows.
    @State private var featured = 0
    @State private var heroIsHovered = false
    /// The ones whose pictures and logos have been read.
    @State private var heroesRead: [String] = []
    @State private var position = ScrollPosition(edge: .top)
    @State private var query = Preview.word("search") ?? Preview.word("typed") ?? ""
    /// What Discover found for the search, once Return was pressed.
    @State private var found: SearchResults?
    /// The words being looked for in Discover. Another search, or other words typed, drops this one.
    @State private var finding: String?
    @State private var findFailure: String?

    private var library: Library? { LibraryStore.shared.library }
    private var failure: String? { LibraryStore.shared.failure }

    var body: some View {
        Group {
            if query.isEmpty {
                home
            } else {
                HomeSearch(query: query, found: found, isFinding: finding != nil, failure: findFailure)
            }
        }
        .findable($query, prompt: "Find \(ServerParts.shared.findable)") { Task { await find() } }
        .onChange(of: query) { (found, finding, findFailure) = (nil, nil, nil) }
        // Its results have no picture; Home comes back at its top, and says so itself.
        .onChange(of: query.isEmpty) { if !query.isEmpty { store.heroesUnderToolbar.remove(.home) } }
        .whileOnShow(id: [store.reloads, Player.shared.reported]) { await load() }
        .task {
            // tests/screens.py: "search:dune" starts with that typed and Return pressed, "typed:dune" with it only typed.
            if Preview.word("search")?.isEmpty == false { await find() }
        }
    }

    private var home: some View {
        let watching = watching, listening = listening, going = coming, heroes = heroes, videos = library?.videos ?? []
        // Nothing at all to show: what says why sits in the middle of the window, rather than at its top.
        let isBare = added.isEmpty && videos.isEmpty && !needsAttention && watching.isEmpty && listening.isEmpty && going.isEmpty
        return ScrollView {
            VStack(alignment: .leading, spacing: Look.section) {
                if !heroes.isEmpty {
                    hero(heroes[featured % heroes.count])
                        .overlay(alignment: .bottomTrailing) { HeroDots(names: heroes.map(\.title), index: $featured, bottom: 48) }
                        .onHover { heroIsHovered = $0 }
                        .turns($featured, among: heroes.count, isHeld: heroIsHovered || heroesRead != heroes.map(\.id))
                }
                attention
                if !isBare, hasNoTitles { noTitles(isComing: !going.isEmpty).frame(maxWidth: .infinity).padding(.vertical, 24) }
                if !watching.isEmpty { continueWatching(watching) }
                // Side by side when there is room for both.
                if !listening.isEmpty, !going.isEmpty {
                    ViewThatFits(in: .horizontal) {
                        HStack(alignment: .top, spacing: 0) {
                            continueListening(listening).frame(width: Look.poster * 2 + Look.gap + Look.page * 2)
                            downloading(going).frame(minWidth: 420, idealWidth: 420, maxWidth: .infinity)
                        }
                        VStack(alignment: .leading, spacing: Look.section) {
                            continueListening(listening)
                            downloading(going)
                        }
                    }
                } else {
                    if !listening.isEmpty { continueListening(listening) }
                    if !going.isEmpty { downloading(going) }
                }
                recentlyAdded
                if !videos.isEmpty { homeVideos(videos) }
            }
            .padding(.top, heroes.isEmpty ? Look.page / 2 : 0)
            .padding(.bottom, Look.page)
            .frame(maxWidth: .infinity, alignment: .topLeading)
        }
        .scrollPosition($position)
        .scrollIndicators(.never)     // As Discover: no stripe over the picture where scroll bars always show.
        // The picture runs under the toolbar, with the tabs on it.
        .ignoresSafeArea(.container, edges: heroes.isEmpty ? [] : .top)
        .pictureUnderToolbar(!heroes.isEmpty, until: heroHeight - 120, on: .home)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
        .overlay { placeholder(isBare: isBare) }
        .whileOnShow(id: heroes.map(\.id)) { await read(heroes) }
        .task {
            // tests/screens.py: "scroll:end" shows the last rows.
            guard Preview.word("scroll") == "end" else { return }
            try? await Task.sleep(for: .seconds(4))
            position.scrollTo(edge: .bottom)
        }
    }

    /// What Home says with nothing else to show: that it is reading, why it can't, or that there is nothing yet.
    @ViewBuilder private func placeholder(isBare: Bool) -> some View {
        if library == nil, store.list == nil {
            if store.server != .answering {
                ContentUnavailableView(store.server.title, systemImage: "exclamationmark.triangle",
                                       description: ServerState.detail(store.downloadsError).map(Text.init))
            } else {
                Placeholder(isLoading: failure == nil, failure: failure)
            }
        } else if isBare {
            noTitles(isComing: false)
        }
    }

    /// The library read with no movie or show in it, or not read though the downloads were. On a server for books
    /// alone, the books read with none in them.
    private var hasNoTitles: Bool {
        guard ServerParts.shared.offersVideo else { return shelf.books?.isEmpty == true }
        guard let library else { return failure != nil }
        return (library.movies ?? []).isEmpty && (library.shows ?? []).isEmpty
    }

    /// None of what the server is for to show: why, and the way to some. `isComing` while something is on its way.
    @ViewBuilder private func noTitles(isComing: Bool) -> some View {
        let parts = ServerParts.shared, nothing = parts.nothingYet
        let silent = parts.managers.filter { library?.errors.contains($0.id) == true }.map(\.name)
        if parts.offersVideo ? library == nil : shelf.books == nil {
            Placeholder(isLoading: parts.offersVideo ? failure == nil : shelf.failure == nil,
                        failure: parts.offersVideo ? failure : shelf.failure)
        } else if !parts.offersVideo, shelf.books?.isEmpty == false {
            // Books, and none of them started or on its way.
            ContentUnavailableView {
                Label("Nothing Started Yet", systemImage: "books.vertical")
            } description: {
                Text("The books you read or listen to show here.")
            } actions: {
                Button("Go to Books") { store.section = .books }
            }
        } else if !silent.isEmpty {
            ContentUnavailableView {
                Label("Couldn’t Read Your Library", systemImage: "exclamationmark.triangle")
            } description: {
                Text(silent.count == 1 ? "\(silent[0]) isn’t answering." : "Radarr and Sonarr aren’t answering.")
            } actions: {
                Button("Server Details…") { openWindow(id: "server") }
            }
        } else {
            ContentUnavailableView {
                Label(nothing.title, systemImage: nothing.symbol)
            } description: {
                Text(isComing ? "What’s downloading shows here once it’s done."
                              : "\(nothing.find) It shows here once it has downloaded.")
            } actions: {
                Button("Go to \(nothing.place)") { store.section = parts.offersVideo ? .requests : .books }
            }
        }
    }

    // MARK: Reading

    /// Everything Home shows that the window doesn't already keep. Each part shows as soon as it arrives.
    private func load() async {
        async let readLibrary: Void = loadLibrary()
        async let readBooks: Void = shelf.load(for: [store.reloads], unlessReadIn: 30)
        _ = await (readLibrary, readBooks)
    }

    /// Not again within half a minute of the last time Home came on show, unless the person refreshed or something
    /// stopped playing: going between tabs reads nothing.
    private func loadLibrary() async {
        let reason = [store.reloads, Player.shared.reported]
        await LibraryStore.shared.load(for: reason, unlessReadIn: 30)
        if let upNextRead, upNextRead.reason == reason, -upNextRead.at.timeIntervalSinceNow < 30 { return }
        if let library { await loadUpNext(library) }
        if !Task.isCancelled { upNextRead = (reason, .now) }
    }

    /// Each started show's next episode. Jellyfin keeps the place per episode, so each show with episodes is asked:
    /// three at a time, as each call is its own ssh connection.
    private func loadUpNext(_ library: Library) async {
        let shows = (library.shows ?? []).filter { $0.owned > 0 }.prefix(40)
        var found: [Int: Episodes] = [:]
        for batch in stride(from: 0, to: shows.count, by: 3).map({ Array(shows.dropFirst($0).prefix(3)) }) {
            await withTaskGroup(of: (Int, Episodes?).self) { group in
                for show in batch {
                    group.addTask {
                        let episodes: Episodes? = try? await Helper.call("episodes", ["tvdb": show.tvdbId], timeout: 40)
                        return (show.tvdbId, episodes)
                    }
                }
                for await (tvdb, episodes) in group { found[tvdb] = episodes }
            }
        }
        guard !Task.isCancelled else { return }     // Cut short by the next read, which fills the row whole.
        let before = upNext
        upNext = shows.compactMap { show in
            guard let list = found[show.tvdbId] else { return before.first { $0.show.id == show.id } }     // Not read: as it was.
            guard list.left != true, let next = list.episodes.first(where: { $0.id == list.next }),
                  list.episodes.contains(where: { $0.played || $0.position > 0 }), !next.played else { return nil }
            return UpNext(show: show, episode: next, last: list.last ?? 0)
        }
    }

    // MARK: The picture at the top

    private var added: [Added] {
        ((library?.movies ?? []).map(Added.movie) + (library?.shows ?? []).map(Added.show)).sorted { $0.added > $1.added }
    }

    /// The five newest with a backdrop, shown one after another.
    private var heroes: [Added] { Array(added.filter { $0.backdrop != nil }.prefix(5)) }

    /// Their pictures and logos, before the picture turns to the next, so each arrives whole.
    private func read(_ heroes: [Added]) async {
        for item in heroes {
            switch item {
            case .movie(let movie): await logos.load(movie.tmdbId)
            case .show(let show): if let logo = show.logo { await Pictures.shared.load(logo) }
            }
            if let backdrop = item.backdrop { await Pictures.shared.load("wide:" + backdrop) }
        }
        if !Task.isCancelled { heroesRead = heroes.map(\.id) }
        // Then each at its largest, so it is sharp a moment after the picture turns to it.
        for backdrop in heroes.compactMap(\.backdrop) { await Pictures.shared.prefetch("largest:" + backdrop) }
    }

    /// Most of the window, leaving room for the top of the first row.
    private var heroHeight: CGFloat { max(height - 266, 410) }

    /// The newest addition on the hero, with what it is and Play.
    private func hero(_ item: Added) -> some View {
        Hero(backdrop: item.backdrop, height: heroHeight) {
            Text("New in Your Library")
                .font(.system(size: 12, weight: .semibold))
                .textCase(.uppercase)
                .tracking(1.2)
                .foregroundStyle(.white.opacity(0.7))
                .readableOnPicture()
            heroMark(item).padding(.top, 12)
            Text(facts(item)).font(.system(size: 15)).foregroundStyle(.white.opacity(0.75)).monospacedDigit().readableOnPicture().padding(.top, 14)
            let overview = firstSentence(summary(item))
            if !overview.isEmpty {
                Text(overview).font(.system(size: 15)).foregroundStyle(.white.opacity(0.92))
                    .lineLimit(3)
                    .readableOnPicture()
                    .frame(maxWidth: 480, alignment: .leading)
                    .padding(.top, 12)
            }
            heroButtons(item).padding(.top, 26)
            if case .movie(let movie) = item, !movie.canPlay { ReadySoon() }
        }
        .id(item.id)
        .transition(.opacity)
        .accessibilityElement(children: .contain)
    }

    /// The title's logo, or its name until it is known that there is none.
    @ViewBuilder private func heroMark(_ item: Added) -> some View {
        switch item {
        case .movie(let movie):
            HeroMark(logo: logos.found[movie.tmdbId] ?? nil, asking: !logos.asked.contains(movie.tmdbId), title: movie.title)
        case .show(let show):
            HeroMark(logo: show.logo, asking: false, title: show.title)
        }
    }

    /// "2025 · Horror · 2 hr 18 min · 4K Dolby Vision", or "2019 · Drama · 3 seasons".
    private func facts(_ item: Added) -> String {
        let parts: [String] = switch item {
        case .movie(let movie): [movie.year > 0 ? String(movie.year) : "", movie.genres.first ?? "", runtime(movie.runtime), movie.qualityNote]
        case .show(let show):
            [show.year > 0 ? String(show.year) : "", show.genres.first ?? "",
             show.seasons.count(where: { $0.number > 0 }).formatted() + (show.seasons.count(where: { $0.number > 0 }) == 1 ? " season" : " seasons")]
        }
        return parts.filter { !$0.isEmpty && $0 != "0 seasons" }.joined(separator: " · ")
    }

    private func summary(_ item: Added) -> String {
        switch item {
        case .movie(let movie): movie.overview
        case .show(let show): show.overview
        }
    }

    /// Play (Resume part way through) and Details. A show with nothing to play leads with Details.
    @ViewBuilder private func heroButtons(_ item: Added) -> some View {
        HStack(spacing: 12) {
            switch item {
            case .movie(let movie):
                if movie.canPlay {
                    Button { play(.movie(movie.tmdbId, picture: movie.picture), fromStart: false) } label: {
                        Label(movie.viewing.flatMap(resumePoint) == nil ? "Play" : "Resume", systemImage: "play.fill")
                            .waitsToPlay(.movie(movie.tmdbId))
                    }
                    .buttonStyle(PrimaryButton())
                    .disabled(Player.shared.isBusy(besides: .movie(movie.tmdbId)))
                } else {
                    GettingReady()
                }
                Button("Details") { store.pages.append(TitleLink.movie(movie.id)) }.buttonStyle(GlassButton())
            case .show(let show):
                if show.owned > 0 {
                    Button { playShow(show) } label: { Label("Play", systemImage: "play.fill").waitsToPlay(.show(picture: show.picture)) }
                        .buttonStyle(PrimaryButton()).disabled(Player.shared.isBusy(besides: .show(picture: show.picture)))
                    Button("Details") { store.pages.append(TitleLink.show(show.id)) }.buttonStyle(GlassButton())
                } else {
                    Button("Details") { store.pages.append(TitleLink.show(show.id)) }.buttonStyle(PrimaryButton())
                }
            }
        }
    }

    /// The episode up next, or the first one when the show hasn't been started.
    private func playShow(_ show: Library.Show) {
        if let next = upNext.first(where: { $0.show.id == show.id }) {
            return play(.episode(next.episode.id, picture: show.picture), fromStart: false)
        }
        Task {
            do {
                if let episode = try await nextEpisode(of: show) { play(.episode(episode.id, picture: show.picture), fromStart: false) }
            } catch {
                store.alert = error.localizedDescription
            }
        }
    }

    // MARK: Needs attention

    /// The server not answering, or what needs attention on it, each leading to where it gets sorted out. With nothing
    /// else to show, the placeholder says the first instead.
    @ViewBuilder private var attention: some View {
        let problems = store.problems, isSilent = self.isSilent
        if needsAttention {
            VStack(alignment: .leading, spacing: 14) {
                SectionHeader("Needs Attention")
                VStack(spacing: 0) {
                    if isSilent {
                        let heard = store.updated.map { "Last answered at " + $0.formatted(date: .omitted, time: .shortened) }
                        attentionRow(symbol: "exclamationmark.triangle.fill", title: store.server.title,
                                     detail: ServerState.detail(store.downloadsError) ?? heard ?? "", action: nil)
                    }
                    ForEach(problems) { problem in
                        if problem.id != problems.first?.id || isSilent { Divider().padding(.leading, 32) }
                        attentionRow(symbol: problem.symbol, title: "\(problem.name) · \(problem.state)", detail: problem.detail) {
                            switch problem.place {
                            case .downloads:
                                // The title no copy was found for, or the download's details.
                                if let title = problem.title { return store.pages.append(TitleLink.title(title)) }
                                store.section = .downloads
                                store.toShow = problem.id
                            case .server:
                                store.serverFocus = problem.id
                                openWindow(id: "server")
                            }
                        }
                    }
                }
            }
            .padding(.horizontal, Look.page)
        }
    }

    /// The server not answering, with something read from it before. Docker stopped is one of the problems.
    private var isSilent: Bool { store.server == .notAnswering && (library != nil || store.list != nil) }

    private var needsAttention: Bool { isSilent || !store.problems.isEmpty }

    /// The whole row opens where it gets sorted out.
    private func attentionRow(symbol: String, title: String, detail: String, action: (() -> Void)?) -> some View {
        Button { action?() } label: {
            HStack(spacing: 12) {
                Image(systemName: symbol).foregroundStyle(.orange).frame(width: 20)
                Text(title).fontWeight(.semibold).lineLimit(1).layoutPriority(1)
                Text(detail).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 12)
                if action != nil { Image(systemName: "chevron.right").font(.system(size: 11, weight: .semibold)).foregroundStyle(.tertiary) }
            }
            .font(.system(size: 13))
            .frame(height: 40)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .disabled(action == nil)
        .help(detail)
    }

    // MARK: Continue

    /// Movies and shows together, the last played first.
    private var watching: [Watching] {
        let movies = (library?.movies ?? []).filter { $0.viewing.flatMap(resumePoint) != nil && !Watched.shared.hides($0) }
        let shows = upNext.filter { !Watched.shared.hides($0.show, played: $0.last) }
        return (movies.map(Watching.movie) + shows.map(Watching.episode)).sorted { $0.last > $1.last }
    }

    private func continueWatching(_ items: [Watching]) -> some View {
        Shelf(title: "Continue Watching") {
            ForEach(items) { item in
                switch item {
                case .movie(let movie):
                    let at = movie.viewing.flatMap(resumePoint) ?? 0, total = Double(movie.runtime * 60)
                    WatchCard(wide: movie.backdrop.map { "wide:" + $0 }, poster: movie.picture, symbol: "film", title: movie.title,
                              note: total > at ? timeLeft(total - at) : "", progress: total > 0 ? at / total : nil,
                              playable: .movie(movie.tmdbId)) {
                        play(.movie(movie.tmdbId, picture: movie.picture), fromStart: false)
                    }
                    .contextMenu {
                        Button("Play from Beginning", systemImage: "arrow.counterclockwise") {
                            play(.movie(movie.tmdbId, picture: movie.picture), fromStart: true)
                        }
                        Button("Go to Movie", systemImage: "film") { store.pages.append(TitleLink.movie(movie.id)) }
                        Divider()
                        WatchedItems(playable: .movie(movie.tmdbId), viewing: movie.viewing) { Watched.shared.leave(movie: movie.tmdbId) }
                    }
                case .episode(let next):
                    let episode = next.episode
                    WatchCard(wide: episode.still ?? next.show.backdrop.map { "wide:" + $0 }, poster: next.show.picture,
                              symbol: "tv", title: next.show.title,
                              note: "S\(episode.season) E\(episode.number)"
                                  + (episode.position > 0 && episode.runtime > 0 ? " · " + timeLeft(Double(episode.runtime) - episode.position) : ""),
                              progress: episode.position > 0 && episode.runtime > 0 ? episode.position / Double(episode.runtime) : nil,
                              playable: .episode(episode.id)) {
                        play(.episode(episode.id, picture: next.show.picture), fromStart: false)
                    }
                    .contextMenu {
                        Button("Play from Beginning", systemImage: "arrow.counterclockwise") {
                            play(.episode(episode.id, picture: next.show.picture), fromStart: true)
                        }
                        Button("Go to Show", systemImage: "tv") { store.pages.append(TitleLink.show(next.show.id)) }
                        Divider()
                        WatchedItems(playable: .episode(episode.id), viewing: Viewing(position: episode.position, played: episode.played),
                                     name: "S\(episode.season) E\(episode.number)") { Watched.shared.leave(show: next.show.tvdbId) }
                    }
                }
            }
        }
    }

    private var listening: [BookLibrary.Book] {
        (shelf.books ?? []).filter { $0.audiobook?.resumeAt != nil && ($0.audiobook?.heard ?? 1) > 0 }
            .sorted { ($0.audiobook?.heard ?? 0) > ($1.audiobook?.heard ?? 0) }
    }

    private func continueListening(_ books: [BookLibrary.Book]) -> some View {
        Shelf(title: "Continue Listening") {
            ForEach(books) { book in
                if let audiobook = book.audiobook {
                    let listen = { play(.book(audiobook.item, picture: book.picture), fromStart: false) }
                    Button(action: listen) {
                        PosterCard(picture: book.picture, symbol: "headphones", title: book.title, subtitle: book.author,
                                   note: audiobook.left) {
                            EmptyView()
                        } actions: {
                            HoverCircle(title: "Listen", symbol: "play.fill", playable: .book(audiobook.item), action: listen)
                        }
                    }
                    .buttonStyle(Pressable())
                    .help([book.title, book.author].filter { !$0.isEmpty }.joined(separator: "\n"))
                    .contextMenu {
                        Button("Go to Book", systemImage: "book.closed") { store.pages.append(BookLink(id: book.id)) }
                    }
                }
            }
        }
    }

    // MARK: Downloading

    private enum Coming: Identifiable {
        case server(Download), finding(Finding), here(Downloaded.Waiting)
        var id: String {
            switch self {
            case .server(let download): "server:" + download.hash
            case .finding(let finding): "finding:" + finding.id
            case .here(let wanted): wanted.card
            }
        }
    }

    /// What is on its way, what is moving first: the copy coming to this Mac, the title the selector is busy finding a
    /// copy of, what is downloading to the server, then the titles waiting their turn or for a copy to turn up.
    private var coming: [Coming] {
        let going = (store.list?.downloads ?? []).filter(\.isUnfinished)
            .sorted { ($0.group == .active ? 0 : 1, $0.queuePosition) < ($1.group == .active ? 0 : 1, $1.queuePosition) }
        let looking = store.list?.looking ?? []
        return Downloaded.shared.waiting.prefix(1).map(Coming.here) + looking.filter(\.isWorking).map(Coming.finding)
            + going.map(Coming.server) + looking.filter { !$0.isWorking }.map(Coming.finding)
    }

    private func downloading(_ list: [Coming]) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline) {
                SectionHeader("Downloading Now")
                Spacer()
                Button(list.count > 4 ? "See All \(list.count)" : "See All") { store.section = .downloads }.buttonStyle(QuietLink())
            }
            VStack(spacing: 12) {
                ForEach(list.prefix(4)) { item in
                    Button { store.section = .downloads } label: {
                        switch item {
                        case .server(let download): DownloadRow(download: download, picture: store.pictures[download.hash])
                        case .finding(let finding): FindingRow(finding: finding)
                        case .here(let wanted): CopyRow(wanted: wanted)
                        }
                    }
                    .buttonStyle(.plain)
                    .help({ if case .server(let download) = item { download.name } else { "" } }())
                }
            }
        }
        .padding(.horizontal, Look.page)
    }

    // MARK: Recently added

    @ViewBuilder private var recentlyAdded: some View {
        let items = added.prefix(20)
        if !items.isEmpty {
            Shelf(title: "Recently Added") {
                ForEach(Array(items)) { item in
                    switch item {
                    case .movie(let movie):
                        Button { store.pages.append(TitleLink.movie(movie.id)) } label: {
                            PosterCard(picture: movie.picture, symbol: "film", title: movie.title,
                                       subtitle: movie.year > 0 ? String(movie.year) : "") {
                                if movie.isWatched { WatchedTick() }
                            }
                        }
                        .buttonStyle(Pressable())
                        .help(movie.title)
                    case .show(let show):
                        Button { store.pages.append(TitleLink.show(show.id)) } label: {
                            PosterCard(picture: show.picture, symbol: "tv", title: show.title, subtitle: show.year > 0 ? String(show.year) : "")
                        }
                        .buttonStyle(Pressable())
                        .help(show.title)
                    }
                }
            }
        }
    }

    // MARK: Home videos

    /// The person's own videos that Jellyfin plays and Radarr doesn't know, newest first, wide as they are on Movies:
    /// each plays at once, as it has no page of its own.
    private func homeVideos(_ videos: [Library.Video]) -> some View {
        Shelf(title: "Home Videos") {
            ForEach(videos.prefix(20)) { video in
                let start = { play(video.playable, fromStart: false) }
                Button(action: start) {
                    WideCard(backdrop: video.picture, poster: nil, symbol: "video", title: video.title, note: video.note,
                             progress: video.progress) {
                        if video.isWatched { WatchedTick() }
                    } actions: {
                        HoverCircle(title: "Play", symbol: "play.fill", playable: video.playable, action: start)
                    }
                }
                .buttonStyle(Pressable())
                .help(video.title)
                .contextMenu {
                    Button("Play", systemImage: "play.fill", action: start)
                    if video.resume != nil {
                        Button("Play from Beginning", systemImage: "arrow.counterclockwise") { play(video.playable, fromStart: true) }
                    }
                    Divider()
                    WatchedItems(playable: video.playable, viewing: video.viewing)
                }
            }
        }
    }

    // MARK: Helpers

    /// What Discover has for the search, below what the library has.
    private func find() async {
        let wanted = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !wanted.isEmpty, ServerParts.shared.offersVideo else { return }     // Discover finds movies and shows.
        (finding, findFailure) = (wanted, nil)
        do {
            let results: SearchResults = try await Helper.call("search", ["query": wanted])
            if finding == wanted { (found, finding) = (results, nil) }
        } catch {
            if finding == wanted { (finding, findFailure) = (nil, error.localizedDescription) }
        }
    }

    private func play(_ playable: Playable, fromStart: Bool) {
        Task { await Player.shared.play(playable, fromStart: fromStart, opening: openWindow) }
    }

}

/// Home's search: the movies, shows and books in the library whose title has every word typed, as the person types;
/// then, once they press Return, what Discover finds that the library doesn't have. A poster opens its page.
private struct HomeSearch: View {
    let query: String
    let found: SearchResults?
    let isFinding: Bool
    let failure: String?
    @Environment(Store.self) private var store

    private struct Owned: Identifiable {
        let id, title, subtitle, symbol: String
        let picture: String?
        let added: Double
        /// "movie-438631", and "tv-the war of the worlds" for a show Sonarr has no TMDB number for: how Discover
        /// would list it.
        var discover: [String] = []
        let open: () -> Void
    }

    private var owned: [Owned] {
        let words = BookMatch.words(query).split(separator: " ")
        let matches = { (title: String) in
            let text = " " + BookMatch.words(title)
            return !words.isEmpty && words.allSatisfy { text.contains(" " + $0) }
        }
        let library = LibraryStore.shared.library, pages = store
        let movies = (library?.movies ?? []).filter { matches($0.title) }.map { movie in
            Owned(id: "movie-\(movie.id)", title: movie.title, subtitle: movie.year > 0 ? String(movie.year) : "", symbol: "film",
                  picture: movie.picture, added: movie.added ?? 0, discover: ["movie-\(movie.tmdbId)"]) {
                pages.pages.append(TitleLink.movie(movie.id))
            }
        }
        let shows = (library?.shows ?? []).filter { matches($0.title) }.map { show in
            Owned(id: "show-\(show.id)", title: show.title, subtitle: show.year > 0 ? String(show.year) : "", symbol: "tv",
                  picture: show.picture, added: show.added ?? 0,
                  discover: [show.tmdbId.map { "tv-\($0)" }, "tv-" + show.title.lowercased()].compactMap(\.self)) {
                pages.pages.append(TitleLink.show(show.id))
            }
        }
        let books = (BookShelf.shared.books ?? []).filter { matches($0.title) }.map { book in
            Owned(id: "book-\(book.id)", title: book.title, subtitle: book.author, symbol: "book.closed",
                  picture: book.picture, added: book.added) { pages.pages.append(BookLink(id: book.id)) }
        }
        return (movies + shows).sorted { $0.added > $1.added } + books.sorted { $0.added > $1.added }
    }

    var body: some View {
        let owned = owned
        // Not again what is above. One the words above missed, such as Spider-Man for "spiderman", shows here with its check.
        let shown = Set(owned.flatMap(\.discover))
        let more = (found?.results ?? []).filter {
            !shown.contains("\($0.type)-\($0.id)") && !($0.type == "tv" && shown.contains("tv-" + $0.title.lowercased()))
        }
        ScrollView {
            VStack(alignment: .leading, spacing: Look.section) {
                if let failure, store.server == .answering {
                    Outcome(failure)
                }
                if !owned.isEmpty {
                    VStack(alignment: .leading, spacing: 16) {
                        SectionHeader("In Your Library", count: owned.count)
                        PosterGrid {
                            ForEach(owned) { item in
                                Button(action: item.open) {
                                    PosterCard(picture: item.picture, symbol: item.symbol, title: item.title, subtitle: item.subtitle)
                                }
                                .buttonStyle(Pressable())
                                .help(item.title)
                            }
                        }
                    }
                }
                if !more.isEmpty {
                    VStack(alignment: .leading, spacing: 16) {
                        SectionHeader("From Discover", count: more.count)
                        PosterGrid {
                            ForEach(more, id: \.self) { title in
                                DiscoverTile(title: title) { store.pages.append(TitleLink.title($0)) }
                            }
                        }
                    }
                }
                if isFinding, !owned.isEmpty {
                    ProgressView().frame(maxWidth: .infinity)
                } else if found == nil, !owned.isEmpty {
                    Text("Press Return to look in Discover too.").font(.system(size: 13)).foregroundStyle(.secondary)
                }
            }
            .padding([.horizontal, .bottom], Look.page)
            .padding(.top, Look.page / 2)
            .frame(maxWidth: .infinity, alignment: .topLeading)
        }
        .overlay {
            if owned.isEmpty, more.isEmpty {
                if isFinding {
                    ProgressView().controlSize(.large)
                } else if found != nil {
                    ContentUnavailableView.search(text: query)
                } else if failure == nil {
                    ContentUnavailableView("Not in Your Library", systemImage: "magnifyingglass",
                                           description: Text("Press Return to look for “\(query)” in Discover."))
                }
            }
        }
        .overlay(alignment: .bottom) { QuickRequestBar() }
    }
}

/// A download on its way, as a quiet row: its picture at 16:9, its name, a thin bar and what is left.
private struct DownloadRow: View {
    let download: Download
    let picture: String?

    var body: some View {
        HStack(spacing: 14) {
            Thumbnail(picture: picture, title: download.title, symbol: download.symbol, width: 72)
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline) {
                    Text(download.shortTitle).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                    Spacer(minLength: 12)
                    Text(download.percent)
                        .font(.system(size: 12)).foregroundStyle(.secondary).monospacedDigit()
                }
                ThinBar(value: download.progress, isMoving: download.isMoving)
                Text(download.status).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1).monospacedDigit()
            }
        }
        .contentShape(.rect)
    }
}

/// A title the selector is finding a copy of, as a quiet row: its picture, its name and what the selector is doing,
/// as "Trying 3 copies · 12 MB/s". No bar: how long it takes isn't known.
private struct FindingRow: View {
    let finding: Finding

    var body: some View {
        HStack(spacing: 14) {
            Thumbnail(picture: finding.picture, title: finding.title, symbol: finding.symbol, width: 72)
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline) {
                    Text(finding.title).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                    Spacer(minLength: 12)
                    if finding.isWorking { ProgressView().controlSize(.mini).accessibilityHidden(true) }
                }
                Text([finding.facts, finding.words].filter { !$0.isEmpty }.joined(separator: " · "))
                    .font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1).monospacedDigit()
            }
        }
        .contentShape(.rect)
    }
}

/// The movie or episode coming to this Mac, as a download's row: "To this Mac · 35% · 7.0 MB/s".
private struct CopyRow: View {
    let wanted: Downloaded.Waiting

    var body: some View {
        let downloads = Downloaded.shared
        let fraction: Double? = { if case .downloading(let progress) = downloads.state(of: wanted.playable) { progress } else { nil } }()
        let soFar = fraction == nil ? downloads.soFar(of: wanted.playable) : nil     // Cut off part way, waiting to go on.
        HStack(spacing: 14) {
            Thumbnail(picture: wanted.playable.picture, title: wanted.title, symbol: wanted.playable.kind == .movie ? "film" : "tv",
                      width: 72)
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline) {
                    Text(wanted.title).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                    Spacer(minLength: 12)
                    if let shown = fraction ?? soFar {
                        Text(percentDone(shown))
                            .font(.system(size: 12)).foregroundStyle(.secondary).monospacedDigit()
                    }
                }
                ThinBar(value: fraction ?? soFar ?? 0, isMoving: fraction != nil)
                Text("To this Mac · " + (fraction == nil ? downloads.waitingWords(for: wanted) : downloads.pace.words(short: true)))
                    .font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1).monospacedDigit()
            }
        }
        .contentShape(.rect)
    }
}

/// How far along, as a hairline: the primary colour while it moves, grey while it waits.
struct ThinBar: View {
    let value: Double
    var isMoving = true

    var body: some View {
        Capsule().fill(.primary.opacity(0.12))
            .frame(height: 3)
            .overlay(alignment: .leading) {
                GeometryReader { space in
                    Capsule().fill(isMoving ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary))
                        .frame(width: space.size.width * min(max(value, 0), 1))
                }
            }
            .animation(Motion.progress, value: value)
            .accessibilityHidden(true)
    }
}

/// A title part way through, as the TV app's Up Next: its backdrop at 16:9 with how far along it is across the
/// bottom, then its name and what is left. Under the pointer it lifts and shows Play. Without a backdrop, its poster
/// shows whole on a blurred copy of itself.
struct WatchCard: View {
    /// The backdrop or the episode's still, as `WideImage` takes it, and the poster for when there is neither.
    let wide, poster: String?
    let symbol, title, note: String
    let progress: Double?
    /// What it plays, for its spinner while that starts.
    var playable: Playable?
    let action: () -> Void

    @State private var isHovered = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static let width: CGFloat = 262

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        Button(action: action) {
            VStack(alignment: .leading, spacing: 9) {
                Group {
                    if let wide {
                        WideImage(id: wide)
                    } else {
                        WideImage(id: poster).blur(radius: 24, opaque: true)
                            .overlay {
                                Picture(id: poster, title: title, symbol: symbol, width: Self.width * 9 / 16 * 0.85 * 2 / 3)
                                    .shadow(color: .black.opacity(0.3), radius: 8, y: 4)
                            }
                    }
                }
                .aspectRatio(16.0 / 9, contentMode: .fit)
                .overlay(alignment: .bottom) {
                    if let progress {
                        ThinBar(value: max(progress, 0.02))
                            .environment(\.colorScheme, .dark)
                            .padding(.horizontal, 12)
                            .padding(.bottom, 10)
                            .background(alignment: .bottom) {
                                LinearGradient(colors: [.clear, .black.opacity(0.4)], startPoint: .top, endPoint: .bottom).frame(height: 40)
                            }
                    }
                }
                .overlay {
                    if isHovered || Player.shared.isWaiting(for: playable) {
                        Image(systemName: "play.fill")
                            .font(.system(size: 17, weight: .bold))
                            .foregroundStyle(.black)
                            .waitsToPlay(playable)
                            .frame(width: 46, height: 46)
                            .background(.white, in: .circle)
                            .shadow(color: .black.opacity(0.25), radius: 8, y: 3)
                            .transition(.opacity)
                    }
                }
                .clipShape(shape)
                .overlay { shape.strokeBorder(.primary.opacity(0.1), lineWidth: 0.5) }
                .shadow(color: .black.opacity(isHovered ? 0.32 : 0.14), radius: isHovered ? 16 : 4, y: isHovered ? 9 : 2)
                .scaleEffect(isHovered && !reduceMotion ? 1.04 : 1)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.system(size: 14, weight: .medium)).lineLimit(1)
                    if !note.isEmpty { Text(note).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1).monospacedDigit() }
                }
            }
            .frame(width: Self.width, alignment: .leading)
            .contentShape(.rect)
        }
        .buttonStyle(Pressable())
        .disabled(Player.shared.isBusy(besides: playable))
        .onHover { isHovered = $0 }
        .animation(Motion.hover, value: isHovered)
        .help(title)
        .accessibilityElement(children: .combine)
        .accessibilityHint("Plays")
    }
}
