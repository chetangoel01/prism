import SwiftUI

// A movie's or a show's own page on the iPad, as the Mac's: its backdrop under the bars, its logo, one line of facts,
// the scores, the overview, one white button and a round "…"; then a show's episodes, More Like This, and the file's
// details at the foot.

/// A movie in the library.
struct PadMovie: View {
    let movie: Library.Movie
    @Environment(Store.self) private var store
    @Environment(\.openURL) private var openURL
    @State private var abouts = Abouts.shared
    @State private var askedForLogo = false
    @State private var deleting: Deletable?

    /// The latest read, so where the person got to moves after playing.
    private var current: Library.Movie { store.library?.movies?.first { $0.tmdbId == movie.tmdbId } ?? movie }

    var body: some View {
        let movie = current
        let about = abouts["movie", movie.tmdbId]
        let playable = Playable.movie(movie.tmdbId, picture: movie.picture)
        let resumeAt = resumePoint(movie.viewing)
        // On Continue Watching, as Home lists it.
        let isUpNext = resumeAt != nil && !Watched.shared.hides(movie)
        PadHeroPage(below: 210) { height in
            PadHero(backdrop: movie.backdrop ?? about?.backdrop, height: height) {
                HeroMark(logo: store.movieLogos[movie.tmdbId] ?? nil, asking: !askedForLogo && store.movieLogos[movie.tmdbId] == nil,
                         title: movie.title, width: 360, height: 140)
                PadFacts(parts: [movie.year > 0 ? String(movie.year) : "", movie.genres.first ?? "",
                                 runtime(movie.runtime), movie.certification, movie.qualityNote,
                                 Downloaded.shared.title(for: playable) != nil ? "On This iPad" : ""])
                if let note = movie.note { LesserNote(text: note, onPicture: true).padding(.top, 8) }
                if let ratings = about?.shownRatings, ratings.hasScores {
                    PlainRatings(ratings: ratings, font: .subheadline.weight(.semibold)).padding(.top, 12)
                }
                if !movie.overview.isEmpty { PadOverview(text: movie.overview).padding(.top, 14) }
                HStack(spacing: 12) {
                    if movie.canPlay {
                        Button { play(playable, fromStart: false) } label: {
                            PadPlayLabel(title: resumeAt == nil ? "Play" : "Resume",
                                         left: resumeAt.map { timeLeft(Double(movie.runtime * 60) - $0) } ?? "")
                                .waitsToPlay(playable)
                        }
                        .buttonStyle(PadPrimaryButton())
                        .disabled(Player.shared.isBusy(besides: playable))
                    } else {
                        PadGettingReady()
                    }
                    PadComingButton(playable: playable)
                    PadMoreButton {
                        if resumeAt != nil, movie.canPlay {
                            Button("Play from Beginning", systemImage: "arrow.counterclockwise") { play(playable, fromStart: true) }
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
                    .deletes($deleting)
                }
                .animation(Motion.layout, value: Downloaded.shared.wanted(playable) != nil)
                .padding(.top, 26)
                if !movie.canPlay { ReadySoon().readableOnPicture().padding(.top, 14) }
            }
            PadMoreLikeThis(titles: about?.more ?? [])
            PadInformation(rows: information(movie))
        }
        .navigationBarTitleDisplayMode(.inline)
        .serverItem()
        .task(id: movie.tmdbId) { await abouts.load("movie", movie.tmdbId) }
        .task(id: movie.tmdbId) {
            await store.loadLogo(movie.tmdbId)
            askedForLogo = true
        }
    }

    private func play(_ playable: Playable, fromStart: Bool) {
        Task { await Player.shared.play(playable, fromStart: fromStart) }
    }

    private func information(_ movie: Library.Movie) -> [(String, String)] {
        // "4K Blu-ray" from Radarr's "Bluray-2160p".
        let source = movie.quality.split(separator: "-").first.map(String.init) ?? ""
        let name = ["Bluray": "Blu-ray", "WEBDL": "Web", "WEBRip": "Web", "HDTV": "TV", "Remux": "Remux", "DVD": "DVD"][source] ?? ""
        let joined = { (parts: [String?]) in parts.compactMap(\.self).filter { !$0.isEmpty }.joined(separator: " · ") }
        return [
            ("Quality", joined([movie.label, name])),
            ("Video", joined([movie.video?.resolution, movie.video?.range, movie.video?.codec])),
            ("Audio", joined([movie.audio?.codec, movie.audio?.channels])),
            ((movie.audio?.languages.count ?? 0) == 1 ? "Language" : "Languages", languageNames(movie.audio?.languages ?? [])),
            ("Subtitles", subtitleNames(movie.subtitles)),
            ("Size", movie.size > 0 ? fileSize(movie.size) : ""),
            ("Added", movie.added.map { Date(timeIntervalSince1970: $0).formatted(date: .abbreviated, time: .omitted) } ?? ""),
        ]
    }
}

/// A show in the library: its page, then the season's episodes in a row of stills.
struct PadShow: View {
    let show: Library.Show
    @Environment(Store.self) private var store
    @Environment(\.openURL) private var openURL
    @State private var abouts = Abouts.shared
    /// The season whose episodes are on show; until the person picks one, the next episode's.
    @State private var picked: Int?
    @State private var deleting: Deletable?
    @State private var choosing: CopyChoice?
    @State private var requests = RequestStore.shared
    /// tests/phone-screens.py's "episode:N": the page it opens.
    @State private var previewed: EpisodeRoute?
    @Environment(\.requestTitle) private var requestTitle

    private var current: Library.Show { store.library?.shows?.first { $0.tvdbId == show.tvdbId } ?? show }
    private var list: Episodes? { store.episodes[show.tvdbId] }
    private var episodes: [Episodes.Episode] { list?.episodes ?? [] }
    private var next: Episodes.Episode? { episodes.first { $0.id == list?.next } }
    /// In the order Jellyfin lists them: the specials last.
    private var seasons: [Int] { episodes.reduce(into: []) { if !$0.contains($1.season) { $0.append($1.season) } } }
    private var season: Int? { picked.flatMap { seasons.contains($0) ? $0 : nil } ?? next?.season ?? seasons.first }
    private var language: String { list?.show.map(Player.shared.rememberedAudio) ?? "" }

    var body: some View {
        let show = current
        let about = show.tmdbId.flatMap { abouts["tv", $0] }
        PadHeroPage(below: 330) { height in
            PadHero(backdrop: show.backdrop ?? about?.backdrop, height: height) {
                HeroMark(logo: show.logo, asking: false, title: show.title, width: 360, height: 140)
                PadFacts(parts: [show.year > 0 ? String(show.year) : "", show.genres.first ?? "", about?.certification ?? "",
                                 seasonCount(show)])
                if let ratings = about?.shownRatings, ratings.hasScores {
                    PlainRatings(ratings: ratings, font: .subheadline.weight(.semibold)).padding(.top, 12)
                }
                if !show.overview.isEmpty { PadOverview(text: show.overview).padding(.top, 14) }
                HStack(spacing: 12) {
                    if let next {
                        let resumeAt = resumeAt(next)
                        Button { play(next, fromStart: false) } label: {
                            PadPlayLabel(title: (resumeAt == nil ? "Play" : "Resume") + " S\(next.season) E\(next.number)",
                                         left: resumeAt.map { timeLeft(Double(next.runtime) - $0) } ?? "")
                                .waitsToPlay(.episode(next.id))
                        }
                        .buttonStyle(PadPrimaryButton())
                        .disabled(Player.shared.isBusy(besides: .episode(next.id)))
                    } else if list == nil, show.owned > 0 {
                        Button {} label: { PadPlayLabel(title: "Play") }.buttonStyle(PadPrimaryButton()).disabled(true)
                    }
                    PadMoreButton {
                        if let next, resumeAt(next) != nil {
                            Button("Play S\(next.season) E\(next.number) from Beginning", systemImage: "arrow.counterclockwise") {
                                play(next, fromStart: true)
                            }
                        }
                        if let trailer = about?.trailerURL { Button("Trailer", systemImage: "play.rectangle") { openURL(trailer) } }
                        Divider()
                        if let next {
                            WatchedItems(playable: .episode(next.id), viewing: Viewing(position: next.position, played: next.played),
                                         name: "S\(next.season) E\(next.number)",
                                         leave: store.isUpNext(show) ? { Watched.shared.leave(show: show.tvdbId) } : nil)
                        }
                        if let season { seasonDownloads(season) }
                        Divider()
                        Button("Delete…", systemImage: "trash", role: .destructive) { deleting = .show(tvdb: show.tvdbId) }
                    }
                    .deletes($deleting)
                }
                .padding(.top, 26)
            }
            if let season { episodeRow(season) }
            if let jobs = requests.request(for: show)?.looking, !jobs.isEmpty {
                WhyNotHere(name: "Why the Rest Isn’t Here Yet", jobs: jobs) { choosing = $0 }
            }
            PadMoreLikeThis(titles: about?.more ?? [])
            PadInformation(rows: [
                ("Status", show.status.capitalized),
                ("Network", about?.networks.joined(separator: ", ") ?? ""),
                ("Episodes", show.owned == show.total ? "\(show.total)" : "\(show.owned) of \(show.total)"),
                ("Size", show.size > 0 ? fileSize(show.size) : ""),
                ("Added", show.added.map { Date(timeIntervalSince1970: $0).formatted(date: .abbreviated, time: .omitted) } ?? ""),
            ])
        }
        .navigationBarTitleDisplayMode(.inline)
        .serverItem()
        .sheet(item: $choosing) { choice in
            if let tmdb = show.tmdbId {
                CopiesSheet(type: "tv", tmdb: tmdb, name: show.title, season: choice.season).presentationSizing(.page)
            }
        }
        .task(id: Reach.shared.isOnline) {     // Again once the server is back.
            await store.loadEpisodes(show)
            // tests/phone-screens.py: "episode:2" opens the season's second episode's page, as a tap on its words does.
            if previewed == nil, let n = Preview.number("episode"), let season {
                let shown = episodes.filter { $0.season == season }
                if shown.indices.contains(n - 1) {
                    try? await Task.sleep(for: .seconds(1))
                    previewed = EpisodeRoute(show: current, episode: shown[n - 1], language: language)
                }
            }
        }
        .navigationDestination(item: $previewed) { PadEpisode(route: $0) }
        .task { await requests.load(unlessReadIn: 30) }
        .task(id: show.tmdbId) { if let id = show.tmdbId { await abouts.load("tv", id) } }
    }

    private func name(_ season: Int) -> String { season == 0 ? "Specials" : "Season \(season)" }

    private func resumeAt(_ episode: Episodes.Episode) -> Double? {
        resumePoint(Viewing(position: episode.position, played: episode.played))
    }

    /// The season's episodes in a row under a menu of the seasons, or under its name when there is only one; a link beside
    /// it asks for those that aren't here. It opens at the next episode, with the end of the one before it in view.
    private func episodeRow(_ season: Int) -> some View {
        let list = episodes.filter { $0.season == season }
        let before = list.firstIndex { $0.id == next?.id } ?? 0
        return VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline) {
                if seasons.count > 1 {
                    Menu {
                        Picker("Season", selection: Binding(get: { season }, set: { picked = $0 })) {
                            ForEach(seasons, id: \.self) { Text(name($0)).tag($0) }
                        }
                    } label: {
                        HStack(spacing: 6) {
                            Text(name(season)).font(.title2.bold())
                            Image(systemName: "chevron.down").font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                        }
                        .foregroundStyle(.primary)
                        .contentShape(.rect)
                    }
                } else {
                    Text(name(season)).font(.title2.bold()).accessibilityAddTraits(.isHeader)
                }
                Spacer(minLength: 12)
                MoreSeasonsButton(show: current, season: season, ask: requestTitle)
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, PadLook.page)
            if let note = current.seasons.first(where: { $0.number == season })?.note {
                LesserNote(text: note).padding(.horizontal, PadLook.page).padding(.top, -8)
            }
            Shelf(spacing: 18, margin: PadLook.page) {
                ForEach(list) { episode in
                    PadEpisodeCard(episode: episode, show: current, language: language)
                }
            }
            .opens(along: CGFloat(before) * (PadLook.wide + 18))
            .id(season)     // Another season's row starts anew.
        }
    }

