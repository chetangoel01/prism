import SwiftUI

// A movie's or a show's own page, pushed on the window's stack over the screen it was opened from: its backdrop
// filling the top under the toolbar, one line of facts, the scores, the overview, Play and a "…" menu; then a show's
// episodes, More Like This, and the file's details at the foot. A title to ask for has the same page, with Request
// (RequestPage.swift).

/// A title's own page on the window's stack: a movie or a show in the library, by its Radarr or Sonarr ID, or one to
/// ask for, as Discover lists it.
enum TitleLink: Hashable {
    case movie(Int), show(Int), request(SearchResults.Title)
}

/// The library as last read, shared by Home, Movies, TV Shows and the title pages, so each shows it at once.
@Observable final class LibraryStore {
    static let shared = LibraryStore()
    private(set) var library: Library?
    /// Why the last read failed. A list read before stays.
    private(set) var failure: String?
    /// When Radarr and Sonarr last answered, for a list kept while one does not.
    private(set) var answered: [String: Date] = [:]

    /// What the last read was for (a refresh, something that stopped playing) and when it answered.
    @ObservationIgnored private var lastRead: (reason: [Int], at: Date)?

    /// As last read, kept on this Mac, so it shows at once and offline.
    init() { library = Remembered.value("library") }

    /// Reads the library, unless it was read for the same reason less than `seconds` ago. A list that didn't change
    /// isn't set again, so the screens showing it aren't drawn again.
    func load(for reason: [Int] = [], unlessReadIn seconds: TimeInterval = 0) async {
        if seconds > 0, let lastRead, lastRead.reason == reason, -lastRead.at.timeIntervalSinceNow < seconds { return }
        do {
            let new: Library = try await Helper.call("library", timeout: 40)
            // An app that did not answer keeps its last list, marked as old.
            let next = Library(movies: new.movies ?? library?.movies, shows: new.shows ?? library?.shows, errors: new.errors)
            if next != library {
                // The list kept from the last launch is replaced without moving its posters: nobody was looking yet.
                var transaction = Transaction()
                transaction.disablesAnimations = library != nil && lastRead == nil
                withTransaction(transaction) { library = next }
            }
            lastRead = (reason, .now)
            for source in ["radarr", "sonarr"] where !new.errors.contains(source) { answered[source] = .now }
            failure = nil
        } catch where !(error is CancellationError) {
            failure = error.localizedDescription
        } catch {}
    }
}

/// The episode up next, or the first one when the show hasn't been started. Offline, of those on this Mac: the next
/// one, else the first not watched, else the first.
func nextEpisode(of show: Library.Show) async throws -> Episodes.Episode? {
    let list: Episodes = try await Helper.call("episodes", ["tvdb": show.tvdbId], timeout: 40)
    let episodes = list.episodes.filter(Downloaded.shared.isShown)
    if !Reach.shared.isOnline { return episodes.first { $0.id == list.next } ?? episodes.first { !$0.played } ?? episodes.first }
    return episodes.first { $0.id == list.next } ?? episodes.first { $0.season > 0 } ?? episodes.first
}

/// The page for a title as the library has it now, so it follows a new read, such as where the person got to. A title
/// deleted from its page leaves the stack. One Discover lists as in the library opens its library page.
struct TitlePage: View {
    let page: TitleLink
    @Environment(Store.self) private var store

