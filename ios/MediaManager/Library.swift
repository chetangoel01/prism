import SwiftUI

/// Movies or TV shows in the library, as a wall of posters, newest first, picked at the top as the TV app's Library
/// does, and remembered. A poster opens its details.
struct LibraryScreen: View {
    static let segment = "librarySegment"

    enum Kind: String {
        case movies, shows
        var title: String { self == .movies ? "Movies" : "TV Shows" }
        var symbol: String { self == .movies ? "film" : "tv" }
        var product: String { self == .movies ? "Radarr" : "Sonarr" }
    }

    enum Sort: String, CaseIterable {
        case added = "Recently Added", title = "Title", year = "Year", size = "Size"
    }

    @AppStorage(LibraryScreen.segment) private var kind = Kind.movies
    @Environment(Store.self) private var store
    @State private var search = ""
    @State private var sort = Sort.added
    @State private var path = NavigationPath()

    var body: some View {
        NavigationStack(path: $path) {
            ScrollView {
                OfflineNote().padding(.bottom, 8)
                Picker("Library", selection: $kind) {
                    Text(Kind.movies.title).tag(Kind.movies)
                    Text(Kind.shows.title).tag(Kind.shows)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(maxWidth: 400)
                .padding(.horizontal)
                content
            }
            .navigationTitle("Library")
            .searchable(text: $search, placement: .shelf, prompt: kind == .movies ? "Search movies" : "Search TV shows")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu("Sort", systemImage: "arrow.up.arrow.down") {
                        Picker("Sort By", selection: $sort) {
                            ForEach(Sort.allCases, id: \.self) { Text($0.rawValue) }
                        }
                    }
                }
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
            .libraryDestinations()
        }
    }

    private func openPreview() {
        guard path.isEmpty, let number = Preview.number("open"), number > 0 else { return }
        if kind == .movies, let movie = sorted(store.library?.movies ?? []).dropFirst(number - 1).first { path.append(movie) }
        if kind == .shows, let show = sorted(store.library?.shows ?? []).dropFirst(number - 1).first { path.append(show) }
    }

