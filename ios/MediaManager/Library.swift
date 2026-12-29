import SwiftUI

/// Movies or TV shows in the library, as a wall of posters, newest first, picked at the top as the TV app's Library
/// does, with a filter and an order in the bar, all remembered. A poster opens its details. On a server for one of them
/// alone, that one, with nothing to pick.
struct LibraryScreen: View {
    static let segment = "librarySegment"

    @AppStorage(LibraryScreen.segment) private var kind = LibraryKind.movies
    @Environment(Store.self) private var store
    @State private var search = ""
    @State private var path = NavigationPath()
    @State private var position = ScrollPosition()

    private var order: LibraryOrder { .of(kind) }
    private var genres: [String] { store.library?.genres(kind) ?? [] }

    var body: some View {
        NavigationStack(path: $path) {
            ScrollView {
                if ServerParts.shared.offers("movies"), ServerParts.shared.offers("shows") {
                    Picker("Library", selection: $kind) {
                        Text(LibraryKind.movies.title).tag(LibraryKind.movies)
                        Text(LibraryKind.shows.title).tag(LibraryKind.shows)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(maxWidth: 400)
                    .pageMargins()
                }
                if order.filter != .all { filtered }
                content
            }
            .scrollPosition($position)
            .navigationTitle("Library")
            .searchable(text: $search, placement: .shelf, prompt: kind == .movies ? "Search movies" : "Search TV shows")
            .toolbar {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Menu("Filter", systemImage: "line.3.horizontal.decrease") {
                        LibraryFilterPicker(kind: kind, genres: genres, order: order)
                    }
                    .accessibilityValue(order.filter.name(kind))
                    Menu("Sort", systemImage: "arrow.up.arrow.down") { LibrarySortPicker(order: order) }
                }
            }
            .onChange(of: genres, initial: true) { order.drop(unless: genres) }
            // The one the server is for, where it's for one alone.
            .onChange(of: ServerParts.shared.media, initial: true) {
                if !ServerParts.shared.offers(kind.rawValue) { kind = kind == .movies ? .shows : .movies }
            }
            .refreshable { await store.pulled("library") { await store.loadLibrary() } }
            .task { if store.library == nil { await store.loadLibrary() } }
            .task(id: store.library != nil) {
                // "after:N" opens it N seconds later, as a tap would once the screen's reply and what it reads ahead came.
                if let seconds = Preview.number("after") {
                    do { try await Task.sleep(for: .seconds(seconds)) } catch { return }     // Not when the library came meanwhile.
                }
                openPreview()
            }
            .task(id: store.library != nil) {
                // tests/phone-screens.py: "scroll:end" shows the foot of the movies, their Home Videos.
                guard store.library != nil, Preview.word("scroll") == "end" else { return }
                try? await Task.sleep(for: .seconds(1))
                position.scrollTo(edge: .bottom)
            }
            .libraryDestinations()
        }
        .opensTitles(on: $path)
    }

    private func openPreview() {
        guard path.isEmpty, let number = Preview.number("open"), number > 0 else { return }
        if kind == .movies, let movie = sorted(store.library?.movies ?? []).dropFirst(number - 1).first { path.append(movie) }
        if kind == .shows, let show = sorted(store.library?.shows ?? []).dropFirst(number - 1).first { path.append(show) }
    }

    /// Which titles show, over them, as the filter stays on between launches: a press shows them all again.
    private var filtered: some View {
        Button { order.filter = .all } label: {
            HStack(spacing: 6) {
                Text(order.filter.name(kind))
                Image(systemName: "xmark").font(.caption2.weight(.bold)).foregroundStyle(.secondary)
            }
            .font(.subheadline.weight(.medium))
        }
        .buttonStyle(.glass)
        .accessibilityLabel("Only \(order.filter.name(kind))")
        .accessibilityHint(kind == .movies ? "Shows all movies" : "Shows all shows")
        .frame(maxWidth: .infinity, alignment: .leading)
        .pageMargins()
        .padding(.top, 8)
    }

