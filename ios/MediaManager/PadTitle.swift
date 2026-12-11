import SwiftUI

// A movie's or a show's own page on the iPad, as the Mac's: its backdrop under the bars, its logo, one line of facts,
// the scores, the overview, one white button and a round "…"; then a show's episodes, More Like This, and the file's
// details at the foot. Offline, only what is on this iPad plays, and the rest of the page stays as last read.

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
        let resumeAt = MediaManager.resumeAt(movie.viewing, playable)
        PadHeroPage(below: 210) { height in
            PadHero(backdrop: movie.backdrop ?? about?.backdrop, height: height) {
                HeroMark(logo: store.movieLogos[movie.tmdbId] ?? nil, asking: !askedForLogo, title: movie.title, width: 360, height: 140)
                PadFacts(parts: [movie.year > 0 ? String(movie.year) : "", movie.genres.first ?? "",
                                 runtime(movie.runtime), movie.certification, movie.qualityNote,
                                 Downloaded.shared.state(of: playable) == .kept ? "On This iPad" : ""])
                if let ratings = about?.shownRatings, ratings.hasScores {
                    PlainRatings(ratings: ratings, font: .subheadline.weight(.semibold)).padding(.top, 12)
                }
                if !movie.overview.isEmpty { PadOverview(text: movie.overview).padding(.top, 14) }
                if store.isShown(movie) {
                    HStack(spacing: 12) {
                        Button { play(playable, fromStart: false) } label: {
                            PadPlayLabel(title: resumeAt == nil ? "Play" : "Resume",
                                         left: resumeAt.map { timeLeft(Double(movie.runtime * 60) - $0) } ?? "")
                                .waitsToPlay(playable)
                        }
                        .buttonStyle(PadPrimaryButton())
                        .disabled(Player.shared.isBusy(besides: playable))
                        PadMoreButton {
                            if resumeAt != nil {
                                Button("Play from Beginning", systemImage: "arrow.counterclockwise") { play(playable, fromStart: true) }
                            }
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
                    NotOnThisDevice(onPicture: true).padding(.top, 26)
                }
            }
            PadMoreLikeThis(titles: about?.more ?? [])
            PadInformation(rows: information(movie))
        }
        .navigationBarTitleDisplayMode(.inline)
        .serverItem()
        .deletes($deleting)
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
            ("Subtitles", languageNames(movie.subtitles)),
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

    private var current: Library.Show { store.library?.shows?.first { $0.tvdbId == show.tvdbId } ?? show }
    private var list: Episodes? { store.episodes[show.tvdbId] }
    /// Offline, only those on this iPad, and the next of them: else the first not watched, else the first.
    private var episodes: [Episodes.Episode] { (list?.episodes ?? []).filter { store.isShown($0) } }
    private var next: Episodes.Episode? {
        episodes.first { $0.id == list?.next } ?? (Reach.shared.isOnline ? nil : episodes.first { !$0.played } ?? episodes.first)
    }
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
                    } else if list == nil, show.owned > 0, Reach.shared.isOnline {
                        Button {} label: { PadPlayLabel(title: "Play") }.buttonStyle(PadPrimaryButton()).disabled(true)
                    } else if !Reach.shared.isOnline, episodes.isEmpty {
                        NotOnThisDevice(onPicture: true)
                    }
                    if Reach.shared.isOnline || !episodes.isEmpty {
                        PadMoreButton {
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
        .deletes($deleting)
        .task { await store.loadEpisodes(show) }
        .task(id: show.tmdbId) { if let id = show.tmdbId { await abouts.load("tv", id) } }
    }

    private func name(_ season: Int) -> String { season == 0 ? "Specials" : "Season \(season)" }

    private func resumeAt(_ episode: Episodes.Episode) -> Double? {
        MediaManager.resumeAt(Viewing(position: episode.position, played: episode.played), .episode(episode.id))
    }

    /// The season's episodes in a row under a menu of the seasons, or under its name when there is only one.
    private func episodeRow(_ season: Int) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Group {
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
            }
            .padding(.horizontal, PadLook.page)
            Shelf(spacing: 18, margin: PadLook.page) {
                ForEach(episodes.filter { $0.season == season }) { episode in
                    PadEpisodeCard(episode: episode, show: current, language: language)
                }
            }
        }
    }

    /// Download the season's episodes not yet on this iPad, each in the size that suits it, or remove those that are.
    @ViewBuilder private func seasonDownloads(_ season: Int) -> some View {
        let downloads = Downloaded.shared
        let show = current
        let list = episodes.filter { $0.season == season }.map { ($0, Playable.episode($0.id, picture: show.picture)) }
        let missing = list.filter { downloads.state(of: $0.1) == .none && !$0.0.choices.isEmpty }
        let kept = list.compactMap { downloads.title(for: $0.1) }
        if !missing.isEmpty, Reach.shared.isOnline {
            Button("Download \(name(season))", systemImage: "arrow.down.circle") {
                for (episode, playable) in missing {
                    downloads.download(playable, title: episode.title, subtitle: "\(show.title) · S\(episode.season) E\(episode.number)",
                                       language: language,
                                       height: (DownloadChoice.picked(of: episode.choices) ?? DownloadChoice.best(of: episode.choices))?.height ?? 0)
                }
            }
        }
        if !kept.isEmpty {
            Button("Remove \(name(season)) Download", systemImage: "minus.circle") { kept.forEach(downloads.remove) }
        }
    }

    private func play(_ episode: Episodes.Episode, fromStart: Bool) {
        Task { await Player.shared.play(.episode(episode.id, picture: current.picture), fromStart: fromStart) }
    }
}

