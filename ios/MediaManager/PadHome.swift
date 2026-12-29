import SwiftUI

/// The iPad's measures, as the Mac's Look has them for direction C.
enum PadLook {
    /// The page's side margin.
    static let page: CGFloat = 40
    static let section: CGFloat = 40
    static let poster: CGFloat = 144
    static let wide: CGFloat = 292
}

/// Home on the iPad, as the Mac's: the newest additions as a picture under the tab bar, then what needs attention,
/// what is part way through, what is downloading, what just arrived and the person's own videos. With no movie or show
/// yet, it says so, and how to get one, rather than show nothing.
struct PadHome: View {
    /// A movie or a show, newest first.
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
        var backdrop: String? {
            switch self {
            case .movie(let movie): movie.backdrop
            case .show(let show): show.backdrop
            }
        }
    }

    /// What the server is getting: a title the selector is finding a copy of, or a download.
    private enum Coming: Identifiable {
        case finding(Finding), server(Download)
        var id: String {
            switch self {
            case .finding(let finding): "finding:" + finding.id
            case .server(let download): "server:" + download.hash
            }
        }
    }

    /// A title part way through: a movie, or a show's next episode.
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

    @Environment(Store.self) private var store
    @Environment(Pad.self) private var pad
    /// Which of the newest additions the picture shows.
    @State private var featured = 0
    @State private var isScrolling = false
    @State private var heroIsHovered = false
    /// The ones whose pictures and logos have been read.
    @State private var heroesRead: [String] = []
    /// The movies whose logo the server has been asked for, whatever it answered.
    @State private var askedForLogos: Set<Int> = []
    @State private var path = NavigationPath()

    var body: some View {
        // Until the downloads list comes with the screen's reply, so Needs Attention is there first.
        let waiting = store.isAwaitingDownloads
        let heroes = waiting ? [] : heroes, watching = waiting ? [] : watching, listening = waiting ? [] : listening, going = going
        let videos = waiting ? [] : Array((store.library?.videos ?? []).prefix(20))
        // Nothing at all to show: what says why sits in the middle of the page, rather than at its top.
        let isBare = !waiting && added.isEmpty && videos.isEmpty && !needsAttention && watching.isEmpty && listening.isEmpty
            && going.isEmpty
        NavigationStack(path: $path) {
            PadHeroPage(hasHero: !heroes.isEmpty, scrolling: { isScrolling = $0 }) { height in
                if !heroes.isEmpty {
                    hero(heroes[featured % heroes.count], height: height)
                        .overlay(alignment: .bottomTrailing) { PadDots(count: heroes.count, index: $featured) }
                        .onHover { heroIsHovered = $0 }
                        .turns($featured, among: heroes.count,
                               isHeld: isScrolling || heroIsHovered || heroesRead != heroes.map(\.id))
                }
                if !waiting { attention }
                if !waiting, !isBare, hasNoTitles { noTitles(isComing: !going.isEmpty).padding(.vertical, 24) }
                if !watching.isEmpty { continueWatching(watching) }
                if !listening.isEmpty { continueListening(listening) }
                if !going.isEmpty { downloading(going) }
                if !waiting { recentlyAdded }
                HomeVideosShelf(videos: videos, width: 360, spacing: 20, margin: PadLook.page)
            }
            .overlay { placeholder(isBare: isBare) }
            .refreshable { await store.pulled("home") { await store.refreshEverything() } }
            .task(id: heroes.map(\.id)) { await read(heroes) }
            .serverItem()
            .libraryDestinations()
        }
        .opensTitles(on: $path)
        .pageHistory($path)
    }

    /// What Home says with nothing else to show: that it is reading, why it can't, or that there is nothing yet.
    @ViewBuilder private func placeholder(isBare: Bool) -> some View {
        if store.isAwaitingDownloads || (store.library == nil && store.downloads == nil) {
            if store.libraryFailure != nil, store.server == .notAnswering {
                EmptyScreen(title: store.server.title, symbol: "wifi.exclamationmark",
                            message: "Check that Tailscale is on, on this iPad, and that \(Helper.serverName) is awake.",
                            action: ("Try Again", { Task { await store.refreshEverything() } }))
            } else {
                ProgressView()
            }
        } else if isBare {
            noTitles(isComing: false)
        }
    }

    /// The library read with no movie or show in it, or not read though the downloads were. On a server for books
    /// alone, the books read with none in them.
    private var hasNoTitles: Bool {
        guard ServerParts.shared.offersVideo else { return store.books?.books.isEmpty == true }
        guard let library = store.library else { return store.libraryFailure != nil }
        return (library.movies ?? []).isEmpty && (library.shows ?? []).isEmpty
    }

    /// None of what the server is for to show: why, and the way to some. `isComing` while something is on its way.
    @ViewBuilder private func noTitles(isComing: Bool) -> some View {
        let parts = ServerParts.shared, nothing = parts.nothingYet
        let silent = parts.managers.filter { store.library?.errors.contains($0.id) == true }.map(\.name)
        if !parts.offersVideo {
            if let books = store.books?.books {
                if books.isEmpty {
                    EmptyScreen(title: nothing.title, symbol: nothing.symbol,
                                message: isComing ? "What’s downloading shows here once it’s done."
                                                  : "\(nothing.find) It shows here once it has downloaded.",
                                action: ("Go to Books", { pad.section = .books }))
                } else {
                    // Books, and none of them started or on its way.
                    EmptyScreen(title: "Nothing Started Yet", symbol: "books.vertical",
                                message: "The books you read or listen to show here.",
                                action: ("Go to Books", { pad.section = .books }))
                }
            } else if let failure = store.booksFailure {
                EmptyScreen(title: "Couldn’t Load Your Books", symbol: "exclamationmark.triangle", message: failure,
                            action: ("Try Again", { Task { await store.refreshEverything() } }))
            } else {
                ProgressView()
            }
        } else if store.library == nil {
            if let failure = store.libraryFailure {
                EmptyScreen(title: "Couldn’t Load Your Library", symbol: "exclamationmark.triangle", message: failure,
                            action: ("Try Again", { Task { await store.refreshEverything() } }))
            } else {
                ProgressView()
            }
        } else if !silent.isEmpty {
            EmptyScreen(title: "Couldn’t Read Your Library", symbol: "exclamationmark.triangle",
                        message: silent.count == 1 ? "\(silent[0]) isn’t answering." : "Radarr and Sonarr aren’t answering.",
                        action: ("Open Settings", { pad.settings = SettingsPage.services.path }))
        } else {
            EmptyScreen(title: nothing.title, symbol: nothing.symbol,
                        message: isComing ? "What’s downloading shows here once it’s done."
                                          : "\(nothing.find) It shows here once it has downloaded.",
                        action: ("Go to Discover", { pad.section = .requests }))
        }
    }

    // MARK: The picture at the top

    private var added: [Added] {
        ((store.library?.movies ?? []).map(Added.movie) + (store.library?.shows ?? []).map(Added.show)).sorted { $0.added > $1.added }
    }

    /// The five newest with a backdrop, shown one after another.
    private var heroes: [Added] { Array(added.filter { $0.backdrop != nil }.prefix(5)) }

    /// Their pictures and logos, before the picture turns to the next, so each arrives whole.
    private func read(_ heroes: [Added]) async {
        for item in heroes {
            switch item {
            case .movie(let movie): await store.loadLogo(movie.tmdbId); askedForLogos.insert(movie.tmdbId)
            case .show(let show): if let logo = show.logo { await Pictures.shared.load(logo) }
            }
            if let backdrop = item.backdrop { await Pictures.shared.load("wide:" + backdrop) }
        }
        if !Task.isCancelled { heroesRead = heroes.map(\.id) }
        // Then each at its largest, so it is sharp a moment after the picture turns to it.
        for backdrop in heroes.compactMap(\.backdrop) { await Pictures.shared.prefetch("largest:" + backdrop) }
    }

    /// The newest addition on its backdrop, with what it is, Play and Details.
    private func hero(_ item: Added, height: CGFloat) -> some View {
        PadHero(backdrop: item.backdrop, height: height) {
            Text("New in Your Library")
                .font(.caption.weight(.semibold))
                .textCase(.uppercase)
                .tracking(1.2)
                .foregroundStyle(.white.opacity(0.7))
                .readableOnPicture()
            heroMark(item).padding(.top, 12)
            Text(facts(item)).font(.subheadline).foregroundStyle(.white.opacity(0.75)).monospacedDigit().readableOnPicture().padding(.top, 14)
            let overview = firstSentence(summary(item))
            if !overview.isEmpty {
                Text(overview).font(.callout).foregroundStyle(.white.opacity(0.92))
                    .lineLimit(3)
                    .readableOnPicture()
                    .frame(maxWidth: 480, alignment: .leading)
                    .padding(.top, 10)
            }
            heroButtons(item).padding(.top, 24)
            if case .movie(let movie) = item, !movie.canPlay { ReadySoon().readableOnPicture().padding(.top, 14) }
        }
        .id(item.id)
        .transition(.opacity)
    }

    @ViewBuilder private func heroMark(_ item: Added) -> some View {
        switch item {
        case .movie(let movie):
            HeroMark(logo: store.movieLogos[movie.tmdbId] ?? nil,
                     asking: !askedForLogos.contains(movie.tmdbId) && store.movieLogos[movie.tmdbId] == nil, title: movie.title)
        case .show(let show):
            HeroMark(logo: show.logo, asking: false, title: show.title)
        }
    }

    /// "2025 · Horror · 2 hr 18 min · 4K Dolby Vision", or "2019 · Drama · 3 seasons".
    private func facts(_ item: Added) -> String {
        let parts: [String] = switch item {
        case .movie(let movie):
            [movie.year > 0 ? String(movie.year) : "", movie.genres.first ?? "", runtime(movie.runtime),
             movie.qualityNote]
        case .show(let show):
            [show.year > 0 ? String(show.year) : "", show.genres.first ?? "", seasonCount(show)]
        }
        return parts.filter { !$0.isEmpty }.joined(separator: " · ")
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
                    Button { play(.movie(movie.tmdbId, picture: movie.picture)) } label: {
                        Label(resumePoint(movie.viewing) == nil ? "Play" : "Resume", systemImage: "play.fill")
                            .waitsToPlay(.movie(movie.tmdbId))
                    }
                    .buttonStyle(PadPrimaryButton())
                    .disabled(Player.shared.isBusy(besides: .movie(movie.tmdbId)))
                } else {
                    PadGettingReady()
                }
                Button("Details") { path.append(movie) }.buttonStyle(PadGlassButton())
            case .show(let show):
                if show.owned > 0 {
                    Button { playNext(of: show, store: store) } label: { Label("Play", systemImage: "play.fill").waitsToPlay(.show(picture: show.picture)) }
                        .buttonStyle(PadPrimaryButton()).disabled(Player.shared.isBusy(besides: .show(picture: show.picture)))
                    Button("Details") { path.append(show) }.buttonStyle(PadGlassButton())
                } else {
                    Button("Details") { path.append(show) }.buttonStyle(PadPrimaryButton())
                }
            }
        }
    }

    private func play(_ playable: Playable, fromStart: Bool = false) {
        Task { await Player.shared.play(playable, fromStart: fromStart) }
    }

    // MARK: Needs attention

    /// The server not answering, or what needs attention on it, each opening where it gets sorted out.
    @ViewBuilder private var attention: some View {
        let problems = store.problems, isSilent = self.isSilent
        if needsAttention {
            VStack(alignment: .leading, spacing: 8) {
                SectionTitle("Needs Attention")
                VStack(spacing: 0) {
                    if isSilent {
                        attentionRow(symbol: "exclamationmark.triangle", title: store.server.title, detail: "", place: "",
                                     action: nil)
                    }
                    ForEach(problems) { problem in
                        if problem.id != problems.first?.id || isSilent { Divider().padding(.leading, 36) }
                        attentionRow(symbol: problem.symbol, title: problem.name,
                                     detail: problem.line.prefix(1).lowercased() + problem.line.dropFirst(),
                                     place: problem.title != nil ? "Details" : problem.place == .downloads ? "Downloads" : "Settings") {
                            if let title = problem.title { return path.append(title) }
                            switch problem.place {
                            case .downloads:
                                pad.section = .downloads
                                store.follow(.download(problem.id))
                            case .server: pad.settings = SettingsPage.services.path
                            }
                        }
                    }
                }
                .padding(.horizontal, PadLook.page)
            }
        }
    }

    /// The server not answering, with something read from it before. Docker stopped is one of the problems.
    private var isSilent: Bool { store.server == .notAnswering && (store.library != nil || store.downloads != nil) }

    private var needsAttention: Bool { isSilent || !store.problems.isEmpty }

    /// The whole row opens where it gets sorted out, which its end names.
    private func attentionRow(symbol: String, title: String, detail: String, place: String, action: (() -> Void)?) -> some View {
        Button { action?() } label: {
            HStack(spacing: 12) {
                Image(systemName: symbol).keepsToItsRoom().foregroundStyle(.orange).frame(width: 24)
                Text("\(Text(title))\(Text(detail.isEmpty ? "" : " · " + detail).foregroundStyle(.secondary))")
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                    .padding(.vertical, 6)
                Spacer(minLength: 12)
                HStack(spacing: 4) {
                    Text(place)
                    Image(systemName: "chevron.forward").font(.footnote.weight(.semibold))
                }
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .fixedSize()     // Larger text wraps the words before it, not the place.
            }
            .font(.body)
            .frame(minHeight: 44)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .disabled(action == nil)
    }

    // MARK: Continue

    /// Movies and shows together, the last played first.
    private var watching: [Watching] {
        let movies = (store.library?.movies ?? []).filter { resumePoint($0.viewing) != nil && !Watched.shared.hides($0) }
        let shows = store.upNext.filter { !Watched.shared.hides($0.show, played: $0.last) }
        return (movies.map(Watching.movie) + shows.map(Watching.episode)).sorted { $0.last > $1.last }
    }

    private func continueWatching(_ items: [Watching]) -> some View {
        PadShelf(title: "Continue Watching") {
            ForEach(items) { item in
                switch item {
                case .movie(let movie):
                    let at = resumePoint(movie.viewing) ?? 0, total = Double(movie.runtime * 60)
                    Button { play(.movie(movie.tmdbId, picture: movie.picture)) } label: {
                        WatchCard(backdrop: movie.backdrop, poster: movie.picture, title: movie.title,
                                  subtitle: total > at ? timeLeft(total - at) : "", symbol: "film",
                                  progress: total > 0 ? at / total : nil)
                    }
                    .waitsToPlay(over: .movie(movie.tmdbId))
                    .buttonStyle(Pressable())
                    .frame(width: PadLook.wide)
                    .contextMenu {
                        Button("Play from Beginning", systemImage: "arrow.counterclockwise") {
                            play(.movie(movie.tmdbId, picture: movie.picture), fromStart: true)
                        }
                        Button("Go to Movie", systemImage: "film") { path.append(movie) }
                        Divider()
                        WatchedItems(playable: .movie(movie.tmdbId), viewing: movie.viewing) { Watched.shared.leave(movie: movie.tmdbId) }
                    }
                case .episode(let next):
                    let episode = next.episode
                    Button { play(.episode(episode.id, picture: next.show.picture)) } label: {
                        WatchCard(backdrop: next.show.backdrop, poster: next.show.picture, title: next.show.title,
                                  subtitle: "S\(episode.season) E\(episode.number)"
                                      + (episode.position > 0 ? " · " + timeLeft(Double(episode.runtime) - episode.position) : ""),
                                  symbol: "tv",
                                  progress: episode.position > 0 && episode.runtime > 0 ? episode.position / Double(episode.runtime) : nil)
                    }
                    .waitsToPlay(over: .episode(episode.id))
                    .buttonStyle(Pressable())
                    .frame(width: PadLook.wide)
                    .contextMenu {
                        Button("Play from Beginning", systemImage: "arrow.counterclockwise") {
                            play(.episode(episode.id, picture: next.show.picture), fromStart: true)
                        }
                        Button("Go to Show", systemImage: "tv") { path.append(next.show) }
                        Divider()
                        WatchedItems(playable: .episode(episode.id), viewing: Viewing(position: episode.position, played: episode.played),
                                     name: "S\(episode.season) E\(episode.number)") { Watched.shared.leave(show: next.show.tvdbId) }
                    }
                }
            }
        }
    }

    private var listening: [BookLibrary.Book] { store.listening }

    private func continueListening(_ books: [BookLibrary.Book]) -> some View {
        PadShelf(title: "Continue Listening") {
            ForEach(books) { book in
                if let audiobook = book.audiobook {
                    Button { play(.book(audiobook.item, picture: book.picture)) } label: {
                        PadPoster(picture: book.picture, title: book.title, subtitle: audiobook.left, symbol: "headphones",
                                  progress: (audiobook.resumeAt ?? 0) / max(audiobook.duration, 1), aspect: 1)
                    }
                    .waitsToPlay(over: .book(audiobook.item))
                    .buttonStyle(Pressable())
                    .frame(width: PadLook.poster)
                    .contextMenu { Button("Go to Book", systemImage: "book.closed") { path.append(book) } }
                }
            }
        }
    }

    // MARK: Downloading

    /// The title the selector is busy finding a copy of, what is still downloading, what is moving first, then the titles
    /// waiting their turn or for a copy to turn up.
    private var going: [Coming] {
        let downloads = (store.downloads?.downloads ?? []).filter(\.isUnfinished)
            .sorted { ($0.group == .active ? 0 : 1, $0.queuePosition) < ($1.group == .active ? 0 : 1, $1.queuePosition) }
        let looking = store.downloads?.looking ?? []
        return looking.filter(\.isWorking).map(Coming.finding) + downloads.map(Coming.server)
            + looking.filter { !$0.isWorking }.map(Coming.finding)
    }

    private func downloading(_ list: [Coming]) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                SectionTitle("Downloading Now")
                Spacer()
                Button(list.count > 4 ? "See All \(list.count)" : "See All") { pad.section = .downloads }
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .padding(.trailing, PadLook.page)
            }
            VStack(spacing: 14) {
                ForEach(list.prefix(4)) { item in
                    Button { pad.section = .downloads } label: {
                        switch item {
                        case .finding(let finding): QuietFindingRow(finding: finding)
                        case .server(let download): QuietDownloadRow(download: download, picture: store.pictures[download.hash])
                        }
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, PadLook.page)
        }
    }

    // MARK: Recently added

    @ViewBuilder private var recentlyAdded: some View {
        let items = added.prefix(20)
        if !items.isEmpty {
            PadShelf(title: "Recently Added") {
                ForEach(Array(items)) { item in
                    switch item {
                    case .movie(let movie):
                        NavigationLink(value: movie) {
                            PadPoster(picture: movie.picture, title: movie.title, subtitle: movie.year > 0 ? String(movie.year) : "",
                                      symbol: "film", isWatched: movie.isWatched)
                        }
                        .buttonStyle(Pressable())
                        .frame(width: PadLook.poster)
                    case .show(let show):
                        NavigationLink(value: show) {
                            PadPoster(picture: show.picture, title: show.title, subtitle: show.year > 0 ? String(show.year) : "",
                                      symbol: "tv")
                        }
                        .buttonStyle(Pressable())
                        .frame(width: PadLook.poster)
                    }
                }
            }
        }
    }
}