    @ViewBuilder private var content: some View {
        let failed = store.library.map { $0.errors.contains(kind.source) } ?? (store.libraryFailure != nil)
        if kind == .movies {
            let movies = sorted(store.library?.movies ?? [])
            let videos = (store.library?.videos ?? []).filter { $0.matches(search) }
            if movies.isEmpty, videos.isEmpty { empty(failed: failed) }
            if !movies.isEmpty { LastList(kind: kind).pageMargins().padding(.top, 8) }
            PosterGrid {
                ForEach(movies) { movie in
                    NavigationLink(value: movie) {
                        PosterCell(picture: movie.picture, title: movie.title, subtitle: movie.year > 0 ? String(movie.year) : "",
                                   symbol: "film", progress: progress(movie), isWatched: movie.isWatched,
                                   badge: movie.label == "4K" ? "" : movie.label)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.vertical, 8)
            HomeVideosShelf(videos: videos).padding(.bottom, 16)
        } else {
            let shows = sorted(store.library?.shows ?? [])
            if shows.isEmpty { empty(failed: failed) } else { LastList(kind: kind).pageMargins().padding(.top, 8) }
            PosterGrid {
                ForEach(shows) { show in
                    let isWhole = show.owned == show.total
                    NavigationLink(value: show) {
                        PosterCell(picture: show.picture, title: show.title,
                                   subtitle: isWhole ? episodeCount(show.total) : "\(show.owned) of \(show.total)", symbol: "tv")
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("\(show.title), " + (isWhole ? episodeCount(show.total) : "\(show.owned) of \(show.total) episodes"))
                }
            }
            .padding(.vertical, 8)
        }
    }

    @ViewBuilder private func empty(failed: Bool) -> some View {
        let all = kind == .movies ? (store.library?.movies ?? []).map { ($0.title, $0.year, $0.genres) }
                                  : (store.library?.shows ?? []).map { ($0.title, $0.year, $0.genres) }
        if failed, all.isEmpty {
            EmptyScreen(notAnswering: kind.product, failure: store.libraryFailure, store: store)
        } else if store.library == nil {
            ProgressView().frame(maxWidth: .infinity, minHeight: 300)
        } else if order.filter != .all, all.contains(where: { matches($0, $1, $2) }) {
            // The filter alone hides what there is, so the way out of it comes with the words.
            EmptyScreen(title: order.filter.nothing(kind, matching: search), symbol: kind.symbol, message: "",
                        action: (kind == .movies ? "Show All Movies" : "Show All Shows", { order.filter = .all }))
        } else if !search.isEmpty {
            ContentUnavailableView.search(text: search)
        } else {
            EmptyScreen(title: kind == .movies ? "No Movies Yet" : "No TV Shows Yet", symbol: kind.symbol,
                        message: "Request one, and it shows here once it has downloaded.")
        }
    }

    private func progress(_ movie: Library.Movie) -> Double? {
        guard let at = resumePoint(movie.viewing), movie.runtime > 0 else { return nil }
        return at / Double(movie.runtime * 60)
    }

    private func matches(_ title: String, _ year: Int, _ genres: [String]) -> Bool {
        search.isEmpty || title.localizedStandardContains(search) || String(year) == search
            || genres.contains { $0.localizedStandardContains(search) }
    }

    private func sorted(_ movies: [Library.Movie]) -> [Library.Movie] {
        let filter = order.filter
        let found = movies.filter { (filter == .all || $0.filters.contains(filter)) && matches($0.title, $0.year, $0.genres) }
        return switch order.sort {
        case .added: found.sorted { ($0.added ?? 0) > ($1.added ?? 0) }
        case .title: found.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        case .year: found.sorted { $0.year > $1.year }
        case .size: found.sorted { $0.size > $1.size }
        }
    }

    private func sorted(_ shows: [Library.Show]) -> [Library.Show] {
        let filter = order.filter
        let found = shows.filter { (filter == .all || $0.filters.contains(filter)) && matches($0.title, $0.year, $0.genres) }
        return switch order.sort {
        case .added: found.sorted { ($0.added ?? 0) > ($1.added ?? 0) }
        case .title: found.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        case .year: found.sorted { $0.year > $1.year }
        case .size: found.sorted { $0.size > $1.size }
        }
    }
}

/// The person's own videos that Jellyfin plays and Radarr doesn't know, under the movies on the iPhone and the iPad:
/// each plays at once, as it has no page of its own.
struct HomeVideosShelf: View {
    let videos: [Library.Video]
    var width: CGFloat = 300
    var spacing: CGFloat = 12
    var margin: CGFloat?

    var body: some View {
        if !videos.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                if let margin {
                    Text("Home Videos").font(.title2.bold()).padding(.horizontal, margin)
                } else {
                    ShelfHeader("Home Videos")
                }
                Shelf(spacing: spacing, margin: margin) {
                    ForEach(videos) { video in
                        Button { Task { await Player.shared.play(video.playable, fromStart: false) } } label: {
                            WatchCard(backdrop: video.picture, poster: nil, title: video.title, subtitle: video.note,
                                      symbol: "video", progress: video.progress)
                                .overlay(alignment: .topTrailing) { if video.isWatched { WatchedTick().padding(8) } }
                        }
                        .waitsToPlay(over: video.playable)
                        .buttonStyle(.plain)
                        .frame(width: width)
                        .contextMenu {
                            Button("Play", systemImage: "play.fill") {
                                Task { await Player.shared.play(video.playable, fromStart: false) }
                            }
                            if video.resume != nil {
                                Button("Play from Beginning", systemImage: "arrow.counterclockwise") {
                                    Task { await Player.shared.play(video.playable, fromStart: true) }
                                }
                            }
                            Divider()
                            WatchedItems(playable: video.playable, viewing: video.viewing)
                        }
                    }
                }
            }
        }
    }
}

/// Over the posters while Radarr or Sonarr can't be asked.
struct LastList: View {
    let kind: LibraryKind
    @Environment(Store.self) private var store

