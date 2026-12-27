import SwiftUI

// A movie's or a show's own page, pushed on the window's stack over the screen it was opened from: its backdrop
// filling the top under the toolbar, one line of facts, the scores, the overview, Play and a "…" menu; then a show's
// episodes, More Like This, and the file's details at the foot. A title to ask for has the same page, with Request
// (RequestPage.swift).

/// A title's own page on the window's stack.
enum TitleLink: Hashable {
    /// In the library, by its Radarr or Sonarr ID.
    case movie(Int), show(Int)
    /// As Discover lists it: its library page once the library has any of it, else its page to ask for it.
    case title(SearchResults.Title)
    /// Its page to ask for it, whatever the library has: a show's other seasons, or the one given.
    case request(SearchResults.Title, season: Int? = nil)
}

/// One episode's own page, from its show's page: the show and the episode as its row had them when it was opened, with
/// what a download of it can be and the audio language last picked in the show.
struct EpisodeLink: Hashable {
    let show: Library.Show
    let episode: Episodes.Episode
    let choices: [DownloadChoice]
    let language: String
}

/// The library as last read, shared by Home, Movies, TV Shows and the title pages, so each shows it at once.
@Observable final class LibraryStore {
    static let shared = LibraryStore()
    private(set) var library: Library?
    /// Why the last read failed. A list read before stays.
    private(set) var failure: String?

    /// What the last read was for (a refresh, something that stopped playing) and when it answered.
    @ObservationIgnored private var lastRead: (reason: [Int], at: Date)?
    @ObservationIgnored private var awaiting: Task<Void, Never>?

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
            failure = nil
        } catch where !(error is CancellationError) {
            failure = error.localizedDescription
        } catch {}
        awaitReady()
    }

    /// While a movie is getting ready, the library is read again every quarter of a minute, with a window on show, so its
    /// Play comes by itself.
    private func awaitReady() {
        awaiting?.cancel()
        guard library?.movies?.contains(where: { $0.ready == false }) == true else { return }
        awaiting = Task {
            repeat { try? await Task.sleep(for: .seconds(15)) } while !Task.isCancelled && !(Store.isOnShow && Reach.shared.isOnline)
            if !Task.isCancelled { await load() }
        }
    }
}

/// The episode up next, or the first one when the show hasn't been started.
func nextEpisode(of show: Library.Show) async throws -> Episodes.Episode? {
    let list: Episodes = try await Helper.call("episodes", ["tvdb": show.tvdbId], timeout: 40)
    return list.episodes.first { $0.id == list.next } ?? list.episodes.first { $0.season > 0 } ?? list.episodes.first
}

/// The page for a title as the library has it now, so it follows a new read, such as where the person got to. A title
/// deleted from its page leaves the stack.
struct TitlePage: View {
    let page: TitleLink
    @Environment(Store.self) private var store

    var body: some View {
        let library = LibraryStore.shared.library
        let movie = library?.movies?.first(where: page.isMovie), show = library?.shows?.first(where: page.isShow)
        Group {
            if let movie {
                MoviePage(movie: movie)
            } else if let show {
                ShowPage(show: show).id(show.id)
            } else if let (title, season) = page.asking {
                RequestPage(title: title, season: season).id(title)
            } else if library == nil {
                Placeholder(isLoading: LibraryStore.shared.failure == nil, failure: LibraryStore.shared.failure)
            } else {
                ContentUnavailableView("No Longer in Your Library", systemImage: page.isMovieLink ? "film" : "tv")
            }
        }
        .task(id: [store.reloads, Player.shared.reported]) { await LibraryStore.shared.load() }
        .onChange(of: page.asking == nil && library != nil && movie == nil && show == nil) { _, gone in
            if gone, !store.pages.isEmpty { store.pages.removeLast() }
        }
    }
}

private extension TitleLink {
    func isMovie(_ movie: Library.Movie) -> Bool {
        switch self {
        case .movie(let id): movie.id == id
        case .title(let title): title.type == "movie" && movie.tmdbId == title.id
        case .show, .request: false
        }
    }

    func isShow(_ show: Library.Show) -> Bool {
        switch self {
        case .show(let id): show.id == id
        case .title(let title): title.type == "tv" && show.tmdbId == title.id
        case .movie, .request: false
        }
    }

    var isMovieLink: Bool { if case .movie = self { true } else { false } }