/// "3 seasons": those with a number, not the specials.
func seasonCount(_ show: Library.Show) -> String {
    let count = show.seasons.count(where: { $0.number > 0 })
    return count == 0 ? "" : count == 1 ? "1 season" : "\(count) seasons"
}

extension Library.Movie {
    /// "4K Dolby Vision", "4K HDR", "4K", or nothing.
    var qualityNote: String { pictureQuality(label: label, range: video?.range ?? "") }
}

/// A backdrop from edge to edge, darker at the lower left for the words over it and fading into the page at the foot.
struct HeroBackdrop: View {
    let backdrop: String?
    /// How tall PadHero's words are. They end 48 points above its foot.
    let words: CGFloat
    @Environment(\.barsOverPicture) private var bars

    private var wide: String? { backdrop.map { "wide:" + $0 } }

    var body: some View {
        // Each laid over the black, not beside it: a picture that fills the hero is larger than it, and the shade grew with
        // it, turning into the page only under the rows on an iPad held sideways, and starting left of the page on one held
        // upright.
        Color.black
            .overlay {
                if let image = wide.flatMap({ Pictures.shared[$0] }) {
                    Image(uiImage: image).resizable().scaledToFill().transition(.opacity)
                }
            }
            .overlay { LargestImage(id: backdrop) }
            .overlay { HeroShade(page: Color(.systemBackground), foot: 48 + 90, words: words) }
            .clipped()
            .padding(.bottom, -90)     // On under the start of the rows below.
            .stretchesOnPull(under: bars)
            .animation(Motion.appear, value: wide.flatMap { Pictures.shared[$0] } != nil)
            .accessibilityHidden(true)
            .task(id: wide) { if let wide { await Pictures.shared.load(wide) } }
    }
}