    var body: some View {
        let library = LibraryStore.shared.library
        let asked = page.request
        let owned = asked.flatMap { $0.status == 5 ? $0 : nil }
        let movie = page.movie.flatMap { id in library?.movies?.first { $0.id == id } }
            ?? owned.flatMap { title in title.type == "movie" ? library?.movies?.first { $0.tmdbId == title.id } : nil }
        let show = page.show.flatMap { id in library?.shows?.first { $0.id == id } }
            ?? owned.flatMap { title in title.type == "tv" ? library?.shows?.first { $0.tmdbId == title.id } : nil }
        Group {
            if let movie {
                MoviePage(movie: movie)
            } else if let show {
                ShowPage(show: show).id(show.id)
            } else if let asked {
                RequestPage(title: asked).id(asked)
            } else if library == nil {
                Placeholder(isLoading: LibraryStore.shared.failure == nil, failure: LibraryStore.shared.failure)
            } else {
                ContentUnavailableView("No Longer in Your Library", systemImage: page.movie == nil ? "tv" : "film")
            }
        }
        .task(id: [store.reloads, Player.shared.reported]) { await LibraryStore.shared.load() }
        .onChange(of: asked == nil && library != nil && movie == nil && show == nil) { _, gone in
            if gone, !store.pages.isEmpty { store.pages.removeLast() }
        }
    }
}

private extension TitleLink {
    var movie: Int? { if case .movie(let id) = self { id } else { nil } }
    var show: Int? { if case .show(let id) = self { id } else { nil } }
    var request: SearchResults.Title? { if case .request(let title) = self { title } else { nil } }
}

// MARK: Movie

private struct MoviePage: View {
    let movie: Library.Movie
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openURL) private var openURL
    @State private var abouts = Abouts.shared
    @State private var logos = MovieLogos.shared
    @State private var deleting: Deletable?

    private var playable: Playable { .movie(movie.tmdbId, picture: movie.picture) }
    private var resumeAt: Double? { MediaManager.resumeAt(movie.viewing, playable) }

    var body: some View {
        let about = abouts["movie", movie.tmdbId]
        TitleScroll { height in
            Hero(backdrop: movie.backdrop ?? about?.backdrop, height: height, bottom: 24) {
                HeroMark(logo: logos.found[movie.tmdbId] ?? nil, asking: !logos.asked.contains(movie.tmdbId), title: movie.title,
                         width: 360, height: 140)
                FactsLine(parts: [movie.year > 0 ? String(movie.year) : "", movie.genres.first ?? "", runtime(movie.runtime),
                                  movie.certification, movie.qualityNote,
                                  Downloaded.shared.state(of: playable) == .kept ? "On This Mac" : ""])
                if let ratings = about?.shownRatings, ratings.hasScores { PlainRatings(ratings: ratings).padding(.top, 10) }
                if !movie.overview.isEmpty { Overview(text: movie.overview).padding(.top, 14) }
                // Offline, only a movie on this Mac plays; the rest of the page stays as last read.
                if Downloaded.shared.isShown(movie) {
                    HStack(spacing: 12) {
                        Button { play(fromStart: false) } label: {
                            PlayLabel(title: resumeAt == nil ? "Play" : "Resume",
                                      left: resumeAt.map { timeLeft(Double(movie.runtime * 60) - $0) } ?? "")
                                .waitsToPlay(playable)
                        }
                        .buttonStyle(PrimaryButton())
                        .disabled(Player.shared.isBusy(besides: playable))
                        MoreMenu {
                            if resumeAt != nil { Button("Play from Beginning", systemImage: "arrow.counterclockwise") { play(fromStart: true) } }
                            if let trailer = about?.trailerURL { Button("Trailer", systemImage: "play.rectangle") { openURL(trailer) } }
                            Divider()
                            DownloadItems(playable: playable, title: movie.title, subtitle: movie.year > 0 ? String(movie.year) : "",
                                          choices: movie.choices)
                            if Reach.shared.isOnline {
                                Divider()
                                Button("Delete…", systemImage: "trash", role: .destructive) { deleting = .movie(tmdb: movie.tmdbId) }
                            }
                        }
                    }
                    .padding(.top, 26)
                } else {
                    NotOnThisMac().padding(.top, 26)
                }
            }
            MoreLikeThis(titles: about?.more ?? [])
            Information(rows: information)
        }
        .navigationTitle(movie.title)
        .deletes($deleting)
        .task(id: movie.tmdbId) { await abouts.load("movie", movie.tmdbId) }
        .task(id: movie.tmdbId) { await logos.load(movie.tmdbId) }
        .task {
            // tests/screens.py: "delete:ask" asks to delete it, as Delete… in the "…" menu does; "delete:yes" deletes it.
            guard Preview.word("delete") != nil else { return }
            try? await Task.sleep(for: .seconds(2))
            deleting = .movie(tmdb: movie.tmdbId)
        }
    }

    private func play(fromStart: Bool) {
        Task { await Player.shared.play(playable, fromStart: fromStart, opening: openWindow) }
    }

    private var information: [(String, String)] {
        // "4K Blu-ray" from Radarr's "Bluray-2160p".
        let source = movie.quality.split(separator: "-").first.map(String.init) ?? ""
        let name = ["Bluray": "Blu-ray", "WEBDL": "Web", "WEBRip": "Web", "HDTV": "TV", "Remux": "Remux", "DVD": "DVD"][source] ?? ""
        let joined = { (parts: [String]) in parts.filter { !$0.isEmpty }.joined(separator: " · ") }
        return [
            ("Quality", joined([movie.label, name])),
            ("Video", movie.video.map { joined([$0.resolution, $0.range, $0.codec]) } ?? ""),
            ("Audio", movie.audio.map { joined([$0.codec, $0.channels]) } ?? ""),
            ((movie.audio?.languages.count ?? 0) == 1 ? "Language" : "Languages", languageNames(movie.audio?.languages ?? [])),
            ("Subtitles", languageNames(movie.subtitles)),
            ("Size", movie.size > 0 ? fileSize(movie.size) : ""),
            ("Added", movie.added.map { Date(timeIntervalSince1970: $0).formatted(.dateTime.month().day().year()) } ?? ""),
        ]
    }
}