    var body: some View {
        if let note = store.library?.lastListNote(kind.product) {
            Text(note)
                .font(.footnote).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

func episodeCount(_ count: Int) -> String { count == 1 ? "1 Episode" : "\(count) Episodes" }

extension View {
    /// The pages a poster opens, wherever it is: on the iPad's tabs, the Mac's pages. Only the iPad opens pages to ask for a
    /// title on its tabs' stacks, as the phone asks in a sheet (`opensTitles`), and only the phone a download's, which the
    /// iPad has in one; either has both, for the pages the other left open (`Places`).
    func libraryDestinations() -> some View {
        navigationDestination(for: Library.Movie.self) { MovieDestination(movie: $0) }
            .navigationDestination(for: Library.Show.self) { ShowDestination(show: $0) }
            .navigationDestination(for: BookLibrary.Book.self) { BookDestination(book: $0) }
            .navigationDestination(for: SearchResults.Title.self) { TitleDestination(title: $0) }
            .navigationDestination(for: TitleToAsk.self) { RequestDestination(asked: $0) }
            .navigationDestination(for: DownloadRoute.self) { DownloadPage(hash: $0.hash) }
            .navigationDestination(for: EpisodeRoute.self) { EpisodeDestination(route: $0) }
    }
}

/// One episode's own page, from its show's page: the show and the episode as its list had them when it was opened.
struct EpisodeRoute: Hashable {
    let show: Library.Show
    let episode: Episodes.Episode
    /// The audio language last picked in the show, for a download.
    let language: String
}

struct EpisodeDestination: View {
    let route: EpisodeRoute
    @Environment(Pad.self) private var pad: Pad?

    var body: some View {
        if pad != nil { PadEpisode(route: route) } else { EpisodeDetail(route: route) }
    }
}

struct MovieDestination: View {
    let movie: Library.Movie
    @Environment(Pad.self) private var pad: Pad?

    var body: some View {
        if pad != nil { PadMovie(movie: movie) } else { MovieDetail(movie: movie) }
    }
}

struct ShowDestination: View {
    let show: Library.Show
    @Environment(Pad.self) private var pad: Pad?

    var body: some View {
        if pad != nil { PadShow(show: show) } else { ShowDetail(show: show) }
    }
}

/// The top of a details page: the picture over a blurred copy of itself, the title, the facts and the buttons.
struct DetailHeader<Buttons: View>: View {
    let picture: String?
    let title: String
    let symbol: String
    let facts: [String]
    var aspect: CGFloat = 2.0 / 3
    /// Off for a header in a list's card, as a request's is: a pull takes the card down with the list.
    var stretches = true
    @ViewBuilder var buttons: () -> Buttons

    var body: some View {
        VStack(spacing: 14) {
            Artwork(id: picture, title: title, symbol: symbol, aspect: aspect, radius: 12)
                .frame(width: aspect < 1 ? 200 : 240)
                .shadow(color: .black.opacity(0.25), radius: 18, y: 10)
                .padding(.bottom, 6)
            Text(title)
                .font(.title.bold())
                .multilineTextAlignment(.center)
            if facts.contains(where: { !$0.isEmpty }) {
                Facts(facts).font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
            }
            buttons()
                .padding(.top, 4)
        }
        .padding(.horizontal, 20)
        .padding(.top, 12)
        .frame(maxWidth: 560)
        .frame(maxWidth: .infinity)
        .background(alignment: .top) { Backdrop(picture: picture, stretches: stretches) }
    }
}

/// The top of a movie's or show's page, as Apple's TV app has it: the backdrop from edge to edge with the title's logo
/// (or its name) over it, fading into the page, then the facts and the buttons.
struct HeroHeader<Buttons: View>: View {
    let backdrop: String
    let logo: String?
    let title: String
    let facts: [String]
    /// Whether it has a logo is still being asked.
    var asking = false
    @ViewBuilder var buttons: () -> Buttons
    @Environment(\.horizontalSizeClass) private var size
    /// The name may stand in for the logo (`waitsForLogo`).
    @State private var settled = false

    private var wide: String { "wide:" + backdrop }

    var body: some View {
        VStack(spacing: 14) {
            Color.clear
                .aspectRatio(size == .regular ? 16.0 / 9 : 4.0 / 3, contentMode: .fit)
                .frame(maxWidth: .infinity, maxHeight: 640)
                .overlay {
                    if let image = Pictures.shared[wide] {
                        Image(uiImage: image).resizable().scaledToFill().transition(.opacity)
                    }
                }
                .clipped()
                // Under the logo, so a white one reads on a light picture; and along the top, so that the clock is white and
                // reads over any.
                .overlay(alignment: .bottom) {
                    LinearGradient(colors: [.clear, .black.opacity(0.6)], startPoint: .top, endPoint: .bottom).frame(height: 220)
                }
                .overlay(alignment: .top) {
                    LinearGradient(stops: [.init(color: .black.opacity(0.5), location: 0), .init(color: .black.opacity(0.34), location: 0.5),
                                           .init(color: .clear, location: 1)], startPoint: .top, endPoint: .bottom).frame(height: 120)
                }
                .mask {
                    LinearGradient(stops: [.init(color: .black, location: 0.86), .init(color: .clear, location: 1)],
                                   startPoint: .top, endPoint: .bottom)
                }
                .background(.quaternary.opacity(Pictures.shared[wide] == nil ? 1 : 0))
                .stretchesOnPull()
                .overlay(alignment: .bottom) { mark.padding(.horizontal, 32).padding(.bottom, 44) }
                .animation(Motion.appear, value: Pictures.shared[wide] != nil)
                .animation(Motion.appear, value: settled)
                .animation(Motion.appear, value: logo.flatMap { Pictures.shared[$0] } != nil)
                .accessibilityHidden(true)
            if facts.contains(where: { !$0.isEmpty }) {
                Facts(facts).font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center).padding(.horizontal, 20)
            }
            buttons()
                .padding(.horizontal, 20)
                .frame(maxWidth: 560)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(title)
        .task(id: backdrop) { await Pictures.shared.load(wide) }
        .waitsForLogo(logo, asking: asking, of: title, settled: $settled)
    }

    @ViewBuilder private var mark: some View {
        if let image = logo.flatMap({ Pictures.shared[$0] }) {
            Image(uiImage: image).resizable().scaledToFit()
                .frame(maxWidth: 300, maxHeight: 110)
                .shadow(color: .black.opacity(0.3), radius: 12)
                .transition(.opacity)
        } else if settled {
            Text(title).font(.largeTitle.bold()).foregroundStyle(.white).multilineTextAlignment(.center)
                .lineLimit(3).minimumScaleFactor(0.7)
                .shadow(color: .black.opacity(0.35), radius: 10)
                .transition(.opacity)
        }
    }
}

/// A page's main button, as Apple's TV app draws it: white with black words in dark mode, black with white in light.
struct MainButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.dynamicTypeSize) private var size

    func makeBody(configuration: Configuration) -> some View {
        // The largest text can take two lines, whose ends a capsule's would cut.
        let shape = size.isAccessibilitySize ? AnyShape(.rect(cornerRadius: 25)) : AnyShape(.capsule)
        configuration.label
            .font(.headline)
            .foregroundStyle(Color(.systemBackground))
            .padding(.horizontal, 14)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, minHeight: 50)
            .background(Color.primary, in: shape)
            .contentShape(shape)
            .opacity(isEnabled ? (configuration.isPressed ? 0.8 : 1) : 0.4)
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .animation(Motion.press, value: configuration.isPressed)
    }
}

/// Beside or under the main button, and as tall: glass, across the width it is given.
struct GlassButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline)
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            .padding(.horizontal, 10)
            .frame(maxWidth: .infinity, minHeight: 50)
            .contentShape(.capsule)
            .glassEffect(.regular.interactive(), in: .capsule)
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .animation(Motion.press, value: configuration.isPressed)
    }
}

