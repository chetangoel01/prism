import SwiftUI

/// A movie's page: its backdrop from edge to edge, its logo, what it is, Play or Resume, and the rest of what the
/// library knows of it below.
struct MoviePage: View {
    let movie: Library.Movie
    @Environment(Store.self) private var store

    /// As the library has it now: where the person got to changes as they watch.
    private var current: Library.Movie { store.library?.movies?.first { $0.tmdbId == movie.tmdbId } ?? movie }

    var body: some View {
        let movie = current, at = resumePoint(movie.viewing)
        ScrollView {
            VStack(alignment: .leading, spacing: 60) {
                ZStack(alignment: .bottomLeading) {
                    Backdrop(backdrop: movie.backdrop)
                    VStack(alignment: .leading, spacing: 18) {
                        TitleMark(logo: store.movieLogos[movie.tmdbId] ?? nil, title: movie.title)
                        Text(facts([movie.year > 0 ? String(movie.year) : "", movie.genres.prefix(2).joined(separator: ", "),
                                    runtime(movie.runtime), movie.certification, movie.qualityNote]))
                            .font(.callout).foregroundStyle(.secondary)
                        Text(movie.overview).font(.callout).lineLimit(4).frame(maxWidth: 1000, alignment: .leading)
                        HStack(spacing: 30) {
                            if movie.canPlay {
                                Button { play(fromStart: false) } label: {
                                    Label(at == nil ? "Play" : "Resume", systemImage: "play.fill")
                                }
                                .focused($isPlayFocused)
                                if at != nil {
                                    Button { play(fromStart: true) } label: { Label("Play from Beginning", systemImage: "arrow.counterclockwise") }
                                }
                            } else {
                                Button {} label: { Label("Getting Ready", systemImage: "hourglass") }.disabled(true)
                            }
                            if Watched.isOffered, let viewing = movie.viewing {
                                Button { Watched.shared.mark(.movie(movie.tmdbId), !viewing.played) } label: {
                                    Label(viewing.played ? "Mark as Unwatched" : "Mark as Watched",
                                          systemImage: viewing.played ? "circle" : "checkmark.circle")
                                }
                            }
                        }
                        .padding(.top, 12)
                        if let at, movie.runtime > 0 {
                            Text(timeLeft(Double(movie.runtime * 60) - at)).font(.caption).foregroundStyle(.secondary)
                        } else if !movie.canPlay {
                            Text(Library.Movie.canPlaySoon).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .padding(.horizontal, TVLook.margin)
                    .padding(.bottom, 50)
                    .focusSection()
                }
                .frame(height: 1000)
                Information(rows: [
                    ("Genres", movie.genres.joined(separator: ", ")),
                    ("Video", facts([movie.video?.resolution ?? "", movie.video?.range ?? "", movie.video?.codec ?? ""])),
                    ("Audio", facts([languageNames(movie.audio?.languages ?? []), movie.audio?.codec ?? "", movie.audio?.channels ?? ""])),
                    ("Subtitles", languageNames(movie.subtitles)),
                    ("Size", movie.size > 0 ? fileSize(movie.size) : ""),
                ])
            }
            .padding(.bottom, 80)
        }
        .defaultFocus($isPlayFocused, true)
        .ignoresSafeArea(edges: [.top, .horizontal])
        .task { await store.loadLogo(movie.tmdbId) }
    }

    @FocusState private var isPlayFocused: Bool

    private func play(fromStart: Bool) {
        Task { await Player.shared.play(.movie(movie.tmdbId, picture: movie.picture), fromStart: fromStart) }
    }
}

/// A show's page: its backdrop and logo, Play for the episode up next, then a season's episodes in a row.
struct ShowPage: View {
    let show: Library.Show
    @Environment(Store.self) private var store
    @State private var season: Int?
    @FocusState private var isPlayFocused: Bool

    private var list: Episodes? { store.episodes[show.tvdbId] }
    /// The seasons with an episode on the server, specials last.
    private var seasons: [Int] {
        let numbers = Set((list?.episodes ?? []).map(\.season))
        return numbers.sorted { ($0 == 0 ? Int.max : $0) < ($1 == 0 ? Int.max : $1) }
    }
    /// The episode Play plays: up next, else the first.
    private var next: Episodes.Episode? {
        guard let list else { return nil }
        return list.episodes.first { $0.id == list.next } ?? list.episodes.first
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 60) {
                ZStack(alignment: .bottomLeading) {
                    Backdrop(backdrop: show.backdrop)
                    VStack(alignment: .leading, spacing: 18) {
                        TitleMark(logo: show.logo, title: show.title)
                        Text(facts([show.year > 0 ? String(show.year) : "", show.genres.prefix(2).joined(separator: ", "), seasonCount(show),
                                    show.status == "ended" ? "Ended" : ""]))
                            .font(.callout).foregroundStyle(.secondary)
                        Text(show.overview).font(.callout).lineLimit(4).frame(maxWidth: 1000, alignment: .leading)
                        HStack(spacing: 30) {
                            Button { playNext(of: show, store: store) } label: { Label(playName, systemImage: "play.fill") }
                                .disabled(show.owned == 0)
                                .focused($isPlayFocused)
                        }
                        .padding(.top, 12)
                    }
                    .padding(.horizontal, TVLook.margin)
                    .padding(.bottom, 60)
                    .focusSection()
                }
                .frame(height: 820)
                VStack(alignment: .leading, spacing: 0) {
                    if seasons.count > 1 {
                        seasonPicker
                    } else if let season {
                        Text(season == 0 ? "Specials" : "Season \(season)").font(.title3.bold()).padding(.horizontal, TVLook.margin)
                    }
                    if let season { episodes(in: season) } else if list == nil { ProgressView().frame(maxWidth: .infinity) }
                }
                .padding(.top, 40)
            }
            .padding(.bottom, 80)
        }
        .defaultFocus($isPlayFocused, true)
        .ignoresSafeArea(edges: [.top, .horizontal])
        .task {
            await store.loadEpisodes(show)
            if season == nil { season = next?.season ?? seasons.first }
        }
        .onChange(of: seasons) { if season.map(seasons.contains) != true { season = next?.season ?? seasons.first } }
    }