/// A page whose picture runs under the bars, which draw nothing over it until it scrolls. `content` is
/// given the picture's height: most of the window, leaving `below` for the top of what follows, and no taller than a
/// picture's own shape upright.
struct PadHeroPage<Content: View>: View {
    var hasHero = true
    var below: CGFloat = 266
    /// Where it is scrolled to, for a page that moves itself there.
    @Binding var position: ScrollPosition
    /// Told when the person starts and stops scrolling.
    var scrolling: (Bool) -> Void = { _ in }
    @ViewBuilder var content: (CGFloat) -> Content
    @State private var size = CGSize(width: 1180, height: 820)
    /// How far the bars reach down over the page: the picture starts that far above where the page would.
    @State private var top: CGFloat = 0
    @State private var isScrolled = false

    // Written out: the private state would make the one Swift writes private to this file.
    init(hasHero: Bool = true, below: CGFloat = 266, position: Binding<ScrollPosition> = .constant(ScrollPosition()),
         scrolling: @escaping (Bool) -> Void = { _ in }, @ViewBuilder content: @escaping (CGFloat) -> Content) {
        (self.hasHero, self.below, self._position, self.scrolling, self.content) = (hasHero, below, position, scrolling, content)
    }

    var body: some View {
        let height = max(min(size.height - below, size.width * 0.8), 420)
        ScrollView {
            VStack(alignment: .leading, spacing: PadLook.section) { content(height) }
                // Up under the bars, which still inset the page: so they soften what passes under them once the
                // picture has gone.
                .padding(.top, hasHero ? -top : 16)
                .environment(\.barsOverPicture, hasHero ? top : 0)
                .padding(.bottom, PadLook.page)
                .frame(maxWidth: .infinity, alignment: .topLeading)
        }
        .scrollPosition($position)
        .scrollIndicators(.hidden)
        .onScrollGeometryChange(for: CGFloat.self) { $0.contentInsets.top } action: { top = $1 }
        .onScrollGeometryChange(for: CGSize.self) { $0.containerSize } action: { size = $1 }
        // As soon as it moves: the picture's words sit at its foot, and reach the bars long before it has gone.
        .onScrollGeometryChange(for: Bool.self) { $0.contentOffset.y + $0.contentInsets.top > 20 } action: { isScrolled = $1 }
        .onScrollPhaseChange { _, phase in scrolling(phase != .idle) }
        .scrollEdgeEffectHidden(hasHero && !isScrolled, for: .top)
        .overlay(alignment: .bottom) { QuickRequestBar() }     // For a poster's + under a pointer, on any of these pages.
    }
}