    @ViewBuilder private var content: some View {
        let failed = store.library.map { $0.errors.contains(kind.product.lowercased()) } ?? (store.libraryFailure != nil)
        if kind == .movies {
            let movies = sorted(store.library?.movies ?? [])
            if movies.isEmpty { empty(failed: failed) }
            PosterGrid {
                ForEach(movies) { movie in
                    NavigationLink(value: movie) {
                        PosterCell(picture: movie.picture, title: movie.title, subtitle: movie.year > 0 ? String(movie.year) : "",
                                   symbol: "film", progress: progress(movie), badge: movie.label == "4K" ? "" : movie.label)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.vertical, 8)
        } else {
            let shows = sorted(store.library?.shows ?? [])
            if shows.isEmpty { empty(failed: failed) }
            PosterGrid {
                ForEach(shows) { show in
                    NavigationLink(value: show) {
                        PosterCell(picture: show.picture, title: show.title,
                                   subtitle: show.owned == show.total ? episodeCount(show.total) : "\(show.owned) of \(show.total) Episodes",
                                   symbol: "tv")
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.vertical, 8)
        }
    }

    @ViewBuilder private func empty(failed: Bool) -> some View {
        if !Reach.shared.isOnline, search.isEmpty {
            NothingDownloaded()
        } else if failed {
            EmptyScreen(title: "\(kind.product) Isn’t Answering", symbol: "exclamationmark.triangle",
                        message: store.libraryFailure ?? "Check it in Server.")
        } else if store.library == nil {
            ProgressView().frame(maxWidth: .infinity, minHeight: 300)
        } else if !search.isEmpty {
            ContentUnavailableView.search(text: search)
        } else {
            EmptyScreen(title: kind == .movies ? "No Movies Yet" : "No TV Shows Yet", symbol: kind.symbol,
                        message: "Request one, and it shows here once it has downloaded.")
        }
    }

    private func progress(_ movie: Library.Movie) -> Double? {
        guard let at = resumeAt(movie.viewing, .movie(movie.tmdbId)), movie.runtime > 0 else { return nil }
        return at / Double(movie.runtime * 60)
    }

    private func matches(_ title: String, _ year: Int, _ genres: [String]) -> Bool {
        search.isEmpty || title.localizedStandardContains(search) || String(year) == search
            || genres.contains { $0.localizedStandardContains(search) }
    }

    private func sorted(_ movies: [Library.Movie]) -> [Library.Movie] {
        let found = movies.filter { matches($0.title, $0.year, $0.genres) && store.isShown($0) }
        return switch sort {
        case .added: found.sorted { ($0.added ?? 0) > ($1.added ?? 0) }
        case .title: found.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        case .year: found.sorted { $0.year > $1.year }
        case .size: found.sorted { $0.size > $1.size }
        }
    }

    private func sorted(_ shows: [Library.Show]) -> [Library.Show] {
        let found = shows.filter { matches($0.title, $0.year, $0.genres) && store.isShown($0) }
        return switch sort {
        case .added: found.sorted { ($0.added ?? 0) > ($1.added ?? 0) }
        case .title: found.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        case .year: found.sorted { $0.year > $1.year }
        case .size: found.sorted { $0.size > $1.size }
        }
    }
}

func episodeCount(_ count: Int) -> String { count == 1 ? "1 Episode" : "\(count) Episodes" }

extension View {
    /// The pages a poster opens, wherever it is: on the iPad's tabs, the Mac's pages. Only the iPad opens Discover's
    /// titles on its tabs' stacks; the phone opens them in a sheet.
    func libraryDestinations() -> some View {
        navigationDestination(for: Library.Movie.self) { MovieDestination(movie: $0) }
            .navigationDestination(for: Library.Show.self) { ShowDestination(show: $0) }
            .navigationDestination(for: BookLibrary.Book.self) { BookDestination(book: $0) }
            .navigationDestination(for: SearchResults.Title.self) { TitleDestination(title: $0) }
    }
}

private struct MovieDestination: View {
    let movie: Library.Movie
    @Environment(Pad.self) private var pad: Pad?

    var body: some View {
        if pad != nil { PadMovie(movie: movie) } else { MovieDetail(movie: movie) }
    }
}

private struct ShowDestination: View {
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
            let line = facts.filter { !$0.isEmpty }.joined(separator: " · ")
            if !line.isEmpty {
                Text(line).font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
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
    /// The logo is still being asked for: neither it nor the title shows yet.
    var asking = false
    @ViewBuilder var buttons: () -> Buttons
    @Environment(\.horizontalSizeClass) private var size
    /// The logo has loaded, or there is none: until then the title waits, so it doesn't flash before the logo.
    @State private var settled = false

    private var wide: String { "wide:" + backdrop }

    var body: some View {
        VStack(spacing: 14) {
            Color.clear
                .aspectRatio(size == .regular ? 16.0 / 9 : 4.0 / 3, contentMode: .fit)
                .frame(maxWidth: .infinity, maxHeight: 640)
                .overlay {
                    if let image = Pictures.shared.images[wide] {
                        Image(uiImage: image).resizable().scaledToFill().transition(.opacity)
                    }
                }
                .clipped()
                // Under the logo, so a white one reads on a light picture.
                .overlay(alignment: .bottom) {
                    LinearGradient(colors: [.clear, .black.opacity(0.6)], startPoint: .top, endPoint: .bottom).frame(height: 220)
                }
                .mask {
                    LinearGradient(stops: [.init(color: .black, location: 0.86), .init(color: .clear, location: 1)],
                                   startPoint: .top, endPoint: .bottom)
                }
                .background(.quaternary.opacity(Pictures.shared.images[wide] == nil ? 1 : 0))
                .stretchesOnPull()
                .overlay(alignment: .bottom) { mark.padding(.horizontal, 32).padding(.bottom, 44) }
                .animation(.smooth, value: Pictures.shared.images[wide] != nil)
                .animation(.smooth, value: settled)
                .animation(.smooth, value: logo.flatMap { Pictures.shared.images[$0] } != nil)
                .accessibilityHidden(true)
            let line = facts.filter { !$0.isEmpty }.joined(separator: " · ")
            if !line.isEmpty {
                Text(line).font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center).padding(.horizontal, 20)
            }
            buttons()
                .padding(.horizontal, 20)
                .frame(maxWidth: 560)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(title)
        .task(id: backdrop) { await Pictures.shared.load(wide) }
        .task(id: [logo ?? "", String(asking)]) {
            settled = false
            if let logo { await Pictures.shared.load(logo) }
            settled = !asking
        }
    }

    @ViewBuilder private var mark: some View {
        if let image = logo.flatMap({ Pictures.shared.images[$0] }) {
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

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline)
            .foregroundStyle(Color(.systemBackground))
            .frame(maxWidth: .infinity, minHeight: 50)
            .background(Color.primary, in: .capsule)
            .contentShape(.capsule)
            .opacity(isEnabled ? (configuration.isPressed ? 0.8 : 1) : 0.4)
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .animation(.smooth(duration: 0.2), value: configuration.isPressed)
    }
}

/// The picture, blurred and faded into the page, behind a details page's header.
struct Backdrop: View {
    let picture: String?
    var stretches = true

    var body: some View {
        if let image = picture.flatMap({ Pictures.shared.images[$0] }) {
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
    let about: TitleAbout?
    /// Off where the trailer already has a button of its own.
    var showsTrailer = true
    @Environment(\.openURL) private var openURL

    var body: some View {
        if let about {
            let sources = RatingSource.all(about.shownRatings)
            let trailer = showsTrailer ? about.trailerURL : nil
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
                                    Image(systemName: "play.rectangle.fill").font(.title3).foregroundStyle(.red).frame(width: 36)
                                    Text("Trailer").font(.body.weight(.semibold))
                                    Spacer()
                                    Image(systemName: "chevron.forward").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
                                }
                                .padding(.horizontal, 16)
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
                .padding(.horizontal)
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
            .padding(.horizontal)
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

    /// Offline, only for what is on this phone.
    var body: some View {
        if Reach.shared.isOnline || Downloaded.shared.title(for: playable) != nil { button }
    }

    private var button: some View {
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
                    Progress(fraction: resumeAt / duration).frame(width: 80)
                    Text(length(duration - resumeAt) + " left").font(.caption).foregroundStyle(.secondary).monospacedDigit()
                }
            }
        }
    }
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
                let play = VStack(spacing: 18) {
                    RatingsLine(about: about)
                    if store.isShown(movie) {
                        HStack(alignment: .top, spacing: 12) {
                            PlayButton(playable: .movie(movie.tmdbId, picture: movie.picture),
                                       resumeAt: resumeAt(movie.viewing, .movie(movie.tmdbId)), duration: Double(movie.runtime * 60))
                            DownloadButton(playable: .movie(movie.tmdbId, picture: movie.picture), title: movie.title,
                                           subtitle: movie.year > 0 ? String(movie.year) : "", choices: movie.choices, round: true)
                        }
                    } else {
                        NotOnThisDevice()
                    }
                }
                if let backdrop = movie.backdrop {
                    HeroHeader(backdrop: backdrop, logo: store.movieLogos[movie.tmdbId] ?? nil, title: movie.title, facts: facts,
                               asking: !askedForLogo && store.movieLogos[movie.tmdbId] == nil) { play }
                        .task { await store.loadLogo(movie.tmdbId); askedForLogo = true }
                } else {
                    DetailHeader(picture: movie.picture, title: movie.title, symbol: "film", facts: facts) { play }
                }
                if !movie.overview.isEmpty {
                    Text(movie.overview).font(.body).padding(.horizontal)
                }
                RatingsCard(about: about)
                InfoGrid(rows: [("Quality", quality), ("Size", movie.size > 0 ? fileSize(movie.size) : ""),
                                ("Video", [movie.video?.resolution, movie.video?.range, movie.video?.codec].compactMap(\.self)
                                    .filter { !$0.isEmpty }.joined(separator: " · ")),
                                ("Audio", [movie.audio?.codec, movie.audio?.channels].compactMap(\.self).filter { !$0.isEmpty }
                                    .joined(separator: " · ")),
                                ((movie.audio?.languages.count ?? 0) == 1 ? "Language" : "Languages", languageNames(movie.audio?.languages ?? [])),
                                ("Subtitles", languageNames(movie.subtitles)),
                                ("Genres", movie.genres.joined(separator: ", ")),
                                ("Added", movie.added.map { Date(timeIntervalSince1970: $0).formatted(date: .abbreviated, time: .omitted) } ?? "")])
            }
            .padding(.bottom, 40)
        }
        .heroBar(movie.title, hasPicture: movie.backdrop != nil)
        .serverItem()
        .task(id: movie.tmdbId) { await abouts.load("movie", movie.tmdbId) }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                if Reach.shared.isOnline || resumeAt(movie.viewing, .movie(movie.tmdbId)) != nil {
                    Menu("More", systemImage: "ellipsis") {
                        if resumeAt(movie.viewing, .movie(movie.tmdbId)) != nil {
                            Button("Play from Beginning", systemImage: "arrow.counterclockwise") {
                                Task { await Player.shared.play(.movie(movie.tmdbId, picture: movie.picture), fromStart: true) }
                            }
                        }
                        if Reach.shared.isOnline {
                            Button("Delete…", systemImage: "trash", role: .destructive) { deleting = .movie(tmdb: movie.tmdbId) }
                        }
                    }
                }
            }
        }
        .deletes($deleting)
    }
}