    /// Download the season's episodes not yet on this iPad, each in the size that suits it, or remove those that are.
    @ViewBuilder private func seasonDownloads(_ season: Int) -> some View {
        let downloads = Downloaded.shared
        let show = current
        let list = episodes.filter { $0.season == season }.map { ($0, Playable.episode($0.id, picture: show.picture)) }
        let missing = list.filter { downloads.state(of: $0.1) == .none && !$0.0.choices.isEmpty }
        let kept = list.compactMap { downloads.title(for: $0.1) }
        if !missing.isEmpty {
            Button("Download \(name(season))", systemImage: "arrow.down.circle") {
                for (episode, playable) in missing {
                    downloads.download(playable, title: episode.title, subtitle: "\(show.title) · S\(episode.season) E\(episode.number)",
                                       language: language,
                                       height: (DownloadChoice.picked(of: episode.choices) ?? DownloadChoice.best(of: episode.choices))?.height ?? 0)
                }
            }
        }
        if !kept.isEmpty {
            RemoveSeason(name: "\(show.title) · \(name(season))", label: "Remove \(name(season)) Download…") {
                kept.forEach(downloads.remove)
            }
        }
    }

    /// Asks on the "…" button, as a single download's does.
    private struct RemoveSeason: View {
        let name, label: String
        let action: () -> Void
        @Environment(\.removeDownload) private var remove