/// The words on a page's picture, in white at its foot, clear of the tab bar when they are taller than it leaves room
/// for.
struct PadHero<Content: View>: View {
    let backdrop: String?
    let height: CGFloat
    @ViewBuilder var content: () -> Content
    @State private var words: CGFloat = 270

    var body: some View {
        VStack(alignment: .leading, spacing: 0) { content() }
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { words = $0 }
            .environment(\.colorScheme, .dark)
            .padding(.horizontal, PadLook.page)
            .padding(.bottom, 48)
            .padding(.top, 120)
            .frame(maxWidth: .infinity, minHeight: height, alignment: .bottomLeading)
            .background { HeroBackdrop(backdrop: backdrop, words: words) }
            .accessibilityElement(children: .contain)
    }
}

/// A title's logo on a hero, or its name in large type when it has none or the logo is slow to come (`waitsForLogo`).
struct HeroMark: View {
    let logo: String?
    let asking: Bool
    let title: String
    var width: CGFloat = 440
    var height: CGFloat = 110
    @State private var settled = false

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            if let image = logo.flatMap({ Pictures.shared[$0] }) {
                Image(uiImage: image).resizable().scaledToFit()
                    .frame(maxWidth: width, maxHeight: height, alignment: .bottomLeading)
                    .transition(.opacity)
            } else if settled {
                Text(title).font(.largeTitle.bold()).foregroundStyle(.white)
                    .lineLimit(2).minimumScaleFactor(0.6)
                    .frame(maxWidth: 560, alignment: .leading)
                    .transition(.opacity)
            }
        }
        // A logo's room is kept until it comes. A name takes only its own, so what is over it stays close.
        .frame(minHeight: logo != nil || asking ? height : nil, alignment: .bottomLeading)
        .shadow(color: .black.opacity(0.3), radius: 10)
        .animation(Motion.appear, value: settled)
        .animation(Motion.appear, value: logo.flatMap { Pictures.shared[$0] } != nil)
        .animation(Motion.layout, value: logo != nil || asking)     // What is over it moves with its room.
        .accessibilityElement()
        .accessibilityLabel(title)
        .accessibilityAddTraits(.isHeader)
        .waitsForLogo(logo, asking: asking, of: title, settled: $settled)
    }
}