// MARK: Show

/// The `episodes` reply as Player.swift reads it, with what a download of each episode can be beside it.
nonisolated private struct ShowEpisodes: Decodable {
    let all: Episodes
    let choices: [String: [DownloadChoice]]

    init(from decoder: any Decoder) throws {
        struct Row: Decodable {
            let id: String
            let choices: [DownloadChoice]
        }
        struct Rows: Decodable { let episodes: [Row] }
        all = try Episodes(from: decoder)
        choices = Dictionary(try Rows(from: decoder).episodes.map { ($0.id, $0.choices) }) { $1 }
    }
}

private struct ShowPage: View {
    let show: Library.Show
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openURL) private var openURL
    @State private var abouts = Abouts.shared
    @State private var reply: ShowEpisodes?
    /// The season whose episodes are on show; until the person picks one, the next episode's.
    @State private var picked: Int? = Preview.number("season")
    @State private var deleting: Deletable?

    init(show: Library.Show) {
        self.show = show
        // The episodes that came with Home's reply, so the page opens with them in place.
        _reply = State(initialValue: Screens.shared.peek("episodes", ["tvdb": show.tvdbId]))
    }

    /// Offline, only those on this Mac, and the next of them: else the first not watched, else the first.
    private var episodes: [Episodes.Episode] { (reply?.all.episodes ?? []).filter(Downloaded.shared.isShown) }
    private var next: Episodes.Episode? {
        episodes.first { $0.id == reply?.all.next } ?? (Reach.shared.isOnline ? nil : episodes.first { !$0.played } ?? episodes.first)
    }
    /// In the order Jellyfin lists them: the specials last.
    private var seasons: [Int] { episodes.reduce(into: []) { if !$0.contains($1.season) { $0.append($1.season) } } }
    private var season: Int? { picked.flatMap { seasons.contains($0) ? $0 : nil } ?? next?.season ?? seasons.first }
    private var language: String { reply?.all.show.map(Player.shared.rememberedAudio) ?? "" }

    var body: some View {
        let about = show.tmdbId.flatMap { abouts["tv", $0] }
        let seasonCount = show.seasons.count { $0.number > 0 }
        TitleScroll(below: 300) { height in
            Hero(backdrop: show.backdrop ?? about?.backdrop, height: height, bottom: 24) {
                HeroMark(logo: show.logo, asking: false, title: show.title, width: 360, height: 140)
                FactsLine(parts: [show.year > 0 ? String(show.year) : "", show.genres.first ?? "", about?.certification ?? "",
                                  seasonCount == 0 ? "" : seasonCount == 1 ? "1 season" : "\(seasonCount) seasons"])
                if let ratings = about?.shownRatings, ratings.hasScores { PlainRatings(ratings: ratings).padding(.top, 10) }
                if !show.overview.isEmpty { Overview(text: show.overview).padding(.top, 14) }
                HStack(spacing: 12) {
                    if let next {
                        let resumeAt = resumeAt(next)
                        Button { play(next, fromStart: false) } label: {
                            PlayLabel(title: (resumeAt == nil ? "Play" : "Resume") + " S\(next.season) E\(next.number)",
                                      left: resumeAt.map { timeLeft(Double(next.runtime) - $0) } ?? "")
                                .waitsToPlay(.episode(next.id))
                        }
                        .buttonStyle(PrimaryButton())
                        .disabled(Player.shared.isBusy(besides: .episode(next.id)))
                    } else if reply == nil, show.owned > 0, Reach.shared.isOnline {
                        Button {} label: { PlayLabel(title: "Play") }.buttonStyle(PrimaryButton()).disabled(true)
                    } else if !Reach.shared.isOnline, episodes.isEmpty {
                        NotOnThisMac()
                    }
                    if Reach.shared.isOnline || !episodes.isEmpty {
                        MoreMenu {
                            if let next, resumeAt(next) != nil {
                                Button("Play S\(next.season) E\(next.number) from Beginning", systemImage: "arrow.counterclockwise") {
                                    play(next, fromStart: true)
                                }
                            }
                            if let trailer = about?.trailerURL { Button("Trailer", systemImage: "play.rectangle") { openURL(trailer) } }
                            Divider()
                            if let season { seasonDownloads(season) }
                            if Reach.shared.isOnline {
                                Divider()
                                Button("Delete…", systemImage: "trash", role: .destructive) { deleting = .show(tvdb: show.tvdbId) }
                            }
                        }
                    }
                }
                .padding(.top, 26)
            }
            if let season { episodeRow(season) }
            MoreLikeThis(titles: about?.more ?? [])
            Information(rows: [
                ("Status", show.status.capitalized),
                ("Network", about?.networks.joined(separator: ", ") ?? ""),
                ("Episodes", show.owned == show.total ? "\(show.total)" : "\(show.owned) of \(show.total)"),
                ("Size", show.size > 0 ? fileSize(show.size) : ""),
                ("Added", show.added.map { Date(timeIntervalSince1970: $0).formatted(.dateTime.month().day().year()) } ?? ""),
            ])
        }
        .navigationTitle(show.title)
        .deletes($deleting)
        .task(id: show.tmdbId) { if let id = show.tmdbId { await abouts.load("tv", id) } }
        // Again once an episode stops, for where the person got to.
        .task(id: Player.shared.reported) {
            if let fresh: ShowEpisodes = try? await Helper.call("episodes", ["tvdb": show.tvdbId], timeout: 40) { reply = fresh }
        }
    }

    private func name(_ season: Int) -> String { season == 0 ? "Specials" : "Season \(season)" }

    private func resumeAt(_ episode: Episodes.Episode) -> Double? {
        MediaManager.resumeAt(Viewing(position: episode.position, played: episode.played), .episode(episode.id))
    }

    /// The season's episodes in a row under a menu of the seasons, or under its name when there is only one.
    private func episodeRow(_ season: Int) -> some View {
        Shelf {
            if seasons.count > 1 {
                Menu {
                    Picker("Season", selection: Binding(get: { season }, set: { picked = $0 })) {
                        ForEach(seasons, id: \.self) { Text(name($0)).tag($0) }
                    }
                    .pickerStyle(.inline)
                } label: {
                    HStack(spacing: 6) {
                        Text(name(season)).font(.system(size: 17, weight: .bold))
                        Image(systemName: "chevron.down").font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary)
                    }
                    .contentShape(.rect)
                }
                .menuStyle(.button)
                .buttonStyle(.plain)
                .menuIndicator(.hidden)
                .fixedSize()
            } else {
                SectionHeader(name(season))
            }
        } content: {
            ForEach(episodes.filter { $0.season == season }) { episode in
                EpisodeCard(episode: episode, show: show, language: language, choices: reply?.choices[episode.id] ?? [])
            }
        }
    }

    /// Download the season's episodes not yet on this Mac, each in the size Settings picks (else the one that suits
    /// this Mac), or remove those that are.
    @ViewBuilder private func seasonDownloads(_ season: Int) -> some View {
        let downloads = Downloaded.shared
        let list = episodes.filter { $0.season == season }.map { ($0, Playable.episode($0.id, picture: show.picture)) }
        let missing = list.filter { downloads.state(of: $0.1) == .none && !(reply?.choices[$0.0.id] ?? []).isEmpty }
        let kept = list.compactMap { downloads.title(for: $0.1) }
        if !missing.isEmpty, Reach.shared.isOnline {
            Button("Download \(name(season))", systemImage: "arrow.down.circle") {
                for (episode, playable) in missing {
                    let choices = reply?.choices[episode.id] ?? []
                    downloads.download(playable, title: episode.title, subtitle: "\(show.title) · S\(episode.season) E\(episode.number)",
                                       language: language, height: (DownloadChoice.picked(of: choices) ?? DownloadChoice.best(of: choices))?.height ?? 0)
                }
            }
        }
        if !kept.isEmpty {
            Button("Remove \(name(season)) Download", systemImage: "minus.circle") { kept.forEach(downloads.remove) }
        }
    }

    private func play(_ episode: Episodes.Episode, fromStart: Bool) {
        Task { await Player.shared.play(.episode(episode.id, picture: show.picture), fromStart: fromStart, opening: openWindow) }
    }
}