    /// What it asks for when the library has none of it.
    var asking: (title: SearchResults.Title, season: Int?)? {
        switch self {
        case .title(let title): (title, nil)
        case .request(let title, let season): (title, season)
        case .movie, .show: nil
        }
    }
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
    private var resumeAt: Double? { movie.viewing.flatMap(resumePoint) }
    /// On Continue Watching, as Home lists it.
    private var isUpNext: Bool { resumeAt != nil && !Watched.shared.hides(movie) }

    var body: some View {
        let about = abouts["movie", movie.tmdbId]
        TitleScroll { height in
            Hero(backdrop: movie.backdrop ?? about?.backdrop, height: height, bottom: 24) {
                HeroMark(logo: logos.found[movie.tmdbId] ?? nil, asking: !logos.asked.contains(movie.tmdbId), title: movie.title,
                         width: 360, height: 140)
                FactsLine(parts: [movie.year > 0 ? String(movie.year) : "", movie.genres.first ?? "", runtime(movie.runtime),
                                  movie.certification, movie.qualityNote,
                                  Downloaded.shared.title(for: playable) != nil ? "On This Mac" : ""])
                if let note = movie.note { LesserNote(text: note, onPicture: true).padding(.top, 8) }
                if let ratings = about?.shownRatings, ratings.hasScores { PlainRatings(ratings: ratings).padding(.top, 10) }
                if !movie.overview.isEmpty { Overview(text: movie.overview).padding(.top, 14) }
                HStack(spacing: 12) {
                    if movie.canPlay {
                        Button { play(fromStart: false) } label: {
                            PlayLabel(title: resumeAt == nil ? "Play" : "Resume",
                                      left: resumeAt.map { timeLeft(Double(movie.runtime * 60) - $0) } ?? "")
                                .waitsToPlay(playable)
                        }
                        .buttonStyle(PrimaryButton())
                        .disabled(Player.shared.isBusy(besides: playable))
                    } else {
                        GettingReady()
                    }
                    ComingButton(playable: playable)
                    MoreMenu {
                        if resumeAt != nil, movie.canPlay {
                            Button("Play from Beginning", systemImage: "arrow.counterclockwise") { play(fromStart: true) }
                        }
                        if let trailer = about?.trailerURL { Button("Trailer", systemImage: "play.rectangle") { openURL(trailer) } }
                        Divider()
                        WatchedItems(playable: playable, viewing: movie.viewing,
                                     leave: isUpNext ? { Watched.shared.leave(movie: movie.tmdbId) } : nil)
                        DownloadItems(playable: playable, title: movie.title, subtitle: movie.year > 0 ? String(movie.year) : "",
                                      choices: movie.choices)
                        Divider()
                        Button("Delete…", systemImage: "trash", role: .destructive) { deleting = .movie(tmdb: movie.tmdbId) }
                    }
                }
                .animation(Motion.layout, value: Downloaded.shared.wanted(playable) != nil)
                .padding(.top, 26)
                if !movie.canPlay { ReadySoon() }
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
            ("Subtitles", subtitleNames(movie.subtitles)),
            ("Size", movie.size > 0 ? fileSize(movie.size) : ""),
            ("Added", movie.added.map { Date(timeIntervalSince1970: $0).formatted(.dateTime.month().day().year()) } ?? ""),
        ]
    }
}

// MARK: Show

/// The `episodes` reply as Player.swift reads it, with what a download of each episode can be beside it.
nonisolated struct ShowEpisodes: Decodable {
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
    @State private var choosing: CopyChoice?
    @State private var requests = RequestStore.shared
    @Environment(Store.self) private var store

    init(show: Library.Show) {
        self.show = show
        // The episodes that came with Home's reply, so the page opens with them in place.
        _reply = State(initialValue: Screens.shared.peek("episodes", ["tvdb": show.tvdbId]))
    }

    private var episodes: [Episodes.Episode] { reply?.all.episodes ?? [] }
    private var next: Episodes.Episode? { episodes.first { $0.id == reply?.all.next } }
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
                    } else if reply == nil, show.owned > 0 {
                        Button {} label: { PlayLabel(title: "Play") }.buttonStyle(PrimaryButton()).disabled(true)
                    }
                    MoreMenu {
                        if let next, resumeAt(next) != nil {
                            Button("Play S\(next.season) E\(next.number) from Beginning", systemImage: "arrow.counterclockwise") {
                                play(next, fromStart: true)
                            }
                        }
                        if let trailer = about?.trailerURL { Button("Trailer", systemImage: "play.rectangle") { openURL(trailer) } }
                        Divider()
                        if let next {
                            WatchedItems(playable: .episode(next.id), viewing: Viewing(position: next.position, played: next.played),
                                         name: "S\(next.season) E\(next.number)", leave: isUpNext ? { Watched.shared.leave(show: show.tvdbId) } : nil)
                        }
                        if let season { seasonDownloads(season) }
                        Divider()
                        Button("Delete…", systemImage: "trash", role: .destructive) { deleting = .show(tvdb: show.tvdbId) }
                    }
                }
                .padding(.top, 26)
            }
            if let season { episodeRow(season) }
            if let jobs = requests.request(for: show)?.looking, !jobs.isEmpty {
                WhyNotHere(name: "Why the Rest Isn’t Here Yet", jobs: jobs) { choosing = $0 }
            }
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
        .sheet(item: $choosing) { choice in
            if let tmdb = show.tmdbId { CopiesSheet(type: "tv", tmdb: tmdb, name: show.title, season: choice.season) }
        }
        .task(id: show.tmdbId) { if let id = show.tmdbId { await abouts.load("tv", id) } }
        .task(id: store.reloads) { await requests.load(for: [store.reloads], unlessReadIn: 30) }
        // Again once an episode stops, for where the person got to.
        .task(id: Player.shared.reported) {
            if let fresh: ShowEpisodes = try? await Helper.call("episodes", ["tvdb": show.tvdbId], timeout: 40) { reply = fresh }
        }
        .task(id: reply == nil) {
            // tests/screens.py: "episode:2" opens the season's second episode's page, as a click on its words does.
            guard let n = Preview.number("episode"), let season, let reply else { return }
            let list = episodes.filter { $0.season == season }
            guard list.indices.contains(n - 1) else { return }
            try? await Task.sleep(for: .seconds(1))
            let episode = list[n - 1]
            store.pages.append(EpisodeLink(show: show, episode: episode, choices: reply.choices[episode.id] ?? [], language: language))
        }
    }

    private func name(_ season: Int) -> String { season == 0 ? "Specials" : "Season \(season)" }

    /// On Continue Watching, as Home lists it: started, with an episode left to watch.
    private var isUpNext: Bool {
        guard let reply, let next, !next.played, reply.all.left != true else { return false }
        return reply.all.episodes.contains { $0.played || $0.position > 0 } && !Watched.shared.hides(show, played: reply.all.last ?? 0)
    }

    private func resumeAt(_ episode: Episodes.Episode) -> Double? {
        resumePoint(Viewing(position: episode.position, played: episode.played))
    }

    /// The season's episodes in a row under a menu of the seasons, or under its name when there is only one; a link beside
    /// it asks for those that aren't here. It opens at the next episode, with the end of the one before it in view.
    private func episodeRow(_ season: Int) -> some View {
        let list = episodes.filter { $0.season == season }
        let before = list.firstIndex { $0.id == next?.id } ?? 0
        return Shelf(start: CGFloat(before) * (EpisodeCard.width + Look.gap)) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline) {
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
                    Spacer()
                    MoreSeasonsButton(show: show, season: season) { store.pages.append(TitleLink.request($0, season: $1)) }
                        .buttonStyle(QuietLink())
                }
                if let note = show.seasons.first(where: { $0.number == season })?.note { LesserNote(text: note) }
            }
        } content: {
            ForEach(list) { episode in
                EpisodeCard(episode: episode, show: show, language: language, choices: reply?.choices[episode.id] ?? []) {
                    store.pages.append(EpisodeLink(show: show, episode: episode, choices: reply?.choices[episode.id] ?? [], language: language))
                }
            }
        }
        .id(season)     // Another season's row starts anew.
    }

    /// Download the season's episodes not yet on this Mac, each in the size Settings picks (else the one that suits
    /// this Mac), or remove those that are.
    @ViewBuilder private func seasonDownloads(_ season: Int) -> some View {
        let downloads = Downloaded.shared
        let list = episodes.filter { $0.season == season }.map { ($0, Playable.episode($0.id, picture: show.picture)) }
        let missing = list.filter { downloads.state(of: $0.1) == .none && !(reply?.choices[$0.0.id] ?? []).isEmpty }
        let kept = list.compactMap { downloads.title(for: $0.1) }
        if !missing.isEmpty {
            Button("Download \(name(season))", systemImage: "arrow.down.circle") {
                for (episode, playable) in missing {
                    let choices = reply?.choices[episode.id] ?? []
                    downloads.download(playable, title: episode.title, subtitle: "\(show.title) · S\(episode.season) E\(episode.number)",
                                       language: language, height: (DownloadChoice.picked(of: choices) ?? DownloadChoice.best(of: choices))?.height ?? 0)
                }
            }
        }
        if !kept.isEmpty {
            Button("Remove \(name(season)) Download…", systemImage: "minus.circle") {
                downloads.removing = Removal(id: "season:\(season)", name: "\(show.title) · \(name(season))") { kept.forEach(downloads.remove) }
            }
        }
    }

    private func play(_ episode: Episodes.Episode, fromStart: Bool) {
        Task { await Player.shared.play(.episode(episode.id, picture: show.picture), fromStart: fromStart, opening: openWindow) }
    }
}