/// The picture, blurred and faded into the page, behind a details page's header.
struct Backdrop: View {
    let picture: String?
    var stretches = true

    var body: some View {
        if let image = picture.flatMap({ Pictures.shared[$0] }) {
            Image(uiImage: image)
                .resizable()
                .scaledToFill()
                .frame(height: 520)
                .frame(maxWidth: .infinity)
                .clipped()
                .blur(radius: 50, opaque: true)
                .opacity(0.55)
                .mask(LinearGradient(colors: [.black, .black, .clear], startPoint: .top, endPoint: .bottom))
                .ignoresSafeArea(edges: .top)
                .offset(y: -140)
                .stretchesOnPull(isEnabled: stretches)
                .transition(.opacity)
                .accessibilityHidden(true)
        }
    }
}

/// The scores under a title's facts, each opening its site; without the audience's when the line is too narrow.
struct RatingsLine: View {
    let about: TitleAbout?
    var small = false
    var onPicture = false

    var body: some View {
        if let ratings = about?.shownRatings, ratings.hasScores {
            ViewThatFits(in: .horizontal) {
                RatingPills(ratings: ratings, small: small, onPicture: onPicture)
                RatingPills(ratings: ratings, small: small, onPicture: onPicture, withAudience: false)
                RatingPills(ratings: ratings, small: true, onPicture: onPicture, withAudience: false)
            }
            .transition(.opacity)
        }
    }
}

/// Ratings & Reviews: each site's score, its count and a tap to its reviews, then the trailer.
struct RatingsCard: View {
    let ratings: TitleAbout.Ratings?
    let trailer: URL?
    @Environment(\.openURL) private var openURL

    /// `showsTrailer` is off where the trailer already has a button of its own.
    init(about: TitleAbout?, showsTrailer: Bool = true) {
        (ratings, trailer) = (about?.shownRatings, showsTrailer ? about?.trailerURL : nil)
    }

    /// An episode's, which has no trailer.
    init(ratings: TitleAbout.Ratings?) { (self.ratings, trailer) = (ratings, nil) }

    var body: some View {
        if ratings != nil || trailer != nil {
            let sources = ratings.map { RatingSource.all($0) } ?? []
            if !sources.isEmpty || trailer != nil {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Ratings & Reviews").font(.title3.bold())
                    VStack(spacing: 0) {
                        ForEach(sources) { source in
                            RatingSourceRow(source: source)
                                .padding(.horizontal, 16)
                                .frame(minHeight: 60)
                            if source.id != sources.last?.id || trailer != nil { Divider().padding(.leading, 64) }
                        }
                        if let trailer {
                            Button { openURL(trailer) } label: {
                                HStack(spacing: 12) {
                                    Image(systemName: "play.rectangle.fill").font(.title3).keepsToItsRoom()
                                        .foregroundStyle(.red).frame(width: 36)
                                    Text("Trailer").font(.body.weight(.semibold))
                                    Spacer()
                                    Image(systemName: "chevron.forward").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
                                }
                                .padding(.horizontal, 16)
                                .padding(.vertical, 6)
                                .frame(minHeight: 52)
                                .contentShape(.rect)
                            }
                            .buttonStyle(.plain)
                            .accessibilityHint("Opens YouTube")
                        }
                    }
                    .background(.background.secondary, in: .rect(cornerRadius: 16, style: .continuous))
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .pageMargins()
            }
        }
    }
}

/// Label and value pairs in two columns, as the TV app's Information section.
struct InfoGrid: View {
    let rows: [(String, String)]

    var body: some View {
        let shown = rows.filter { !$0.1.isEmpty }
        if !shown.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                Text("Information").font(.title3.bold())
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 16, alignment: .topLeading)],
                          alignment: .leading, spacing: 14) {
                    ForEach(shown, id: \.0) { row in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(row.0).font(.footnote.weight(.semibold)).foregroundStyle(.secondary)
                            Text(row.1).font(.subheadline)
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .pageMargins()
        }
    }
}

/// Play, or Resume where the person stopped, with Play from Beginning under its menu.
struct PlayButton: View {
    let playable: Playable
    /// "S1 E3" for an episode.
    var name = ""
    let resumeAt: Double?
    var duration: Double = 0