/// An episode in its season's row: its still with how far the person got across the foot, then which one it is and what
/// is left, its name and what happens. A click plays it.
private struct EpisodeCard: View {
    let episode: Episodes.Episode
    let show: Library.Show
    let language: String
    let choices: [DownloadChoice]
    @Environment(\.openWindow) private var openWindow
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovered = false

    static let width: CGFloat = 268

    private var playable: Playable { .episode(episode.id, picture: show.picture) }
    private var resumeAt: Double? { MediaManager.resumeAt(Viewing(position: episode.position, played: episode.played), playable) }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        let isKept = Downloaded.shared.state(of: playable) == .kept
        Button { play(fromStart: false) } label: {
            VStack(alignment: .leading, spacing: 0) {
                WideImage(id: episode.still ?? show.backdrop.map { "wide:" + $0 } ?? show.picture)
                    .aspectRatio(16.0 / 9, contentMode: .fit)
                    .overlay(alignment: .bottom) {
                        // Watched: the whole bar, dimmed. Part way: how far.
                        if episode.played || (resumeAt != nil && episode.runtime > 0) {
                            ThinBar(value: episode.played ? 1 : max((resumeAt ?? 0) / Double(episode.runtime), 0.02))
                                .opacity(episode.played ? 0.5 : 1)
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
                HStack(spacing: 5) {
                    Text(["\(episode.season == 0 ? "Special" : "Episode") \(episode.number)",
                          resumeAt.map { timeLeft(Double(episode.runtime) - $0) } ?? runtime(episode.runtime / 60)]
                        .filter { !$0.isEmpty }.joined(separator: " · "))
                        .monospacedDigit()
                    if isKept { Image(systemName: "laptopcomputer").accessibilityLabel("On This Mac").help("On This Mac") }
                }
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .padding(.top, 10)
                Text(episode.title).font(.system(size: 14, weight: .semibold)).lineLimit(1).padding(.top, 2)
                if let overview = episode.overview, !overview.isEmpty {
                    Text(overview).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(2, reservesSpace: true).padding(.top, 3)
                }
            }
            .frame(width: Self.width, alignment: .leading)
            .contentShape(.rect)
        }
        .buttonStyle(Pressable())
        .disabled(Player.shared.isBusy(besides: playable))
        .onHover { isHovered = $0 }
        .animation(Motion.hover, value: isHovered)
        .help(episode.title)
        .accessibilityElement(children: .combine)
        .accessibilityHint("Plays")
        .contextMenu {
            Button("Play", systemImage: "play.fill") { play(fromStart: false) }
            if resumeAt != nil { Button("Play from Beginning", systemImage: "arrow.counterclockwise") { play(fromStart: true) } }
            Divider()
            DownloadItems(playable: playable, title: episode.title, subtitle: "\(show.title) · S\(episode.season) E\(episode.number)",
                          language: language, choices: choices)
        }
    }

    private func play(fromStart: Bool) {
        Task { await Player.shared.play(playable, fromStart: fromStart, opening: openWindow) }
    }
}

// MARK: Parts of both pages

/// A title page's scrolling: the hero under the toolbar, which draws nothing behind the tabs until the hero has
/// scrolled away. `content` is given the hero's height: most of the window, leaving room for the top of the next row.
struct TitleScroll<Content: View>: View {
    /// What the hero leaves below it on the first screen: more for a show, so its episodes show.
    var below: CGFloat = 210
    @ViewBuilder var content: (CGFloat) -> Content
    @State private var height: CGFloat = 800
    @State private var isScrolled = false
    @State private var position = ScrollPosition(edge: .top)