/// An episode in its season's row, as the server has it. A click on its words opens its own page (`details`).
private struct EpisodeCard: View {
    let episode: Episodes.Episode
    let show: Library.Show
    let language: String
    let choices: [DownloadChoice]
    let details: () -> Void
    @Environment(\.openWindow) private var openWindow

    static let width: CGFloat = 268

    private var playable: Playable { .episode(episode.id, picture: show.picture) }
    private var resumeAt: Double? { resumePoint(Viewing(position: episode.position, played: episode.played)) }

    var body: some View {
        EpisodeTile(playable: playable, still: episode.still ?? show.backdrop.map { "wide:" + $0 } ?? show.picture,
                    facts: ["\(episode.season == 0 ? "Special" : "Episode") \(episode.number)",
                            resumeAt.map { timeLeft(Double(episode.runtime) - $0) } ?? runtime(episode.runtime / 60)],
                    title: episode.title, overview: nil,     // What happens in it is on its own page, not in the list.
                    progress: episode.runtime > 0 ? resumeAt.map { $0 / Double(episode.runtime) } : nil,
                    isWatched: episode.played, isKept: Downloaded.shared.title(for: playable) != nil,
                    coming: Downloaded.shared.comingWords(for: playable), details: details) {
            Button("Play", systemImage: "play.fill") { play(fromStart: false) }
            if resumeAt != nil { Button("Play from Beginning", systemImage: "arrow.counterclockwise") { play(fromStart: true) } }
            Button("Show Details", systemImage: "info.circle") { details() }
            Divider()
            WatchedItems(playable: playable, viewing: Viewing(position: episode.position, played: episode.played))
            DownloadItems(playable: playable, title: episode.title, subtitle: "\(show.title) · S\(episode.season) E\(episode.number)",
                          language: language, choices: choices)
        }
    }