/// An episode in its season's row: its still with how far the person got across the foot, then which one it is and what
/// is left, its name and what happens. A tap plays it; holding it offers the rest.
private struct PadEpisodeCard: View {
    let episode: Episodes.Episode
    let show: Library.Show
    let language: String

    private var playable: Playable { .episode(episode.id, picture: show.picture) }
    private var resumeAt: Double? { MediaManager.resumeAt(Viewing(position: episode.position, played: episode.played), playable) }

    var body: some View {
        Button { play(fromStart: false) } label: {
            VStack(alignment: .leading, spacing: 0) {
                Artwork(id: episode.still ?? show.backdrop.map { "wide:" + $0 } ?? show.picture, title: "", symbol: "tv",
                        aspect: 16.0 / 9, radius: 12)
                    .overlay(alignment: .bottom) {
                        // Watched: the whole bar, dimmed. Part way: how far.
                        if episode.played || (resumeAt != nil && episode.runtime > 0) {
                            PictureBar(fraction: episode.played ? 1 : (resumeAt ?? 0) / Double(episode.runtime), radius: 12)
                                .opacity(episode.played ? 0.5 : 1)
                        }
                    }
                HStack(spacing: 5) {
                    Text(["\(episode.season == 0 ? "Special" : "Episode") \(episode.number)",
                          resumeAt.map { timeLeft(Double(episode.runtime) - $0) } ?? runtime(episode.runtime / 60)]
                        .filter { !$0.isEmpty }.joined(separator: " · "))
                        .monospacedDigit()
                    if Downloaded.shared.state(of: playable) == .kept {
                        Image(systemName: "arrow.down").accessibilityLabel("On This iPad")
                    }
                }
                .font(.footnote)
                .foregroundStyle(.secondary)
                .padding(.top, 10)
                Text(episode.title).font(.headline).lineLimit(1).padding(.top, 2)
                if let overview = episode.overview, !overview.isEmpty {
                    Text(overview).font(.footnote).foregroundStyle(.secondary).lineLimit(2, reservesSpace: true).padding(.top, 3)
                }
            }
            .frame(width: PadLook.wide, alignment: .leading)
            .contentShape(.rect)
        }
        .waitsToPlay(over: playable)
        .buttonStyle(Pressable())
        .accessibilityElement(children: .combine)
        .accessibilityHint("Plays")
        .contextMenu {
            Button("Play", systemImage: "play.fill") { play(fromStart: false) }
            if resumeAt != nil { Button("Play from Beginning", systemImage: "arrow.counterclockwise") { play(fromStart: true) } }
            Divider()
            DownloadItems(playable: playable, title: episode.title, subtitle: "\(show.title) · S\(episode.season) E\(episode.number)",
                          language: language, choices: episode.choices)
        }
    }

    private func play(fromStart: Bool) {
        Task { await Player.shared.play(playable, fromStart: fromStart) }
    }
}

// MARK: Parts of both pages

/// "2017 · Science Fiction · 2 hr 44 min · R · 4K Dolby Vision", leaving out what is unknown.
struct PadFacts: View {
    let parts: [String]

    var body: some View {
        Text(parts.filter { !$0.isEmpty }.joined(separator: " · "))
            .font(.subheadline)
            .foregroundStyle(.white.opacity(0.75))
            .monospacedDigit()
            .padding(.top, 16)
    }
}

/// The overview in three lines; a tap shows the rest.
struct PadOverview: View {
    let text: String
    @State private var isOpen = false