    var body: some View {
        VStack(spacing: 8) {
            Button {
                Task { await Player.shared.play(playable, fromStart: false) }
            } label: {
                Label(resumeAt == nil ? ["Play", name].filter { !$0.isEmpty }.joined(separator: " ")
                                      : ["Resume", name].filter { !$0.isEmpty }.joined(separator: " "),
                      systemImage: "play.fill")
                .waitsToPlay(playable, tint: Color(.systemBackground))
            }
            .buttonStyle(MainButtonStyle())
            .disabled(Player.shared.isBusy(besides: playable))
            .contextMenu {
                if resumeAt != nil {
                    Button("Play from Beginning", systemImage: "arrow.counterclockwise") {
                        Task { await Player.shared.play(playable, fromStart: true) }
                    }
                }
            }
            if let resumeAt, duration > 0 {
                HStack(spacing: 8) {
                    Progress(fraction: resumeAt / duration, name: playable.kind == .book ? "Listened" : "Watched").frame(width: 80)
                    Text(timeLeft(duration - resumeAt)).font(.caption).foregroundStyle(.secondary).monospacedDigit()
                }
            }
        }
    }
}

/// In place of Play for a movie that has just downloaded, until Jellyfin has added it.
struct GettingReady: View {
    var body: some View {
        VStack(spacing: 8) {
            HStack(spacing: 10) {
                ProgressView()
                Text("Getting Ready").font(.headline)
            }
            .frame(maxWidth: .infinity, minHeight: 50)
            .background(.fill.tertiary, in: .capsule)
            ReadySoon()
        }
        .accessibilityElement(children: .combine)
    }
}

/// Under Getting Ready: when it can play.
struct ReadySoon: View {
    var body: some View { Text(Library.Movie.canPlaySoon).font(.footnote).foregroundStyle(.secondary) }
}

struct MovieDetail: View {
    let movie: Library.Movie
    @Environment(Store.self) private var store
    @State private var deleting: Deletable?
    @State private var askedForLogo = false
    @State private var abouts = Abouts.shared

    /// The latest read, so a resume point moves after playing.
    private var current: Library.Movie { store.library?.movies?.first { $0.tmdbId == movie.tmdbId } ?? movie }

    /// "4K Blu-ray" from Radarr's "Bluray-2160p".
    private var quality: String {
        let source = current.quality.split(separator: "-").first.map(String.init) ?? ""
        let name = ["Bluray": "Blu-ray", "WEBDL": "Web", "WEBRip": "Web", "HDTV": "TV", "Remux": "Remux", "DVD": "DVD"][source] ?? ""
        return [current.label, name].filter { !$0.isEmpty }.joined(separator: " ")
    }

    var body: some View {
        let movie = current
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                let facts = [movie.year > 0 ? String(movie.year) : "", movie.runtime > 0 ? length(Double(movie.runtime * 60)) : "",
                             movie.certification, movie.genres.prefix(2).joined(separator: ", ")]
                let about = abouts["movie", movie.tmdbId]
                let play = Group {
                    if !movie.canPlay {
                        GettingReady()
                    } else {
                        HStack(alignment: .top, spacing: 12) {
                            PlayButton(playable: .movie(movie.tmdbId, picture: movie.picture),
                                       resumeAt: resumePoint(movie.viewing), duration: Double(movie.runtime * 60))
                            DownloadButton(playable: .movie(movie.tmdbId, picture: movie.picture), title: movie.title,
                                           subtitle: movie.year > 0 ? String(movie.year) : "", choices: movie.choices, round: true)
                        }
                    }
                }
                if let backdrop = movie.backdrop {
                    HeroHeader(backdrop: backdrop, logo: store.movieLogos[movie.tmdbId] ?? nil, title: movie.title, facts: facts,
                               asking: !askedForLogo && store.movieLogos[movie.tmdbId] == nil) { play }
                        .task { await store.loadLogo(movie.tmdbId); askedForLogo = true }
                } else {
                    DetailHeader(picture: movie.picture, title: movie.title, symbol: "film", facts: facts) { play }
                }
                if let note = movie.note {
                    LesserNote(text: note).pageMargins()
                }
                if !movie.overview.isEmpty {
                    Overview(text: movie.overview).pageMargins()
                }
                RatingsCard(about: about)
                InfoGrid(rows: [("Quality", quality), ("Size", movie.size > 0 ? fileSize(movie.size) : ""),
                                ("Video", [movie.video?.resolution, movie.video?.range, movie.video?.codec].compactMap(\.self)
                                    .filter { !$0.isEmpty }.joined(separator: " · ")),
                                ("Audio", [movie.audio?.codec, movie.audio?.channels].compactMap(\.self).filter { !$0.isEmpty }
                                    .joined(separator: " · ")),
                                ((movie.audio?.languages.count ?? 0) == 1 ? "Language" : "Languages", languageNames(movie.audio?.languages ?? [])),
                                ("Subtitles", subtitleNames(movie.subtitles)),
                                // Two are under the title.
                                ("Genres", movie.genres.count > 2 ? movie.genres.joined(separator: ", ") : ""),
                                ("Added", movie.added.map { Date(timeIntervalSince1970: $0).formatted(date: .abbreviated, time: .omitted) } ?? "")])
                MoreLikeThis(titles: about?.more ?? [])
            }
            .padding(.bottom, 40)
        }
        .heroBar(movie.title, hasPicture: movie.backdrop != nil)
        .serverItem()
        .task(id: movie.tmdbId) { await abouts.load("movie", movie.tmdbId) }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu("More", systemImage: "ellipsis") {
                    let isPartWay = resumePoint(movie.viewing) != nil
                    if isPartWay, movie.canPlay {
                        Button("Play from Beginning", systemImage: "arrow.counterclockwise") {
                            Task { await Player.shared.play(.movie(movie.tmdbId, picture: movie.picture), fromStart: true) }
                        }
                    }
                    WatchedItems(playable: .movie(movie.tmdbId), viewing: movie.viewing,
                                 leave: isPartWay && !Watched.shared.hides(movie) ? { Watched.shared.leave(movie: movie.tmdbId) } : nil)
                    Divider()
                    Button("Delete…", systemImage: "trash", role: .destructive) { deleting = .movie(tmdb: movie.tmdbId) }
                }
                .deletes($deleting)
            }
        }
    }
}