struct ShowDetail: View {
    let show: Library.Show
    @Environment(Store.self) private var store
    @State private var season: Int?
    @State private var deleting: Deletable?
    @State private var abouts = Abouts.shared
    @State private var position = ScrollPosition()

    private var current: Library.Show { store.library?.shows?.first { $0.tvdbId == show.tvdbId } ?? show }
    private var episodes: Episodes? { store.episodes[show.tvdbId] }
    /// Offline, the one up next where it is downloaded, else the first downloaded the person hasn't watched.
    private var next: Episodes.Episode? {
        let list = episodes?.episodes.filter { store.isShown($0) } ?? []
        return list.first { $0.id == episodes?.next } ?? (Reach.shared.isOnline ? nil : list.first { !$0.played } ?? list.first)
    }

    var body: some View {
        let show = current
        let shown = season ?? next?.season ?? show.seasons.first(where: { $0.number > 0 && $0.owned > 0 })?.number ?? show.seasons.first?.number ?? 1
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                let facts = [show.year > 0 ? String(show.year) : "", show.status.capitalized, show.genres.prefix(2).joined(separator: ", ")]
                let about = show.tmdbId.flatMap { abouts["tv", $0] }
                let top = VStack(spacing: 18) {
                    RatingsLine(about: about)
                    play(show)
                }
                if let backdrop = show.backdrop {
                    HeroHeader(backdrop: backdrop, logo: show.logo, title: show.title, facts: facts) { top }
                } else {
                    DetailHeader(picture: show.picture, title: show.title, symbol: "tv", facts: facts) { top }
                }
                if !show.overview.isEmpty {
                    Text(show.overview).font(.body).padding(.horizontal)
                }
                RatingsCard(about: about)
                VStack(alignment: .leading, spacing: 4) {
                    Menu {
                        Picker("Season", selection: Binding(get: { shown }, set: { season = $0 })) {
                            ForEach(show.seasons.filter { season in
                                Reach.shared.isOnline || episodes?.episodes.contains { $0.season == season.number && store.isShown($0) } == true
                            }) { season in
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
                    if let row = show.seasons.first(where: { $0.number == shown }) {
                        Text([row.owned == row.total ? episodeCount(row.total) : "\(row.owned) of \(row.total) Episodes",
                              row.size > 0 ? fileSize(row.size) : ""].filter { !$0.isEmpty }.joined(separator: " · "))
                            .font(.subheadline).foregroundStyle(.secondary)
                    }
                }
                .padding(.horizontal)
                .id("episodes")
                LazyVStack(spacing: 0) {
                    let list = episodes?.episodes.filter { $0.season == shown && store.isShown($0) } ?? []
                    ForEach(list) { episode in
                        EpisodeRow(episode: episode, picture: show.picture, backdrop: show.backdrop, show: show.title,
                                   language: episodes?.show.map(Player.shared.rememberedAudio) ?? "")
                    }
                }
                InfoGrid(rows: [("Episodes", show.owned == show.total ? episodeCount(show.total) : "\(show.owned) of \(show.total)"),
                                ("Size", show.size > 0 ? fileSize(show.size) : ""), ("Status", show.status.capitalized),
                                ("Genres", show.genres.joined(separator: ", "))])
            }
            .padding(.bottom, 40)
        }
        .scrollPosition($position)
        .heroBar(show.title, hasPicture: show.backdrop != nil)
        .serverItem()
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                if Reach.shared.isOnline {
                    Menu("More", systemImage: "ellipsis") {
                        Button("Delete…", systemImage: "trash", role: .destructive) { deleting = .show(tvdb: show.tvdbId) }
                    }
                }
            }
        }
        .task {
            await store.loadEpisodes(show)
            // tests/phone-screens.py: "page:episodes" shows the page from its episodes down, the season below the back button.
            if Preview.word("page") == "episodes" {
                try? await Task.sleep(for: .seconds(1))
                position.scrollTo(id: "episodes", anchor: UnitPoint(x: 0.5, y: 0.15))
            }
        }
        .task(id: show.tmdbId) { if let id = show.tmdbId { await abouts.load("tv", id) } }
        .deletes($deleting)
    }

    /// The episode up next, or a spinner until Jellyfin's list arrives.
    @ViewBuilder private func play(_ show: Library.Show) -> some View {
        if let next {
            PlayButton(playable: .episode(next.id, picture: show.picture), name: "S\(next.season) E\(next.number)",
                       resumeAt: resumeAt(Viewing(position: next.position, played: next.played), .episode(next.id)),
                       duration: Double(next.runtime))
        } else if episodes == nil, show.owned > 0, Reach.shared.isOnline {
            ProgressView().frame(height: 50)
        } else if !Reach.shared.isOnline {
            NotOnThisDevice()
        }
    }
}