/// A section's title at the page's margin.
struct SectionTitle: View {
    let title: String
    init(_ title: String) { self.title = title }

    var body: some View {
        Text(title).font(.title2.bold()).lineLimit(1).padding(.horizontal, PadLook.page).accessibilityAddTraits(.isHeader)
    }
}

/// A titled row that scrolls sideways, lined up with the page's margin.
struct PadShelf<Content: View>: View {
    let title: String
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            SectionTitle(title)
            Shelf(spacing: 18, margin: PadLook.page, content: content)
        }
    }
}

/// The one white button on a picture: Play, Resume, Request or Listen, and Up Next's Play on the phone too.
struct PadPrimaryButton: ButtonStyle {
    /// From the words to the button's ends.
    var margin: CGFloat = 26
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline)
            .foregroundStyle(.black)
            .padding(.horizontal, margin)
            .frame(minHeight: 48)
            .background(.white, in: .capsule)
            .contentShape(.capsule)
            .opacity(isEnabled ? (configuration.isPressed ? 0.85 : 1) : 0.4)
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .animation(Motion.press, value: configuration.isPressed)
    }
}

/// Beside the white button on a picture: the same size, in glass.
struct PadGlassButton: ButtonStyle {
    var margin: CGFloat = 26

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline)
            .padding(.horizontal, margin)
            .frame(minHeight: 48)
            .contentShape(.capsule)
            .glassEffect(.regular.interactive(), in: .capsule)
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .animation(Motion.press, value: configuration.isPressed)
    }
}