        var body: some View { Button(label, systemImage: "minus.circle") { remove(name, action) } }
    }

    private func play(_ episode: Episodes.Episode, fromStart: Bool) {
        Task { await Player.shared.play(.episode(episode.id, picture: current.picture), fromStart: fromStart) }
    }
}

/// An episode in its season's row: its still with how far the person got across the foot, then which one it is and what
/// is left, its name and what happens. A tap on the still plays it, on its words opens its own page; holding it offers
/// the rest.
private struct PadEpisodeCard: View {
    let episode: Episodes.Episode
    let show: Library.Show
    let language: String

    private var playable: Playable { .episode(episode.id, picture: show.picture) }
    private var resumeAt: Double? { resumePoint(Viewing(position: episode.position, played: episode.played)) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button { play(fromStart: false) } label: {
                Artwork(id: episode.still ?? show.backdrop.map { "wide:" + $0 } ?? show.picture, title: "", symbol: "tv",
                        aspect: 16.0 / 9, radius: 12)
                    .overlay(alignment: .bottom) {
                        if let resumeAt, episode.runtime > 0 {
                            PictureBar(fraction: resumeAt / Double(episode.runtime), radius: 12)
                        }
                    }
                    .overlay(alignment: .topTrailing) { if episode.played { WatchedTick().padding(8) } }
                    .overlay { if !Player.shared.isWaiting(for: playable) { PlayMark(size: 44) } }
                    .contentShape(.rect)
            }
            .waitsToPlay(over: playable)
            .buttonStyle(Pressable())
            .accessibilityLabel("Play \(episode.season == 0 ? "Special" : "Episode") \(episode.number)")
            .accessibilityHint("Plays this episode")
            NavigationLink(value: EpisodeRoute(show: show, episode: episode, language: language)) {
                VStack(alignment: .leading, spacing: 0) {
                    HStack(spacing: 5) {
                        Facts(["\(episode.season == 0 ? "Special" : "Episode") \(episode.number)",
                               resumeAt.map { timeLeft(Double(episode.runtime) - $0) } ?? runtime(episode.runtime / 60)])
                            .monospacedDigit()
                        if Downloaded.shared.title(for: playable) != nil {
                            Image(systemName: "arrow.down").accessibilityLabel("On This iPad")
                        }
                        if let coming = Downloaded.shared.comingWords(for: playable) {
                            Image(systemName: "arrow.down.circle").accessibilityLabel("To this iPad")
                            Text(coming).monospacedDigit()
                        }
                    }
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .padding(.top, 10)
                    Text(episode.title).font(.headline).foregroundStyle(.primary).lineLimit(1).padding(.top, 2)
                    if let overview = episode.overview, !overview.isEmpty {
                        Text(overview).font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.leading)
                            .lineLimit(2, reservesSpace: true).padding(.top, 3)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .combine)
            .accessibilityHint("Shows what happens in it, and more")
        }
        .frame(width: PadLook.wide, alignment: .leading)
        .contextMenu {
            Button("Play", systemImage: "play.fill") { play(fromStart: false) }
            if resumeAt != nil { Button("Play from Beginning", systemImage: "arrow.counterclockwise") { play(fromStart: true) } }
            Divider()
            WatchedItems(playable: playable, viewing: Viewing(position: episode.position, played: episode.played))
            DownloadItems(playable: playable, title: episode.title, subtitle: "\(show.title) · S\(episode.season) E\(episode.number)",
                          language: language, choices: episode.choices)
        }
        .asksBeforeRemoving()
    }