    private func play(fromStart: Bool) {
        Task { await Player.shared.play(playable, fromStart: fromStart, opening: openWindow) }
    }
}

/// An episode in a row: its still with how far the person got across the foot, then which one it is and what is left, its
/// name and what happens. A click plays it, from where the person got to; with `details`, only a click on its still
/// does, and one on its words opens its own page.
struct EpisodeTile<Items: View>: View {
    private let playable: Playable
    private let still, fallback: String?
    private let facts: [String]
    private let title: String
    private let overview: String?
    private let progress: Double?
    private let isWatched, isKept: Bool
    private let coming: String?
    private let details: (() -> Void)?
    private let items: Items
    @Environment(\.openWindow) private var openWindow
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovered = false
    @State private var isOverWords = false

    /// `fallback`: a picture to show until the still comes, or in its place where none does. `isKept` marks one that is on
    /// this Mac among others that aren't, and `coming` how far one on its way here has got. `items` is its right-click menu.
    init(playable: Playable, still: String?, fallback: String? = nil, facts: [String], title: String, overview: String?,
         progress: Double?, isWatched: Bool = false, isKept: Bool = false, coming: String? = nil, details: (() -> Void)? = nil,
         @ViewBuilder items: () -> Items) {
        (self.playable, self.still, self.fallback, self.facts, self.title) = (playable, still, fallback, facts, title)
        (self.overview, self.progress, self.isWatched, self.isKept) = (overview, progress, isWatched, isKept)
        (self.coming, self.details, self.items) = (coming, details, items())
    }