    /// "Resume S2 E3", "Play S2 E4" or "Play".
    private var playName: String {
        guard let next else { return "Play" }
        return (next.position > 0 && !next.played ? "Resume" : "Play") + " S\(next.season) E\(next.number)"
    }

    /// Seasons as a row of the system's own buttons; focusing one shows its episodes, as Apple's TV app does.
    private var seasonPicker: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 20) {
                ForEach(seasons, id: \.self) { number in
                    Button(number == 0 ? "Specials" : "Season \(number)") { season = number }
                        .buttonStyle(.bordered)
                        .tint(number == season ? .white : nil)
                        .fontWeight(number == season ? .semibold : .regular)
                }
            }
            .padding(.horizontal, TVLook.margin)
            .padding(.vertical, 20)
        }
        .scrollClipDisabled()
        .focusSection()
    }

    private func episodes(in season: Int) -> some View {
        let episodes = (list?.episodes ?? []).filter { $0.season == season }
        return ScrollView(.horizontal) {
            LazyHStack(alignment: .top, spacing: TVLook.gap) {
                ForEach(episodes) { episode in
                    let total = Double(episode.runtime)
                    VStack(alignment: .leading, spacing: 10) {
                        Button { play(episode, fromStart: false) } label: {
                            WideCard(picture: episode.still.map { "wide:" + $0 } ?? show.backdrop.map { "wide:" + $0 },
                                     title: "\(episode.number). \(episode.title)",
                                     subtitle: facts([runtime(episode.runtime / 60), episode.played ? "Watched" : ""]),
                                     progress: episode.position > 0 && !episode.played && total > 0 ? episode.position / total : nil)
                        }
                        .buttonStyle(.borderless)
                        .contextMenu {
                            if episode.position > 0 {
                                Button("Play from Beginning", systemImage: "arrow.counterclockwise") { play(episode, fromStart: true) }
                            }
                            WatchedItems(playable: .episode(episode.id), viewing: Viewing(position: episode.position, played: episode.played))
                        }
                        if let overview = episode.overview, !overview.isEmpty {
                            Text(overview).font(.caption2).foregroundStyle(.secondary).lineLimit(3).frame(width: TVLook.wide, alignment: .leading)
                        }
                    }
                }
            }
            .padding(.horizontal, TVLook.margin)
            .padding(.vertical, 30)
        }
        .scrollClipDisabled()
        .focusSection()
    }

    private func play(_ episode: Episodes.Episode, fromStart: Bool) {
        Task { await Player.shared.play(.episode(episode.id, picture: show.picture), fromStart: fromStart) }
    }
}

/// A title's details in two columns, leaving out what the library doesn't know.
/// The remote can move down to it, so the page scrolls to show it; nothing else below the buttons takes focus.
private struct Information: View {
    let rows: [(String, String)]
    @FocusState private var isFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            Text("Information").font(.title3.bold())
            Grid(alignment: .leading, horizontalSpacing: 40, verticalSpacing: 12) {
                ForEach(rows.filter { !$0.1.isEmpty }, id: \.0) { name, value in
                    GridRow {
                        Text(name).foregroundStyle(.secondary)
                        Text(value)
                    }
                }
            }
            .font(.callout)
        }
        .padding(30)
        .background(.white.opacity(isFocused ? 0.08 : 0), in: .rect(cornerRadius: 24))
        .focusable()
        .focused($isFocused)
        .animation(.easeOut(duration: 0.2), value: isFocused)
        .padding(.horizontal, TVLook.margin - 30)
    }
}