    private func play(fromStart: Bool) {
        Task { await Player.shared.play(playable, fromStart: fromStart) }
    }
}

/// One episode's own page on the iPad, as a title's: its still under the bars, the show's name over the episode's,
/// which one it is, when it aired, how long it is and its file's quality, IMDb's score, all of what happens in it,
/// and Play; then who made it and its file in Information.
struct PadEpisode: View {
    let route: EpisodeRoute
    @Environment(Store.self) private var store
    @State private var abouts = EpisodeAbouts.shared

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
        let overview = about?.overview.isEmpty == false ? about?.overview ?? "" : episode.overview ?? ""
        PadHeroPage(below: 210) { height in
            PadHero(backdrop: episode.still ?? show.backdrop, height: height) {
                Text(show.title).font(.headline).foregroundStyle(.white.opacity(0.75)).readableOnPicture()
                Text(about?.title.isEmpty == false ? about?.title ?? episode.title : episode.title)
                    .font(.largeTitle.bold()).foregroundStyle(.white)
                    .lineLimit(2).minimumScaleFactor(0.7)
                    .frame(maxWidth: 640, alignment: .leading)
                    .readableOnPicture()
                    .padding(.top, 4)
                    .accessibilityAddTraits(.isHeader)
                PadFacts(parts: [episodeName(season: episode.season, number: episode.number), about?.airedWords ?? "",
                                 runtime(episode.runtime / 60), about?.certification ?? "", about?.file?.qualityNote ?? "",
                                 Downloaded.shared.title(for: playable) != nil ? "On This iPad" : ""])
                if let note = about?.file?.note { LesserNote(text: note, onPicture: true).padding(.top, 8) }
                if let ratings = about?.shownRatings, ratings.hasScores {
                    PlainRatings(ratings: ratings, font: .subheadline.weight(.semibold)).padding(.top, 12)
                }
                if !overview.isEmpty { PadOverview(text: overview, lines: 6).padding(.top, 14) }
                HStack(spacing: 12) {
                    Button { play(playable, fromStart: false) } label: {
                        PadPlayLabel(title: resumeAt == nil ? "Play" : "Resume",
                                     left: resumeAt.map { timeLeft(Double(episode.runtime) - $0) } ?? "")
                            .waitsToPlay(playable)
                    }
                    .buttonStyle(PadPrimaryButton())
                    .disabled(Player.shared.isBusy(besides: playable))
                    PadComingButton(playable: playable)
                    PadMoreButton {
                        if resumeAt != nil {
                            Button("Play from Beginning", systemImage: "arrow.counterclockwise") { play(playable, fromStart: true) }
                        }
                        Divider()
                        WatchedItems(playable: playable, viewing: Viewing(position: episode.position, played: episode.played))
                        DownloadItems(playable: playable, title: episode.title, subtitle: "\(show.title) · S\(episode.season) E\(episode.number)",
                                      language: route.language, choices: episode.choices)
                    }
                }
                .animation(Motion.layout, value: Downloaded.shared.wanted(playable) != nil)
                .padding(.top, 26)
            }
            PadInformation(rows: about?.information ?? [])
        }
        .navigationBarTitleDisplayMode(.inline)
        .serverItem()
        .task(id: episode.id) { await abouts.load(episode.id) }
    }

    private func play(_ playable: Playable, fromStart: Bool) {
        Task { await Player.shared.play(playable, fromStart: fromStart) }
    }
}