    // Written out here and below: private state makes the one Swift writes private to this file.
    init(below: CGFloat = 210, @ViewBuilder content: @escaping (CGFloat) -> Content) {
        (self.below, self.content) = (below, content)
    }

    var body: some View {
        let hero = max(height - below, 420)
        ScrollView {
            VStack(alignment: .leading, spacing: Look.section) { content(hero) }
                .padding(.bottom, Look.page)
                .frame(maxWidth: .infinity, alignment: .topLeading)
        }
        .scrollPosition($position)
        .scrollIndicators(.never)     // As Discover: no stripe over the picture where scroll bars always show.
        .ignoresSafeArea(.container, edges: .top)
        // The toolbar's own edge comes back as soon as the page moves, as the hero's words go under it.
        .onScrollGeometryChange(for: Bool.self) { $0.contentOffset.y > 40 } action: { isScrolled = $1 }
        .scrollEdgeEffectHidden(!isScrolled, for: .top)
        .toolbarBackgroundVisibility(isScrolled ? .automatic : .hidden, for: .windowToolbar)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
        .task {
            // tests/screens.py: "scroll:end" shows the foot of the page.
            guard Preview.word("scroll") == "end" else { return }
            try? await Task.sleep(for: .seconds(5))
            position.scrollTo(edge: .bottom)
        }
    }
}

/// "2017 · Science Fiction · 2 hr 44 min · R · 4K Dolby Vision", leaving out what is unknown.
struct FactsLine: View {
    let parts: [String]