    var body: some View {
        Group {
            if let details {
                VStack(alignment: .leading, spacing: 0) {
                    Button(action: play) { picture.contentShape(.rect) }
                        .buttonStyle(Pressable())
                        .disabled(Player.shared.isBusy(besides: playable))
                        .onHover { isHovered = $0 }
                        .help("Play")
                        .accessibilityLabel("Play \(title)")
                    Button(action: details) {
                        words(underlined: isOverWords).contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .onHover { isOverWords = $0 }
                    .help("Show Details")
                    .accessibilityElement(children: .combine)
                    .accessibilityHint("Shows what happens in it, and more")
                }
                .frame(width: EpisodeCard.width, alignment: .leading)
            } else {
                Button(action: play) {
                    VStack(alignment: .leading, spacing: 0) {
                        picture
                        words(underlined: false)
                    }
                    .frame(width: EpisodeCard.width, alignment: .leading)
                    .contentShape(.rect)
                }
                .buttonStyle(Pressable())
                .disabled(Player.shared.isBusy(besides: playable))
                .onHover { isHovered = $0 }
                .help(title)
                .accessibilityElement(children: .combine)
                .accessibilityHint("Plays")
            }
        }
        .animation(Motion.hover, value: isHovered)
        .contextMenu { items }
    }

    private func play() { Task { await Player.shared.play(playable, fromStart: false, opening: openWindow) } }

    private var picture: some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        return WideImage(id: still, fallback: fallback)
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
            .overlay(alignment: .topTrailing) { if isWatched { WatchedTick().padding(8) } }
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
    }

    /// Which one it is and what is left, its name, and what happens in it. Its name is underlined under the pointer, where
    /// a click opens its page.
    private func words(underlined: Bool) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 5) {
                Text(facts.filter { !$0.isEmpty }.joined(separator: " · ")).lineLimit(1).monospacedDigit()
                if isKept { Image(systemName: "laptopcomputer").accessibilityLabel("On This Mac").help("On This Mac") }
                if let coming {
                    Image(systemName: "arrow.down.circle").accessibilityLabel("To this Mac").help("Coming to this Mac")
                    Text(coming).monospacedDigit()
                }
            }
            .font(.system(size: 12))
            .foregroundStyle(.secondary)
            .padding(.top, 10)
            Text(title).font(.system(size: 14, weight: .semibold)).underline(underlined).lineLimit(1).padding(.top, 2)
            if let overview, !overview.isEmpty {
                Text(overview).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(2, reservesSpace: true).padding(.top, 3)
            }
        }
        .frame(width: EpisodeCard.width, alignment: .leading)
    }
}

/// One episode's own page: its still at the top, as a title's backdrop, with the show's name over the episode's, which
/// one it is, when it aired, how long it is and its file's quality, IMDb's score, all of what happens in it and Play;
/// then who directed, wrote and guest stars in it, and its file, in Information.
struct EpisodePage: View {
    let link: EpisodeLink
    @Environment(\.openWindow) private var openWindow
    @State private var abouts = EpisodeAbouts.shared
    /// The show's list read again since, for where the person got to.
    @State private var fresh: ShowEpisodes?

    private var show: Library.Show { LibraryStore.shared.library?.shows?.first { $0.id == link.show.id } ?? link.show }
    private var episode: Episodes.Episode { fresh?.all.episodes.first { $0.id == link.episode.id } ?? link.episode }
    private var choices: [DownloadChoice] { fresh?.choices[link.episode.id] ?? link.choices }
    private var playable: Playable { .episode(link.episode.id, picture: show.picture) }
    private var resumeAt: Double? { resumePoint(Viewing(position: episode.position, played: episode.played)) }

