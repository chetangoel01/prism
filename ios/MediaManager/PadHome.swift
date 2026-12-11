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
/// what is part way through, what is downloading and what just arrived. Offline, the quiet line, what is part way
/// through on this iPad and what it has.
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

    /// A title part way through: a movie, or a show's next episode; offline, one on this iPad.
    private enum Watching: Identifiable {
        case movie(Library.Movie), episode(Store.UpNext), kept(Downloaded.Title)
        var id: String {
            switch self {
            case .movie(let movie): "movie-\(movie.tmdbId)"
            case .episode(let next): "episode-\(next.id)"
            case .kept(let title): "kept-\(title.id)"
            }
        }
    }

    @Environment(Store.self) private var store
    @Environment(Pad.self) private var pad
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Which of the newest additions the picture shows.
    @State private var featured = 0
    @State private var isScrolling = false
    /// The movies whose logo the server has been asked for, whatever it answered.
    @State private var askedForLogos: Set<Int> = []
    @State private var path = NavigationPath()

    var body: some View {
        // Until the downloads list comes with the screen's reply, so Needs Attention is there first.
        let waiting = Reach.shared.isOnline && store.isAwaitingDownloads
        let heroes = waiting ? [] : heroes, watching = waiting ? [] : watching, listening = waiting ? [] : listening, going = going
        NavigationStack(path: $path) {
            PadHeroPage(hasHero: !heroes.isEmpty, scrolling: { isScrolling = $0 }) { height in
                if !heroes.isEmpty { hero(heroes[featured % heroes.count], height: height) }
                if !Reach.shared.isOnline { OfflineNote(margin: PadLook.page) } else if !waiting { attention }
                if !watching.isEmpty { continueWatching(watching) }
                if !Reach.shared.isOnline { OnThisIPad() }
                if !listening.isEmpty { continueListening(listening) }
                if !going.isEmpty { downloading(going) }
                if Reach.shared.isOnline, !waiting { recentlyAdded }
            }
            .overlay { placeholder }
            .refreshable { await store.pulled("home") { await store.refreshEverything() } }
            .task(id: heroes.map(\.id)) { await turn(heroes) }
            .serverItem()
            .libraryDestinations()
        }
        .environment(\.openTitle) { path.append($0) }
        .pageHistory($path)
    }

    @ViewBuilder private var placeholder: some View {
        if !Reach.shared.isOnline {
            if watching.isEmpty, listening.isEmpty, OnThisIPad.isEmpty { NothingDownloaded() }
        } else if store.isAwaitingDownloads || (store.library == nil && store.downloads == nil) {
            if store.libraryFailure != nil, store.server == .notAnswering {
                EmptyScreen(title: store.server.title, symbol: "wifi.exclamationmark",
                            message: "Check that Tailscale is on, on this iPad, and that \(Helper.serverName) is awake.",
                            action: ("Try Again", { Task { await store.refreshEverything() } }))
            } else {
                ProgressView()
            }
        }
    }

    // MARK: The picture at the top

    private var added: [Added] {
        ((store.library?.movies ?? []).map(Added.movie) + (store.library?.shows ?? []).map(Added.show)).sorted { $0.added > $1.added }
    }

    /// The five newest with a backdrop, shown one after another. None offline.
    private var heroes: [Added] { Reach.shared.isOnline ? Array(added.filter { $0.backdrop != nil }.prefix(5)) : [] }

    /// The next one every nine seconds while Home is on show, unless the person is scrolling or has Reduce Motion on.
    /// Their pictures and logos load first, so each arrives whole.
    private func turn(_ heroes: [Added]) async {
        for item in heroes {
            switch item {
            case .movie(let movie): await store.loadLogo(movie.tmdbId); askedForLogos.insert(movie.tmdbId)
            case .show(let show): if let logo = show.logo { await Pictures.shared.load(logo) }
            }
            if let backdrop = item.backdrop { await Pictures.shared.load("wide:" + backdrop) }
        }
        // tests/phone-screens.py photographs the first.
        guard heroes.count > 1, Preview.word("tab") == nil else { return }
        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(9))
            if Task.isCancelled { return }
            if !isScrolling, !reduceMotion { withAnimation(.easeInOut(duration: 0.8)) { featured = (featured + 1) % heroes.count } }
        }
    }

    /// The newest addition on its backdrop, with what it is, Play and Details.
    private func hero(_ item: Added, height: CGFloat) -> some View {
        PadHero(backdrop: item.backdrop, height: height) {
            Text("New in Your Library")
                .font(.caption.weight(.semibold))
                .textCase(.uppercase)
                .tracking(1.2)
                .foregroundStyle(.white.opacity(0.7))
            heroMark(item).padding(.top, 12)
            Text(facts(item)).font(.subheadline).foregroundStyle(.white.opacity(0.75)).monospacedDigit().padding(.top, 14)
            let overview = firstSentence(summary(item))
            if !overview.isEmpty {
                Text(overview).font(.callout).foregroundStyle(.white.opacity(0.92))
                    .lineLimit(3)
                    .frame(maxWidth: 480, alignment: .leading)
                    .padding(.top, 10)
            }
            heroButtons(item).padding(.top, 24)
        }
        .id(item.id)
        .transition(.opacity)
    }

    @ViewBuilder private func heroMark(_ item: Added) -> some View {
        switch item {
        case .movie(let movie):
            HeroMark(logo: store.movieLogos[movie.tmdbId] ?? nil, asking: !askedForLogos.contains(movie.tmdbId), title: movie.title)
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
                Button { play(.movie(movie.tmdbId, picture: movie.picture)) } label: {
                    Label(resumePoint(movie.viewing) == nil ? "Play" : "Resume", systemImage: "play.fill")
                        .waitsToPlay(.movie(movie.tmdbId))
                }
                .buttonStyle(PadPrimaryButton())
                .disabled(Player.shared.isBusy(besides: .movie(movie.tmdbId)))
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
        let problems = store.problems
        // Docker stopped is one of the problems.
        let offline = store.server == .notAnswering && store.downloadsError != nil && (store.library != nil || store.downloads != nil)
        if offline || !problems.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                SectionTitle("Needs Attention")
                VStack(spacing: 0) {
                    if offline {
                        attentionRow(symbol: "exclamationmark.triangle", title: store.server.title, detail: "", place: "",
                                     action: nil)
                    }
                    ForEach(problems) { problem in
                        if problem.id != problems.first?.id || offline { Divider().padding(.leading, 36) }
                        attentionRow(symbol: problem.symbol, title: problem.name, detail: problem.state.lowercased(),
                                     place: problem.place == .downloads ? "Downloads" : "Settings") {
                            switch problem.place {
                            case .downloads: pad.section = .downloads
                            case .server: pad.settings = SettingsPage.services.path
                            }
                        }
                    }
                }
                .padding(.horizontal, PadLook.page)
            }
        }
    }

    /// The whole row opens where it gets sorted out, which its end names.
    private func attentionRow(symbol: String, title: String, detail: String, place: String, action: (() -> Void)?) -> some View {
        Button { action?() } label: {
            HStack(spacing: 12) {
                Image(systemName: symbol).foregroundStyle(.orange).frame(width: 24)
                Text(title).lineLimit(1).layoutPriority(1)
                if !detail.isEmpty { Text("· " + detail).foregroundStyle(.secondary).lineLimit(1) }
                Spacer(minLength: 12)
                HStack(spacing: 4) {
                    Text(place)
                    Image(systemName: "chevron.forward").font(.footnote.weight(.semibold))
                }
                .font(.subheadline)
                .foregroundStyle(.secondary)
            }
            .font(.body)
            .frame(minHeight: 44)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .disabled(action == nil)
    }

    // MARK: Continue

    /// Offline, what is on this iPad part way through, by where the person got to here.
    private var watching: [Watching] {
        guard Reach.shared.isOnline else { return Downloaded.shared.partWay.filter { $0.playable.kind != .book }.map(Watching.kept) }
        let movies = (store.library?.movies ?? []).filter { resumePoint($0.viewing) != nil }.map(Watching.movie)
        return movies + store.upNext.map(Watching.episode)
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
                    }
                case .kept(let title):
                    let (name, episode) = OnThisIPad.names(title.kept.title, title.kept.subtitle, title.playable.kind)
                    let backdrop = title.playable.kind == .movie
                        ? store.library?.movies?.first { String($0.tmdbId) == title.playable.id }?.backdrop
                        : store.show(picture: title.playable.picture)?.backdrop
                    Button { play(title.playable) } label: {
                        WatchCard(backdrop: backdrop, poster: title.picture, title: name,
                                  subtitle: [episode, timeLeft(title.kept.duration - title.place)].filter { !$0.isEmpty }
                                      .joined(separator: " · "),
                                  symbol: title.playable.kind.symbol, progress: title.place / max(title.kept.duration, 1))
                    }
                    .waitsToPlay(over: title.playable)
                    .buttonStyle(Pressable())
                    .frame(width: PadLook.wide)
                    .contextMenu {
                        Button("Play from Beginning", systemImage: "arrow.counterclockwise") { play(title.playable, fromStart: true) }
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
                    let downloads = Downloaded.shared
                    Button { play(.book(audiobook.item, picture: book.picture)) } label: {
                        PadPoster(picture: book.picture, title: book.title, subtitle: downloads.left(audiobook), symbol: "headphones",
                                  progress: (downloads.resumeAt(audiobook) ?? 0) / max(audiobook.duration, 1), aspect: 1)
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
    /// waiting their turn or for a copy to turn up. Nothing offline: the list is as the server last said.
    private var going: [Coming] {
        guard Reach.shared.isOnline else { return [] }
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
                                      symbol: "film")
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

/// A backdrop from edge to edge, darker at the leading edge for the words over it and fading into the page at the foot.
struct HeroBackdrop: View {
    let backdrop: String?
    @Environment(\.barsOverPicture) private var bars

    private var wide: String? { backdrop.map { "wide:" + $0 } }

    var body: some View {
        ZStack {
            Color.black
            if let image = wide.flatMap({ Pictures.shared.images[$0] }) {
                Image(uiImage: image).resizable().scaledToFill().transition(.opacity)
            }
            LinearGradient(stops: [.init(color: .black.opacity(0.6), location: 0), .init(color: .black.opacity(0.25), location: 0.42),
                                   .init(color: .clear, location: 0.7)], startPoint: .leading, endPoint: .trailing)
            LinearGradient(stops: [.init(color: Color(.systemBackground).opacity(0), location: 0.6),
                                   .init(color: Color(.systemBackground), location: 1)], startPoint: .top, endPoint: .bottom)
        }
        .clipped()
        .padding(.bottom, -90)     // On under the start of the rows below.
        .stretchesOnPull(under: bars)
        .animation(.easeOut(duration: 0.25), value: wide.flatMap { Pictures.shared.images[$0] } != nil)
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
    }
}

/// The words on a page's picture, in white at its foot, clear of the tab bar when they are taller than it leaves room
/// for.
struct PadHero<Content: View>: View {
    let backdrop: String?
    let height: CGFloat
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) { content() }
            .environment(\.colorScheme, .dark)
            .padding(.horizontal, PadLook.page)
            .padding(.bottom, 48)
            .padding(.top, 120)
            .frame(maxWidth: .infinity, minHeight: height, alignment: .bottomLeading)
            .background { HeroBackdrop(backdrop: backdrop) }
            .accessibilityElement(children: .contain)
    }
}

/// A title's logo on a hero, or its name in large type when it has none. Nothing shows while the logo is being asked
/// for, so the name doesn't flash before it; after two seconds the name stands in.
struct HeroMark: View {
    let logo: String?
    let asking: Bool
    let title: String
    var width: CGFloat = 440
    var height: CGFloat = 110
    @State private var settled = false

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            if let image = logo.flatMap({ Pictures.shared.images[$0] }) {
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
        .frame(minHeight: height, alignment: .bottomLeading)
        .shadow(color: .black.opacity(0.3), radius: 10)
        .animation(.easeOut(duration: 0.2), value: settled)
        .animation(.easeOut(duration: 0.2), value: logo.flatMap { Pictures.shared.images[$0] } != nil)
        .accessibilityElement()
        .accessibilityLabel(title)
        .accessibilityAddTraits(.isHeader)
        .task(id: [logo ?? "", String(asking)]) {
            settled = false
            guard !asking else { return }
            if let logo {
                await withTaskGroup(of: Void.self) { group in
                    group.addTask { await Pictures.shared.load(logo) }
                    group.addTask { try? await Task.sleep(for: .seconds(2)) }
                    await group.next()
                    group.cancelAll()
                }
            }
            settled = true
        }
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

/// The one white button: Play, Resume, Request or Listen.
struct PadPrimaryButton: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline)
            .foregroundStyle(.black)
            .padding(.horizontal, 26)
            .frame(minHeight: 48)
            .background(.white, in: .capsule)
            .contentShape(.capsule)
            .opacity(configuration.isPressed ? 0.85 : 1)
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .animation(.snappy(duration: 0.14), value: configuration.isPressed)
    }
}

/// Beside the white button on a picture: the same size, in glass.
struct PadGlassButton: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline)
            .padding(.horizontal, 26)
            .frame(minHeight: 48)
            .contentShape(.capsule)
            .glassEffect(.regular.interactive(), in: .capsule)
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .animation(.snappy(duration: 0.14), value: configuration.isPressed)
    }
}

/// A card or poster that gives a little under the finger.
struct Pressable: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .animation(.snappy(duration: 0.14), value: configuration.isPressed)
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
                    Text(download.progress, format: .percent.precision(.fractionLength(0)))
                        .font(.footnote).foregroundStyle(.secondary).monospacedDigit()
                }
                Progress(fraction: download.progress, tint: download.paused ? .secondary : .primary)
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