struct ShowDetail: View {
    let show: Library.Show
    @Environment(Store.self) private var store
    @State private var season: Int?
    @State private var deleting: Deletable?
    @State private var choosing: CopyChoice?
    @State private var abouts = Abouts.shared
    @State private var requests = RequestStore.shared
    @State private var position = ScrollPosition()
    /// tests/phone-screens.py's "episode:N": the page it opens.
    @State private var previewed: EpisodeRoute?
    @Environment(\.requestTitle) private var requestTitle

    private var current: Library.Show { store.library?.shows?.first { $0.tvdbId == show.tvdbId } ?? show }
    private var episodes: Episodes? { store.episodes[show.tvdbId] }
    private var next: Episodes.Episode? { episodes?.episodes.first { $0.id == episodes?.next } }

    var body: some View {
        let show = current
        let shown = season ?? next?.season ?? show.seasons.first(where: { $0.number > 0 && $0.owned > 0 })?.number ?? show.seasons.first?.number ?? 1
        let request = requests.request(for: show)
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                let facts = [show.year > 0 ? String(show.year) : "", show.status.capitalized, show.genres.prefix(2).joined(separator: ", ")]
                let about = show.tmdbId.flatMap { abouts["tv", $0] }
                if let backdrop = show.backdrop {
                    HeroHeader(backdrop: backdrop, logo: show.logo, title: show.title, facts: facts) { play(show) }
                } else {
                    DetailHeader(picture: show.picture, title: show.title, symbol: "tv", facts: facts) { play(show) }
                }
                if !show.overview.isEmpty {
                    Overview(text: show.overview).pageMargins()
                }
                RatingsCard(about: about)
                VStack(alignment: .leading, spacing: 4) {
                    HStack(alignment: .firstTextBaseline) {
                        Menu {
                            Picker("Season", selection: Binding(get: { shown }, set: { season = $0 })) {
                                ForEach(show.seasons) { season in
                                    Text(season.number == 0 ? "Specials" : "Season \(season.number)").tag(season.number)
                                }
                            }
                        } label: {
                            HStack(spacing: 6) {
                                Text(shown == 0 ? "Specials" : "Season \(shown)").font(.title3.bold())
                                Image(systemName: "chevron.down").font(.subheadline.weight(.semibold))
                            }
                            .foregroundStyle(.primary)
                        }
                        Spacer(minLength: 12)
                        MoreSeasonsButton(show: show, season: shown, ask: requestTitle).font(.subheadline.weight(.semibold))
                    }
                    if let row = show.seasons.first(where: { $0.number == shown }) {
                        let isAsked = row.owned < row.total && request?.requests.contains { $0.status != "Declined" && $0.seasons.contains(shown) } == true
                        Facts([row.owned == row.total ? episodeCount(row.total) : "\(row.owned) of \(row.total) Episodes",
                               row.size > 0 ? fileSize(row.size) : "", isAsked ? "Requested" : ""])
                            .font(.subheadline).foregroundStyle(.secondary)
                        if let note = row.note { LesserNote(text: note).padding(.top, 2) }
                    }
                }
                .pageMargins()
                .id("episodes")
                // Before the episodes, which can be many: the season on show may have none yet.
                if let jobs = request?.looking.filter({ $0.season == shown }), !jobs.isEmpty {
                    WhyNotHere(name: "Why It Isn’t Here Yet", jobs: jobs) { choosing = $0 }
                }
                LazyVStack(spacing: 0) {
                    ForEach(episodes?.episodes.filter { $0.season == shown } ?? []) { episode in
                        let language = episodes?.show.map(Player.shared.rememberedAudio) ?? ""
                        EpisodeRow(episode: episode, show: show, language: language) {
                            previewed = EpisodeRoute(show: show, episode: episode, language: language)
                        }
                    }
                }
                InfoGrid(rows: [("Episodes", show.owned == show.total ? episodeCount(show.total) : "\(show.owned) of \(show.total)"),
                                ("Size", show.size > 0 ? fileSize(show.size) : ""),
                                // Two are under the title.
                                ("Genres", show.genres.count > 2 ? show.genres.joined(separator: ", ") : "")])
                MoreLikeThis(titles: about?.more ?? [])
            }
            .padding(.bottom, 40)
        }
        .scrollPosition($position)
        .heroBar(show.title, hasPicture: show.backdrop != nil)
        .serverItem()
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu("More", systemImage: "ellipsis") {
                    if let next {
                        WatchedItems(playable: .episode(next.id), viewing: Viewing(position: next.position, played: next.played),
                                     name: "S\(next.season) E\(next.number)",
                                     leave: store.isUpNext(show) ? { Watched.shared.leave(show: show.tvdbId) } : nil)
                        Divider()
                    }
                    Button("Delete…", systemImage: "trash", role: .destructive) { deleting = .show(tvdb: show.tvdbId) }
                }
                .deletes($deleting)
            }
        }
        .task(id: Reach.shared.isOnline) {     // Again once the server is back.
            await store.loadEpisodes(show)
            // tests/phone-screens.py: "page:episodes" shows the page from its episodes down, the season below the back button.
            if Preview.word("page") == "episodes" {
                try? await Task.sleep(for: .seconds(1))
                position.scrollTo(id: "episodes", anchor: UnitPoint(x: 0.5, y: 0.15))
            }
            // "episode:2" opens the second episode of the season on show, as its Show Details does.
            let show = current
            if previewed == nil, let n = Preview.number("episode"), let list = episodes {
                let shown = list.episodes.first { $0.id == list.next }?.season ?? list.episodes.first?.season
                let season = list.episodes.filter { $0.season == shown }
                if season.indices.contains(n - 1) {
                    try? await Task.sleep(for: .seconds(1))
                    previewed = EpisodeRoute(show: show, episode: season[n - 1], language: list.show.map(Player.shared.rememberedAudio) ?? "")
                }
            }
        }
        .navigationDestination(item: $previewed) { EpisodeDestination(route: $0) }
        .task(id: show.tmdbId) { if let id = show.tmdbId { await abouts.load("tv", id) } }
        .task { await requests.load(unlessReadIn: 30) }
        .sheet(item: $choosing) { choice in
            if let tmdb = show.tmdbId { CopiesSheet(type: "tv", tmdb: tmdb, name: show.title, season: choice.season) }
        }
    }

    /// The episode up next, or a spinner until Jellyfin's list arrives.
    @ViewBuilder private func play(_ show: Library.Show) -> some View {
        if let next {
            PlayButton(playable: .episode(next.id, picture: show.picture), name: "S\(next.season) E\(next.number)",
                       resumeAt: resumePoint(Viewing(position: next.position, played: next.played)),
                       duration: Double(next.runtime))
        } else if episodes == nil, show.owned > 0 {
            ProgressView().frame(height: 50)
        }
    }
}