    var body: some View {
        Text(parts.filter { !$0.isEmpty }.joined(separator: " · "))
            .font(.system(size: 14))
            .foregroundStyle(.white.opacity(0.75))
            .monospacedDigit()
            .padding(.top, 16)
    }
}

/// The overview in three lines; a click shows the rest. White over a picture; a book's page, over its blurred cover,
/// gives the page's own colour.
struct Overview: View {
    let text: String
    var color = Color.white.opacity(0.92)
    var width: CGFloat = 480
    @State private var isOpen = false

    init(text: String, color: Color = .white.opacity(0.92), width: CGFloat = 480) { (self.text, self.color, self.width) = (text, color, width) }

    var body: some View {
        Text(text)
            .font(.system(size: 15))
            .foregroundStyle(color)
            .lineLimit(isOpen ? nil : 3)
            .frame(maxWidth: width, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
            .contentShape(.rect)
            .onTapGesture { isOpen.toggle() }
            .accessibilityAddTraits(.isButton)
    }
}

/// Play or Resume in the white capsule, with what is left after it in a quieter black.
struct PlayLabel: View {
    let title: String
    var left = ""

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "play.fill")
            Text(title)
            if !left.isEmpty { Text(left).fontWeight(.regular).foregroundStyle(.black.opacity(0.5)).monospacedDigit() }
        }
    }
}