// MARK: Parts of both pages

/// "2017 · Science Fiction · 2 hr 44 min · R · 4K Dolby Vision", leaving out what is unknown.
struct PadFacts: View {
    let parts: [String]

    var body: some View {
        Facts(parts)
            .font(.subheadline)
            .foregroundStyle(.white.opacity(0.75))
            .monospacedDigit()
            .fixedSize(horizontal: false, vertical: true)     // On two lines with larger text, rather than cut.
            .readableOnPicture()
            .padding(.top, 16)
    }
}

/// The overview in three lines (`lines`), with More for the rest.
struct PadOverview: View {
    let text: String
    var lines = 3

    var body: some View {
        FoldedText(text: text, lines: lines)
            .font(.body)
            .foregroundStyle(.white.opacity(0.92))
            .readableOnPicture()
            .frame(maxWidth: 520, alignment: .leading)
    }
}

/// Play or Resume in the white button, with what is left after it in a quieter black. On one line, smaller where it must
/// be: Resume broke in two while the button grew from Play.
struct PadPlayLabel: View {
    let title: String
    var left = ""

    var body: some View {
        HStack(spacing: 8) {
            Label(title, systemImage: "play.fill")
            if !left.isEmpty { Text(left).fontWeight(.regular).foregroundStyle(.black.opacity(0.5)).monospacedDigit() }
        }
        .lineLimit(1)
        .minimumScaleFactor(0.5)
    }
}