/// One episode Jellyfin has, as the TV app lists them: its own still at 16:9 with how far the person got along the
/// bottom, then its number, name and length, and the button at its end that downloads it. A tap plays it, as it always
/// has; its own page opens only on purpose, from Show Details in the menu that touching and holding it brings up.
private struct EpisodeRow: View {
    let episode: Episodes.Episode
    let show: Library.Show
    /// The audio language last picked in the show.
    let language: String
    /// Opens its own page.
    let details: () -> Void
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.dynamicTypeSize) private var size

    private var playable: Playable { .episode(episode.id, picture: show.picture) }
    /// The same key as the page's header, so a backdrop standing in is the one already loaded.
    private var still: String? { episode.still ?? show.backdrop.map { "wide:" + $0 } ?? show.picture }

    var body: some View {
        let at = resumePoint(Viewing(position: episode.position, played: episode.played))
        HStack(spacing: 8) {
            play(at)
            DownloadButton(playable: playable, title: episode.title, subtitle: "\(show.title) · S\(episode.season) E\(episode.number)",
                           language: language, choices: episode.choices)
        }
        .pageMargins()
        .padding(.vertical, 8)
        .contextMenu {
            Button("Play", systemImage: "play.fill") { Task { await Player.shared.play(playable, fromStart: false) } }
            if at != nil {
                Button("Play from Beginning", systemImage: "arrow.counterclockwise") {
                    Task { await Player.shared.play(playable, fromStart: true) }
                }
            }
            Button("Show Details", systemImage: "info.circle", action: details)
            Divider()
            WatchedItems(playable: .episode(episode.id), viewing: Viewing(position: episode.position, played: episode.played))
        }
    }

    /// Its still and its words, which play it.
    private func play(_ at: Double?) -> some View {
        // Under its picture at the largest sizes on an iPhone, where "Episode" broke in two beside it.
        let line = size.isAccessibilitySize && sizeClass != .regular
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8)) : AnyLayout(HStackLayout(spacing: 12))
        return Button {
            Task { await Player.shared.play(playable, fromStart: false) }
        } label: {
            line {
                Artwork(id: still, title: "", symbol: "tv", aspect: 16.0 / 9, radius: 8)
                    .frame(width: sizeClass == .regular ? 200 : 128)
                    .overlay(alignment: .bottom) {
                        if !episode.played, let at, episode.runtime > 0 {
                            Progress(fraction: at / Double(episode.runtime), tint: .white)
                                .padding(.horizontal, 8)
                                .padding(.bottom, 6)
                                .background(alignment: .bottom) {
                                    LinearGradient(colors: [.clear, .black.opacity(0.5)], startPoint: .top, endPoint: .bottom)
                                        .frame(height: 28)
                                }
                                .clipShape(.rect(cornerRadius: 8, style: .continuous))
                                .environment(\.colorScheme, .dark)
                        }
                    }
                    .overlay(alignment: .topTrailing) { if episode.played { WatchedTick().padding(5) } }
                VStack(alignment: .leading, spacing: 3) {
                    if episode.title != "Episode \(episode.number)" {
                        Text("Episode \(episode.number)").font(.caption).foregroundStyle(.secondary).monospacedDigit()
                    }
                    Text(episode.title).font(.subheadline.weight(.medium)).foregroundStyle(.primary)
                        .multilineTextAlignment(.leading).lineLimit(2)
                    Group {
                        if !episode.played, let at, episode.runtime > 0 {
                            Text(timeLeft(Double(episode.runtime) - at))
                        } else if episode.runtime > 0 {
                            Text(length(Double(episode.runtime)))
                        }
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                }
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(.rect)
        }
        .waitsToPlay(over: .episode(episode.id))
        .buttonStyle(.plain)
        .accessibilityHint("Plays this episode")
        .accessibilityAction(named: "Show Details", details)
    }
}

/// One episode's own page on the iPhone: its still from edge to edge with its name over it, which one it is, when it
/// aired and how long it is, Play and Download, then all of what happens in it, its IMDb score, and who made it and
/// its file in Information.
struct EpisodeDetail: View {
    let route: EpisodeRoute
    @Environment(Store.self) private var store
    @State private var abouts = EpisodeAbouts.shared
    @State private var position = ScrollPosition()