    var body: some View {
        let show = self.show, episode = self.episode, playable = self.playable
        let about = abouts[episode.id]
        let title = about?.title.isEmpty == false ? about?.title ?? episode.title : episode.title
        let overview = about?.overview.isEmpty == false ? about?.overview ?? "" : episode.overview ?? ""
        TitleScroll { height in
            Hero(backdrop: episode.still ?? show.backdrop, height: height, bottom: 24) {
                Text(show.title).font(.system(size: 15, weight: .semibold)).foregroundStyle(.white.opacity(0.75)).readableOnPicture()
                Text(title).font(.system(size: 40, weight: .bold)).foregroundStyle(.white)
                    .lineLimit(2).minimumScaleFactor(0.6)
                    .frame(maxWidth: 640, alignment: .leading)
                    .readableOnPicture()
                    .padding(.top, 4)
                    .accessibilityAddTraits(.isHeader)
                FactsLine(parts: [episodeName(season: episode.season, number: episode.number), about?.airedWords ?? "",
                                  runtime(episode.runtime / 60), about?.certification ?? "", about?.file?.qualityNote ?? "",
                                  Downloaded.shared.title(for: playable) != nil ? "On This Mac" : ""])
                if let note = about?.file?.note { LesserNote(text: note, onPicture: true).padding(.top, 8) }
                if let ratings = about?.shownRatings, ratings.hasScores { PlainRatings(ratings: ratings).padding(.top, 10) }
                if !overview.isEmpty { Overview(text: overview, width: 560, lines: 6).padding(.top, 14) }
                HStack(spacing: 12) {
                    Button { play(fromStart: false) } label: {
                        PlayLabel(title: resumeAt == nil ? "Play" : "Resume",
                                  left: resumeAt.map { timeLeft(Double(episode.runtime) - $0) } ?? "")
                            .waitsToPlay(playable)
                    }
                    .buttonStyle(PrimaryButton())
                    .disabled(Player.shared.isBusy(besides: playable))
                    ComingButton(playable: playable)
                    MoreMenu {
                        if resumeAt != nil {
                            Button("Play from Beginning", systemImage: "arrow.counterclockwise") { play(fromStart: true) }
                        }
                        Divider()
                        WatchedItems(playable: playable, viewing: Viewing(position: episode.position, played: episode.played))
                        DownloadItems(playable: playable, title: episode.title, subtitle: "\(show.title) · S\(episode.season) E\(episode.number)",
                                      language: link.language, choices: choices)
                    }
                }
                .animation(Motion.layout, value: Downloaded.shared.wanted(playable) != nil)
                .padding(.top, 26)
            }
            Information(rows: about?.information ?? [])
        }
        .navigationTitle(title)
        .task(id: episode.id) { await abouts.load(episode.id) }
        // Again once it stops, for where the person got to.
        .task(id: Player.shared.reported) {
            if let read: ShowEpisodes = try? await Helper.call("episodes", ["tvdb": show.tvdbId], timeout: 40) { fresh = read }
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
        .pictureUnderToolbar(until: 40)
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
        Facts(parts)
            .font(.system(size: 14))
            .foregroundStyle(.white.opacity(0.75))
            .monospacedDigit()
            .readableOnPicture()
            .padding(.top, 16)
    }
}

/// The overview in three lines (`lines`), with More for the rest. White over a picture; a book's page, over its blurred cover,
/// gives the page's own colour.
struct Overview: View {
    let text: String
    var color: Color?
    var width: CGFloat = 480
    var lines = 3

    var body: some View {
        Group {
            if let color {
                FoldedText(text: text, lines: lines).foregroundStyle(color)
            } else {
                FoldedText(text: text, lines: lines).foregroundStyle(.white.opacity(0.92)).readableOnPicture()
            }
        }
        .font(.system(size: 15))
        .frame(maxWidth: width, alignment: .leading)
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

    var body: some View {
        if !titles.isEmpty {
            Shelf(title: "More Like This", lazy: true) {
                ForEach(titles) { title in
                    Button { store.pages.append(TitleLink.title(title)) } label: {
                        PosterCard(picture: title.picture, symbol: title.symbol, title: title.title, subtitle: title.year,
                                   reservesLines: true) {
                            if isOwned(title) || title.status == 5 {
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
                store.pages.append(TitleLink.title(titles[n - 1]))
            }
        }
    }

    private func isOwned(_ title: SearchResults.Title) -> Bool {
        let library = LibraryStore.shared.library
        return title.type == "movie" ? library?.movies?.contains { $0.tmdbId == title.id } == true
                                     : library?.shows?.contains { $0.tmdbId == title.id } == true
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
                        // A long list shows three, and all of them in its tooltip. Of 25 subtitle languages the person's own
                        // says enough.
                        let parts = row.1.components(separatedBy: ", ")
                        let named = row.0 == "Subtitles" && parts[0] == Preferences.languageName(Preferences.shared.values.subtitleLanguage) ? 1 : 3
                        GridRow {
                            Text(row.0).foregroundStyle(.secondary)
                            Text(parts.count > 4 ? parts.prefix(named).joined(separator: ", ") + " and \(parts.count - named) more" : row.1)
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