/// The round "…" beside a page's white button: whatever else can be done with the title.
struct PadMoreButton<Items: View>: View {
    @ViewBuilder var items: () -> Items

    var body: some View {
        Menu(content: items) {
            Image(systemName: "ellipsis")
                .font(.headline)
                .keepsToItsRoom()
                .frame(width: 48, height: 48)
                .contentShape(.circle)
                .glassEffect(.regular.interactive(), in: .circle)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("More")
        .asksBeforeRemoving()
    }
}

/// Beside a movie's white button while it comes to this iPad: a ring for how far it has come, whose menu says how it is
/// going, with Stop Download.
private struct PadComingButton: View {
    let playable: Playable

    var body: some View {
        let downloads = Downloaded.shared
        if let wanted = downloads.wanted(playable) {
            let words = downloads.status(of: wanted, short: false)
            let state = downloads.state(of: playable)
            Menu {
                Section("To This iPad") {
                    Text(words)
                    if state != .downloading(1) {
                        Button("Stop Download", systemImage: "stop.circle") { downloads.cancel(playable) }
                    }
                }
            } label: {
                DownloadRing(fraction: { if case .downloading(let progress) = state { progress } else { downloads.soFar[wanted.id] ?? 0 } }())
                    .frame(width: 48, height: 48)
                    .contentShape(.circle)
                    .glassEffect(.regular.interactive(), in: .circle)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Downloading to This iPad")
            .accessibilityValue(words)
        }
    }
}

/// Titles like this one, from Discover. A tap opens one's page on the tab's stack.
struct PadMoreLikeThis: View {
    let titles: [SearchResults.Title]

    var body: some View {
        if !titles.isEmpty {
            PadShelf(title: "More Like This") {
                ForEach(titles, id: \.self) { DiscoverTile(title: $0).frame(width: PadLook.poster) }
            }
        }
    }
}

/// The file's details at the foot of a page: labels over values, in as many columns as fit.
struct PadInformation: View {
    let rows: [(String, String)]