/// On a picture in place of the white button, for a movie that has just downloaded, until Jellyfin has added it.
struct PadGettingReady: View {
    var body: some View {
        HStack(spacing: 10) {
            ProgressView()
            Text("Getting Ready")
        }
        .font(.headline)
        .padding(.horizontal, 26)
        .frame(minHeight: 48)
        .glassEffect(.regular, in: .capsule)
        .accessibilityElement(children: .combine)
    }
}

/// A card or poster that gives a little under the finger.
struct Pressable: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .animation(Motion.press, value: configuration.isPressed)
            .hoverEffect(.lift)
    }
}

/// A download on its way, as a quiet row: its picture at 16:9, its name, a thin bar and what is left.
struct QuietDownloadRow: View {
    let download: Download
    let picture: String?

    var body: some View {
        HStack(spacing: 14) {
            Artwork(id: picture, title: download.title, symbol: download.symbol, aspect: 16.0 / 9, radius: 6).frame(width: 80)
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline) {
                    Text(download.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                    Spacer(minLength: 12)
                    Text(download.percent)
                        .font(.footnote).foregroundStyle(.secondary).monospacedDigit()
                }
                Progress(fraction: download.progress, tint: download.paused ? .secondary : .primary, name: "Downloaded")
                Text(download.paused ? "Paused" : download.detail).font(.footnote).foregroundStyle(.secondary).lineLimit(1).monospacedDigit()
            }
        }
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
    }
}

/// A title the selector is finding a copy of, in Home's Downloading Now: its picture, its name with a small spinner
/// while the selector works on it, and what it is doing.
struct QuietFindingRow: View {
    let finding: Finding

    var body: some View {
        HStack(spacing: 14) {
            Artwork(id: finding.picture, title: finding.title, symbol: finding.symbol, aspect: 16.0 / 9, radius: 6).frame(width: 80)
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline) {
                    Text(finding.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                    Spacer(minLength: 12)
                    if finding.isWorking { ProgressView().controlSize(.small).accessibilityHidden(true) }
                }
                Text([finding.facts, finding.words].filter { !$0.isEmpty }.joined(separator: " · "))
                    .font(.footnote).foregroundStyle(.secondary).lineLimit(1).monospacedDigit()
            }
        }
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
    }
}