    var body: some View {
        Text(text)
            .font(.body)
            .foregroundStyle(.white.opacity(0.92))
            .lineLimit(isOpen ? nil : 3)
            .frame(maxWidth: 520, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
            .contentShape(.rect)
            .onTapGesture { withAnimation(.snappy(duration: 0.2)) { isOpen.toggle() } }
            .accessibilityAddTraits(.isButton)
    }
}

/// Play or Resume in the white button, with what is left after it in a quieter black.
struct PadPlayLabel: View {
    let title: String
    var left = ""

    var body: some View {
        HStack(spacing: 8) {
            Label(title, systemImage: "play.fill")
            if !left.isEmpty { Text(left).fontWeight(.regular).foregroundStyle(.black.opacity(0.5)).monospacedDigit() }
        }
    }
}

/// The round "…" beside a page's white button: whatever else can be done with the title.
struct PadMoreButton<Items: View>: View {
    @ViewBuilder var items: () -> Items

    var body: some View {
        Menu(content: items) {
            Image(systemName: "ellipsis")
                .font(.headline)
                .frame(width: 48, height: 48)
                .contentShape(.circle)
                .glassEffect(.regular.interactive(), in: .circle)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("More")
    }
}

/// Titles like this one, from Discover. A tap opens one's page on the tab's stack. Nothing offline: each leads to a
/// page to ask for it.
struct PadMoreLikeThis: View {
    let titles: [SearchResults.Title]
    @Environment(\.openTitle) private var openTitle

    var body: some View {
        if !titles.isEmpty, Reach.shared.isOnline {
            PadShelf(title: "More Like This") {
                ForEach(titles, id: \.self) { title in DiscoverTile(title: title, choose: openTitle).frame(width: PadLook.poster) }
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

/// Download to this iPad in a menu of what it can be, the size that suits it first; or stop or remove it.
struct DownloadItems: View {
    let playable: Playable
    let title, subtitle: String
    var language = ""
    let choices: [DownloadChoice]

    var body: some View {
        let downloads = Downloaded.shared
        switch downloads.state(of: playable) {
        case .none:
            if Reach.shared.isOnline, let picked = DownloadChoice.picked(of: choices) {
                Button("Download to This iPad", systemImage: "arrow.down.circle") {
                    downloads.download(playable, title: title, subtitle: subtitle, language: language, height: picked.height)
                }
            } else if Reach.shared.isOnline, let best = DownloadChoice.best(of: choices) {
                Menu("Download to This iPad", systemImage: "arrow.down.circle") {
                    Section("Best for This iPad") { item(best) }
                    Section { ForEach(choices.filter { $0 != best }) { item($0) } }
                }
            }
        case .waiting, .downloading:
            Button("Stop Download", systemImage: "stop.circle") { downloads.cancel(playable) }
        case .kept:
            if let kept = downloads.title(for: playable) {
                Button("Remove Download", systemImage: "minus.circle") { downloads.remove(kept) }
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

    var body: some View {
        let downloads = Downloaded.shared
        let audio = book.audiobook.map { Playable.book($0.item, picture: book.picture) }
        let state = audio.map(downloads.state(of:)) ?? .none
        if let audio, state != .none, state != .kept {
            Button("Stop Download", systemImage: "stop.circle") { downloads.cancel(audio) }
        } else if downloads.isKept(book) {
            Button("Remove Download", systemImage: "minus.circle") {
                if let title = audio.flatMap(downloads.title(for:)) { downloads.remove(title) }
                if let ebook = book.ebook { Reader.shared.forget(ebook.item) }
            }
        } else if Reach.shared.isOnline {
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

/// A show's episode up next, or its first when it hasn't been started. Offline, of those on this iPad: the next one,
/// else the first not watched, else the first.
func playNext(of show: Library.Show, store: Store) {
    Task {
        if Reach.shared.isOnline, let next = store.upNext.first(where: { $0.show.tvdbId == show.tvdbId }) {
            return await Player.shared.play(.episode(next.episode.id, picture: show.picture), fromStart: false)
        }
        if store.episodes[show.tvdbId] == nil { await store.loadEpisodes(show) }
        guard let list = store.episodes[show.tvdbId] else { return }
        let episodes = list.episodes.filter { store.isShown($0) }
        let next = episodes.first { $0.id == list.next } ?? (Reach.shared.isOnline ? nil : episodes.first { !$0.played })
        guard let episode = next ?? episodes.first else { return }
        await Player.shared.play(.episode(episode.id, picture: show.picture), fromStart: false)
    }
}