    var body: some View {
        let shown = rows.filter { !$0.1.isEmpty }
        if !shown.isEmpty {
            VStack(alignment: .leading, spacing: 16) {
                Text("Information").font(.title2.bold()).accessibilityAddTraits(.isHeader)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 220), spacing: 24, alignment: .topLeading)], alignment: .leading,
                          spacing: 18) {
                    ForEach(shown, id: \.0) { row in
                        VStack(alignment: .leading, spacing: 3) {
                            Text(row.0).font(.subheadline).foregroundStyle(.secondary)
                            Text(row.1).font(.body)
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
            }
            .padding(.horizontal, PadLook.page)
        }
    }
}

/// Download to this iPad in a menu of what it can be, the size that suits it first; or stop or remove it, which asks on
/// what the menu belongs to (`asksBeforeRemoving`).
struct DownloadItems: View {
    let playable: Playable
    let title, subtitle: String
    var language = ""
    let choices: [DownloadChoice]
    @Environment(\.removeDownload) private var remove

    var body: some View {
        let downloads = Downloaded.shared
        switch downloads.state(of: playable) {
        case .none:
            if let picked = DownloadChoice.picked(of: choices) {
                Button("Download to This iPad", systemImage: "arrow.down.circle") {
                    downloads.download(playable, title: title, subtitle: subtitle, language: language, height: picked.height)
                }
            } else if let best = DownloadChoice.best(of: choices) {
                Menu("Download to This iPad", systemImage: "arrow.down.circle") {
                    Section("Best for This iPad") { item(best) }
                    Section { ForEach(choices.filter { $0 != best }) { item($0) } }
                }
            }
        case .waiting, .downloading:
            Button("Stop Download", systemImage: "stop.circle") { downloads.cancel(playable) }
        case .kept:
            if let kept = downloads.title(for: playable) {
                Button("Remove Download…", systemImage: "minus.circle") { remove(kept.name) { downloads.remove(kept) } }
            }
        }
    }

    private func item(_ choice: DownloadChoice) -> some View {
        Button {
            Downloaded.shared.download(playable, title: title, subtitle: subtitle, language: language, height: choice.height)
        } label: {
            Text(choice.label)
            if choice.size > 0 { Text((choice.height > 0 ? "About " : "") + Int64(choice.size).formatted(.byteCount(style: .file))) }
        }
    }
}

/// A book's Download in a menu, as a movie's: every format it has, the audiobook with the downloads and the ebook with
/// the reader; or Stop or Remove.
struct BookDownloadItems: View {
    let book: BookLibrary.Book
    @Environment(\.removeDownload) private var remove

    var body: some View {
        let downloads = Downloaded.shared
        let audio = book.audiobook.map { Playable.book($0.item, picture: book.picture) }
        let state = audio.map(downloads.state(of:)) ?? .none
        if let audio, state != .none, state != .kept {
            Button("Stop Download", systemImage: "stop.circle") { downloads.cancel(audio) }
        } else if downloads.isKept(book) {
            if let title = audio.flatMap(downloads.title(for:)) {
                // The ebook goes with it.
                Button("Remove Download…", systemImage: "minus.circle") { remove(book.title) { downloads.remove(title) } }
            } else if let ebook = book.ebook {
                Button("Remove Download", systemImage: "minus.circle") { Reader.shared.forget(ebook.item) }
            }
        } else {
            Button("Download to This iPad", systemImage: "arrow.down.circle") {
                if let audio, state == .none {
                    downloads.download(audio, title: book.title, subtitle: book.authors.joined(separator: ", "), height: 0)
                }
                if let ebook = book.ebook, !Reader.shared.kept.contains(ebook.item) {
                    Task { await Reader.shared.keep(ebook.item, audio: book.audiobook?.item, title: book.title) }
                }
            }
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
        guard let list = store.episodes[show.tvdbId], let episode = list.episodes.first(where: { $0.id == list.next }) ?? list.episodes.first else {
            return
        }
        await Player.shared.play(.episode(episode.id, picture: show.picture), fromStart: false)
    }
}