    /// As the latest reads have them, so where the person got to moves after playing.
    private var show: Library.Show { store.library?.shows?.first { $0.tvdbId == route.show.tvdbId } ?? route.show }
    private var episode: Episodes.Episode {
        store.episodes[route.show.tvdbId]?.episodes.first { $0.id == route.episode.id } ?? route.episode
    }

    var body: some View {
        let show = self.show, episode = self.episode
        let about = abouts[episode.id]
        let playable = Playable.episode(episode.id, picture: show.picture)
        let resumeAt = resumePoint(Viewing(position: episode.position, played: episode.played))
        let still = episode.still ?? show.backdrop
        let title = about?.title.isEmpty == false ? about?.title ?? episode.title : episode.title
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                let facts = [show.title, episode.season == 0 ? "Special \(episode.number)" : "S\(episode.season), E\(episode.number)",
                             about?.airedDay ?? "",
                             episode.runtime > 0 ? length(Double(episode.runtime)) : "", about?.certification ?? "",
                             about?.file?.qualityNote ?? ""]
                if let still {
                    HeroHeader(backdrop: still, logo: nil, title: title, facts: facts) { buttons(playable, resumeAt) }
                } else {
                    DetailHeader(picture: show.picture, title: title, symbol: "tv", facts: facts) { buttons(playable, resumeAt) }
                }
                if let note = about?.file?.note {
                    LesserNote(text: note).pageMargins()
                }
                let overview = about?.overview.isEmpty == false ? about?.overview ?? "" : episode.overview ?? ""
                if !overview.isEmpty {
                    Overview(text: overview, lines: 8).pageMargins()
                }
                RatingsCard(ratings: about?.shownRatings)
                InfoGrid(rows: about?.information ?? [])
            }
            .padding(.bottom, 40)
        }
        .scrollPosition($position)
        .heroBar(title, hasPicture: still != nil)
        .serverItem()
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu("More", systemImage: "ellipsis") {
                    if resumeAt != nil {
                        Button("Play from Beginning", systemImage: "arrow.counterclockwise") {
                            Task { await Player.shared.play(playable, fromStart: true) }
                        }
                    }
                    WatchedItems(playable: .episode(episode.id), viewing: Viewing(position: episode.position, played: episode.played))
                }
            }
        }
        .task(id: episode.id) {
            await abouts.load(episode.id)
            // tests/phone-screens.py: "scroll:end" shows the foot of the page, its Information, once the server has said it.
            guard Preview.word("scroll") == "end" else { return }
            try? await Task.sleep(for: .seconds(1))
            position.scrollTo(edge: .bottom)
        }
    }

    private func buttons(_ playable: Playable, _ resumeAt: Double?) -> some View {
        HStack(alignment: .top, spacing: 12) {
            PlayButton(playable: playable, resumeAt: resumeAt, duration: Double(episode.runtime))
            DownloadButton(playable: playable, title: episode.title, subtitle: "\(show.title) · S\(episode.season) E\(episode.number)",
                           language: route.language, choices: episode.choices, round: true)
        }
    }
}

extension View {
    /// Set `request` to ask the server what deleting it would remove. The answer is shown, and a yes deletes it. It goes
    /// on the button, menu, row or poster that asks, as the question points at what it is on.
    func deletes(_ request: Binding<Deletable?>) -> some View { modifier(Deletes(request: request)) }

    /// A poster's or a row's menu: `items`, then Delete…, whose question points at the poster.
    func contextMenu(deleting title: Deletable?, @ViewBuilder items: @escaping () -> some View) -> some View {
        modifier(DeletingMenu(title: title, items: items))
    }
}

private struct DeletingMenu<Items: View>: ViewModifier {
    let title: Deletable?
    @ViewBuilder let items: () -> Items
    @State private var deleting: Deletable?

    func body(content: Content) -> some View {
        content
            .contextMenu {
                items()
                if let title {
                    Divider()
                    Button("Delete…", systemImage: "trash", role: .destructive) { deleting = title }
                }
            }
            .deletes($deleting)
            .asksBeforeRemoving()
    }
}

private struct Deletes: ViewModifier {
    @Environment(Store.self) private var store
    @Environment(\.dismiss) private var dismiss
    @Binding var request: Deletable?
    /// What the server was asked about, with what it would delete.
    @State private var question: (title: Deletable, plan: DeletePlan)?
    /// While the server is asked, and while it deletes: Delete… does nothing meanwhile.
    @State private var isBusy = false

    func body(content: Content) -> some View {
        content
            .onChange(of: request) { _, request in if let request { ask(request) } }
            .confirmationDialog("Delete “\(question?.plan.title ?? "")”?",
                                isPresented: Binding(get: { question != nil }, set: { if !$0 { question = nil } }),
                                titleVisibility: .visible, presenting: question) { question in
                Button("Delete", role: .destructive) { delete(question.title, question.plan) }
            } message: { question in
                Text(question.plan.message)
            }
    }

    private func ask(_ title: Deletable) {
        request = nil
        guard !isBusy else { return }
        isBusy = true
        Task {
            do {
                question = (title, try await Helper.call("deletePlan", title.fields, timeout: 60))
            } catch {
                store.alert = error.localizedDescription
            }
            isBusy = false
        }
    }

    private func delete(_ title: Deletable, _ plan: DeletePlan) {
        isBusy = true
        Task {
            do {
                let _: Nothing = try await Helper.call("delete", title.fields.merging(["digest": plan.digest]) { $1 }, timeout: 180)
                dismiss()
            } catch {
                store.alert = changeProblem(error)
            }
            await store.refreshEverything()
            isBusy = false
        }
    }
}
