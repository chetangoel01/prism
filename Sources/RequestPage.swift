import SwiftUI

/// A title to ask for, as a page on the window's stack in a movie page's layout: its backdrop under the toolbar, the
/// facts, scores and overview, Request in the white capsule with the trailer beside it; then a show's seasons, why
/// its request isn't here yet, More Like This and Information. What Seerr says of it is read again after a refresh,
/// so the page follows a request or a delete.
struct RequestPage: View {
    let title: SearchResults.Title
    @Environment(Store.self) private var store
    @Environment(\.openURL) private var openURL
    @State private var asking: Asking
    @State private var deleting: Deletable?
    @State private var choosing: CopyChoice?
    @State private var abouts = Abouts.shared
    @State private var requests = RequestStore.shared

    /// `season` starts ticked alone, when the page was opened to ask for that one.
    init(title: SearchResults.Title, season: Int? = nil) {
        self.title = title
        _asking = State(initialValue: Asking(title, season: season))
    }

    private var about: TitleAbout? { abouts[title.type, title.id] }
    private var details: TitleDetails? { asking.details }
    /// Its request, while it is asked for and not all in the library.
    private var request: ActiveRequest? { requests.active.first { $0.type == title.type && $0.tmdbId == title.id } }

    /// Its page in the library, which has some of it: Your Requests lists a show until all of it is there.
    private var owned: TitleLink? {
        let library = LibraryStore.shared.library
        return title.type == "movie" ? library?.movies?.first { $0.tmdbId == title.id }.map { .movie($0.id) }
                                     : library?.shows?.first { $0.tmdbId == title.id }.map { .show($0.id) }
    }

    /// Radarr knows a movie by its TMDB number and Sonarr a show by its TVDB one.
    private var deletable: Deletable? {
        guard let request else { return nil }
        return title.type == "movie" ? .movie(tmdb: title.id) : request.tvdbId.map { .show(tvdb: $0) }
    }