/// One episode Jellyfin has, as the TV app lists them: its own still at 16:9 with how far the person got along the
/// bottom, then its number, name and length. A tap plays it; the button at its end downloads it.
private struct EpisodeRow: View {
    let episode: Episodes.Episode
    let picture: String?
    /// The show's backdrop, for an episode with no still of its own.
    let backdrop: String?
    /// The show's title, and the audio language last picked in it.
    let show, language: String
    @Environment(\.horizontalSizeClass) private var sizeClass

    /// The same key as the page's header, so a backdrop standing in is the one already loaded.
    private var still: String? { episode.still ?? backdrop.map { "wide:" + $0 } ?? picture }

    var body: some View {
        HStack(spacing: 8) {
            play
            DownloadButton(playable: .episode(episode.id, picture: picture), title: episode.title,
                           subtitle: "\(show) · S\(episode.season) E\(episode.number)", language: language,
                           choices: episode.choices)
        }
        .padding(.horizontal)
        .padding(.vertical, 8)
    }

    private var play: some View {
        let at = resumeAt(Viewing(position: episode.position, played: episode.played), .episode(episode.id))
        return Button {
            Task { await Player.shared.play(.episode(episode.id, picture: picture), fromStart: false) }
        } label: {
            HStack(spacing: 12) {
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
                VStack(alignment: .leading, spacing: 3) {
                    if episode.title != "Episode \(episode.number)" {
                        Text("Episode \(episode.number)").font(.caption).foregroundStyle(.secondary).monospacedDigit()
                    }
                    Text(episode.title).font(.subheadline.weight(.medium)).foregroundStyle(.primary)
                        .multilineTextAlignment(.leading).lineLimit(2)
                    Group {
                        if episode.played {
                            Label("Watched", systemImage: "checkmark").labelStyle(.titleAndIcon)
                        } else if let at, episode.runtime > 0 {
                            Text(length(Double(episode.runtime) - at) + " left")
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
            .contentShape(.rect)
        }
        .waitsToPlay(over: .episode(episode.id))
        .buttonStyle(.plain)
        .accessibilityHint("Plays this episode")
    }
}

extension View {
    /// Set `request` to ask the server what deleting it would remove. The answer is shown, and a yes deletes it.
    func deletes(_ request: Binding<Deletable?>) -> some View { modifier(Deletes(request: request)) }
}

private struct Deletes: ViewModifier {
    @Environment(Store.self) private var store
    @Environment(\.dismiss) private var dismiss
    @Binding var request: Deletable?
    @State private var plan: DeletePlan?
    @State private var isDeleting = false

    func body(content: Content) -> some View {
        content
            .task(id: request) {
                guard let request else { return }
                do {
                    plan = try await Helper.call("deletePlan", request.fields, timeout: 60)
                } catch {
                    store.alert = error.localizedDescription
                    self.request = nil
                }
            }
            .confirmationDialog("Delete “\(plan?.title ?? "")”?", isPresented: Binding(get: { plan != nil }, set: { if !$0 { plan = nil } }),
                                titleVisibility: .visible, presenting: plan) { plan in
                Button("Delete", role: .destructive) {
                    if let request { delete(request, plan) }
                }
            } message: { plan in
                Text(plan.message)
            }
            .onChange(of: plan == nil) { _, closed in
                if closed, !isDeleting { request = nil }
            }
    }

    private func delete(_ request: Deletable, _ plan: DeletePlan) {
        isDeleting = true
        Task {
            do {
                let _: Nothing = try await Helper.call("delete", request.fields.merging(["digest": plan.digest]) { $1 }, timeout: 180)
                dismiss()
            } catch {
                store.alert = changeProblem(error)
            }
            await store.refreshEverything()
            (self.request, isDeleting) = (nil, false)
        }
    }
}