/// The round glass "…" beside Play, holding everything else.
struct MoreMenu<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        Menu { content } label: {
            Image(systemName: "ellipsis").font(.system(size: 15, weight: .bold))
        }
        .menuStyle(.button)
        .buttonStyle(GlassButton(round: true))
        .menuIndicator(.hidden)
        .fixedSize()
        .help("More")
        .accessibilityLabel("More")
    }
}

/// TMDB's titles like this one. One in the library opens its page; another opens its page to ask for it.
struct MoreLikeThis: View {
    let titles: [SearchResults.Title]
    @Environment(Store.self) private var store

    init(titles: [SearchResults.Title]) { self.titles = titles }

    /// Nothing offline: each leads to a page to ask for it.
    var body: some View {
        if !titles.isEmpty, Reach.shared.isOnline {
            Shelf(title: "More Like This", lazy: true) {
                ForEach(titles) { title in
                    let page = page(for: title)
                    Button { store.pages.append(page ?? .request(title)) } label: {
                        PosterCard(picture: title.picture, symbol: title.symbol, title: title.title, subtitle: title.year,
                                   reservesLines: true) {
                            if page != nil || title.status == 5 {
                                Badge(symbol: "checkmark")
                            } else if title.status == 2 || title.status == 3 {
                                Badge(symbol: "clock")
                            }
                        }
                    }
                    .buttonStyle(Pressable())
                    .help(title.title)
                }
            }
            .task {
                // tests/screens.py: "more:1" opens the first title, as a click on it does.
                guard let n = Preview.number("more"), titles.indices.contains(n - 1) else { return }
                try? await Task.sleep(for: .seconds(2))
                store.pages.append(page(for: titles[n - 1]) ?? .request(titles[n - 1]))
            }
        }
    }

    private func page(for title: SearchResults.Title) -> TitleLink? {
        let library = LibraryStore.shared.library
        return title.type == "movie" ? library?.movies?.first { $0.tmdbId == title.id }.map { .movie($0.id) }
                                     : library?.shows?.first { $0.tmdbId == title.id }.map { .show($0.id) }
    }
}

/// Facts for the curious, as quiet text in two columns at the foot of a title page. A row with nothing to say is left out.
struct Information: View {
    let rows: [(String, String)]

    var body: some View {
        let shown = rows.filter { !$0.1.isEmpty }
        if !shown.isEmpty {
            VStack(alignment: .leading, spacing: 14) {
                SectionHeader("Information")
                Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 28, verticalSpacing: 7) {
                    ForEach(shown, id: \.0) { row in
                        // A long list, such as 25 subtitle languages, shows three; all of them are in the tooltip.
                        let parts = row.1.components(separatedBy: ", ")
                        GridRow {
                            Text(row.0).foregroundStyle(.secondary)
                            Text(parts.count > 4 ? parts.prefix(3).joined(separator: ", ") + " and \(parts.count - 3) more" : row.1)
                                .help(parts.count > 4 ? row.1 : "")
                                .textSelection(.enabled)
                        }
                    }
                }
                .font(.system(size: 13))
            }
            .padding(.horizontal, Look.page)
        }
    }
}

/// "chi" as Chinese. Radarr's codes are three letters; an unknown one stays as it is.
private func languageNames(_ codes: [String]) -> String {
    codes.filter { $0 != "und" }
        .map { Locale.current.localizedString(forLanguageCode: $0) ?? $0.uppercased() }
        .joined(separator: ", ")
}