    var body: some View {
        TitleScroll(below: title.type == "tv" ? 300 : 210) { height in
            Hero(backdrop: title.backdrop ?? about?.backdrop, height: height, bottom: 24) {
                HeroMark(logo: nil, asking: false, title: title.title, width: 360, height: 140)
                FactsLine(parts: facts)
                if let ratings = about?.shownRatings, ratings.hasScores { PlainRatings(ratings: ratings).padding(.top, 10) }
                let summary = title.summary.isEmpty ? details?.summary ?? "" : title.summary
                if !summary.isEmpty { Overview(text: summary).padding(.top, 14) }
                // As one, or a new button's words are in their new place while its shape is still on the way.
                actions.geometryGroup().padding(.top, 26)
                if !asking.line.isEmpty {
                    Text(asking.line)
                        .font(.system(size: 13))
                        .foregroundStyle(.white.opacity(0.7))
                        .readableOnPicture()
                        .frame(maxWidth: 480, alignment: .leading)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, 12)
                        .transition(.onceThereIsRoom)
                }
            }
            // The line that answers a press makes its room under the button: everything over it moves up, not at once.
            .animation(Motion.layout, value: asking.line)
            if title.type == "tv", let all = details?.seasons, !all.isEmpty { seasonGrid(all) }
            if let jobs = request?.looking, !jobs.isEmpty {
                WhyNotHere(name: "Why It Isn’t Here Yet", jobs: jobs) { choosing = $0 }
            }
            MoreLikeThis(titles: about?.more ?? [])
            Information(rows: information)
        }
        .navigationTitle(title.title)
        .deletes($deleting)
        .sheet(item: $choosing) { CopiesSheet(type: title.type, tmdb: title.id, name: title.title, season: $0.season) }
        .task(id: store.reloads) { await asking.read() }
        .task(id: store.reloads) { await requests.load() }
        .task { await abouts.load(title.type, title.id) }
        .task {
            // tests/screens.py: "send:sheet" presses Request once the title is read, then goes back once it has answered;
            // "send:stay" stays.
            guard let send = Preview.word("send"), send != "plus" else { return }
            for _ in 0..<50 where details == nil && asking.unread == nil { try? await Task.sleep(for: .milliseconds(100)) }
            await asking.send()
            guard send == "sheet" else { return }
            try? await Task.sleep(for: .seconds(1.5))
            if store.pages.count > 0 { store.pages.removeLast() }
        }
        .task(id: request?.looking.first?.id) {
            // tests/screens.py: "bypass:open" (and "bypass:allow", "bypass:confirm") opens Choose a Copy once the
            // selector's reason is in.
            guard Preview.word("bypass") != nil, choosing == nil, let job = request?.looking.first else { return }
            try? await Task.sleep(for: .seconds(1))
            choosing = CopyChoice(season: job.season)
        }
        .task(id: deletable != nil) {
            // tests/screens.py: "delete:ask" asks to take the request back, as Delete… in the "…" menu does; "delete:yes"
            // does it.
            guard Preview.word("delete") != nil, let deletable else { return }
            try? await Task.sleep(for: .seconds(2))
            deleting = deletable
        }
    }

    /// "2026 · Science Fiction · 2 hr 47 min · PG-13", or a show's seasons in place of its length.
    private var facts: [String] {
        let length = title.type == "movie" ? runtime(about?.runtime ?? 0)
            : (about?.seasons).map { $0 == 1 ? "1 season" : "\($0) seasons" } ?? ""
        return [title.year.isEmpty ? details?.year ?? "" : title.year, about?.genres.first ?? "", length, about?.certification ?? ""]
    }

    /// Request, or where it stands once there is nothing to ask for; the trailer beside it. Try Again after a read or a
    /// request that failed. A request that can be taken back has the "…" menu instead, with the trailer in it.
    private var actions: some View {
        HStack(spacing: 12) {
            if let state = asking.state {
                StatusCapsule(state: state)
            } else {
                Button { Task { await asking.press() } } label: {
                    Label(asking.button.name, systemImage: asking.button.symbol)
                }
                .buttonStyle(PrimaryButton())
                .disabled(!asking.canPress)
                .keyboardShortcut(.defaultAction)
            }
            if let deletable {
                MoreMenu {
                    if let owned {
                        Button(title.type == "movie" ? "Go to Movie" : "Go to Show", systemImage: title.symbol) { store.pages.append(owned) }
                        Divider()
                    }
                    if let trailer = about?.trailerURL {
                        Button("Trailer", systemImage: "play.rectangle") { openURL(trailer) }
                        Divider()
                    }
                    if title.type == "movie", let job = request?.looking.first {
                        Button("Choose a Copy…", systemImage: "list.bullet.rectangle") { choosing = CopyChoice(season: job.season) }
                        Divider()
                    }
                    Button("Delete…", systemImage: "trash", role: .destructive) { deleting = deletable }
                }
            } else if let trailer = about?.trailerURL {
                Button { openURL(trailer) } label: { Image(systemName: "play.fill") }
                    .buttonStyle(GlassButton(round: true))
                    .help("Trailer")
                    .accessibilityLabel("Trailer")
            }
            if asking.isBusy { ProgressView().controlSize(.small) }
        }
    }

    /// Every season not yet asked for starts ticked. One asked for or in the library stays ticked and can't be changed.
    private func seasonGrid(_ all: [TitleDetails.Season]) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline) {
                SectionHeader("Seasons")
                Spacer()
                if asking.requestable.count > 1, asking.state == nil {
                    let isAll = asking.seasons == asking.requestable
                    Button(isAll ? "Clear" : "Select All") { asking.seasons = isAll ? [] : asking.requestable }
                        .buttonStyle(QuietLink())
                        .disabled(asking.isSending)
                }
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 170), spacing: Look.gap, alignment: .leading)], alignment: .leading,
                      spacing: 12) {
                ForEach(all) { season in
                    Toggle(isOn: Binding(get: { asking.seasons.contains(season.number) || !season.requestable },
                                         set: { if $0 { asking.seasons.insert(season.number) } else { asking.seasons.remove(season.number) } })) {
                        VStack(alignment: .leading, spacing: 1) {
                            Text("Season \(season.number)")
                            Text(season.requestable ? "^[\(season.episodes) episode](inflect: true)" : "Requested or in your library")
                                .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                    .toggleStyle(.checkbox)
                    .disabled(!season.requestable || asking.state != nil || asking.isSending)
                }
            }
        }
        .padding(.horizontal, Look.page)
    }

    private var information: [(String, String)] {
        [("Request", request?.status ?? ""),
         ("Asked For", seasonNames(Set(request?.requests.flatMap(\.seasons) ?? []).sorted())),
         ("Network", title.type == "tv" ? about?.networks.joined(separator: ", ") ?? "" : ""),
         ("Streaming", about.map(streaming) ?? "")]
    }

    /// The person's own services first, said to be theirs: "Netflix, which you have. Also on Hulu." A service's other
    /// plans ("Netflix Standard with Ads") go with the one the person has.
    private func streaming(_ about: TitleAbout) -> String {
        let yours = about.yours ?? []
        let others = about.streaming.filter { name in !yours.contains { name.hasPrefix($0) } }
        let list = { (names: [String]) in names.formatted(.list(type: .and)) }
        if yours.isEmpty { return list(about.streaming) }
        return others.isEmpty ? "\(list(yours)), which you have" : "\(list(yours)), which you have. Also on \(list(others))."
    }
}

/// The selector's reasons, a season at a time, each with Choose a Copy: every copy found and what turned it down, to
/// download one anyway or let some rules go once. On a request's page, and on a show's for its seasons still to come.
struct WhyNotHere: View {
    let name: String
    let jobs: [RequestList.Looking]
    let choose: (CopyChoice) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            SectionHeader(name)
            ForEach(jobs.sorted { ($0.season ?? 0) < ($1.season ?? 0) }) { job in
                VStack(alignment: .leading, spacing: 3) {
                    if let season = job.season {
                        Text("Season \(season) · " + episodeNames(job.episodes)).font(.system(size: 13, weight: .semibold))
                    }
                    Text(job.words).font(.system(size: 13)).foregroundStyle(.secondary).textSelection(.enabled)
                    if let line = job.allowedLine { Text(line).font(.system(size: 13)).foregroundStyle(.secondary) }
                    Button("Choose a Copy…") { choose(CopyChoice(season: job.season)) }
                        .buttonStyle(.bordered)
                        .padding(.top, 6)
                }
                .frame(maxWidth: 640, alignment: .leading)
            }
        }
        .padding(.horizontal, Look.page)
    }
}

/// Where a title stands, in place of Request once it can't be asked for: "Requested", "In your library".
struct StatusCapsule: View {
    let state: String
    var symbol: String?

    var body: some View {
        Label(state, systemImage: symbol ?? mark(state) ?? "checkmark")
            .font(.system(size: 15, weight: .semibold))
            .padding(.horizontal, 22)
            .frame(height: 44)
            .glassEffect(.regular, in: .capsule)
    }
}
