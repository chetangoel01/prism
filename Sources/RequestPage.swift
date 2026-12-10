import SwiftUI

/// A title to ask for, as a page on the window's stack in a movie page's layout: its backdrop under the toolbar, the
/// facts, scores and overview, Request in the white capsule with the trailer beside it; then a show's seasons, why
/// its request isn't here yet, More Like This and Information. What Seerr says of it is read again after a refresh,
/// so the page follows a request or a delete.
struct RequestPage: View {
    let title: SearchResults.Title
    @Environment(Store.self) private var store
    @Environment(\.openURL) private var openURL
    @State private var details: TitleDetails?
    @State private var seasons: Set<Int> = []
    /// What Seerr said to the request, or why the title couldn't be read.
    @State private var result: String?
    @State private var isSending = false
    @State private var deleting: Deletable?
    @State private var abouts = Abouts.shared
    @State private var requests = RequestStore.shared

    // Written out: private state makes the one Swift writes private to this file. Opens with the request state and
    // seasons the server read ahead, when Discover's answers brought them; `read` asks for them again as it opens.
    init(title: SearchResults.Title) {
        self.title = title
        let kept: TitleDetails? = Screens.shared.peek("title", ["type": title.type, "id": title.id])
        _details = State(initialValue: kept)
        _seasons = State(initialValue: kept.map { Preferences.startingSeasons($0.requestable) } ?? [])
    }

    private var about: TitleAbout? { abouts[title.type, title.id] }
    /// Its request, while it is asked for and not all in the library.
    private var request: ActiveRequest? { requests.active.first { $0.type == title.type && $0.tmdbId == title.id } }
    private var requestable: Set<Int> { details?.requestable ?? [] }
    private var canSend: Bool { details?.canRequest == true && !isSending && (title.type == "movie" || !seasons.isEmpty) }

    /// "Requested" or "In your library", once there is nothing to ask for.
    private var state: String? {
        guard let details, !details.canRequest else { return nil }
        let note = SearchResults.Title.note(details.status ?? title.status)
        return note.isEmpty ? nil : note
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
                actions.padding(.top, 26)
                if let line = result ?? (state == nil ? details?.message : nil), !line.isEmpty {
                    Text(line)
                        .font(.system(size: 13))
                        .foregroundStyle(.white.opacity(0.7))
                        .frame(maxWidth: 480, alignment: .leading)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, 12)
                }
            }
            if title.type == "tv", let all = details?.seasons, !all.isEmpty { seasonGrid(all) }
            if let jobs = request?.looking, !jobs.isEmpty { reasons(jobs) }
            MoreLikeThis(titles: about?.more ?? [])
            Information(rows: information)
        }
        .navigationTitle(title.title)
        .deletes($deleting)
        .task(id: store.reloads) { await read() }
        .task(id: store.reloads) { await requests.load() }
        .task { await abouts.load(title.type, title.id) }
        .task {
            // tests/screens.py: "send:sheet" presses Request once the title is read, then goes back once it has answered.
            guard Preview.word("send") == "sheet" else { return }
            for _ in 0..<50 where details == nil && result == nil { try? await Task.sleep(for: .milliseconds(100)) }
            await send()
            try? await Task.sleep(for: .seconds(1.5))
            if store.pages.count > 0 { store.pages.removeLast() }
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

    /// Request, or where it stands once there is nothing to ask for; the trailer beside it. A request that can be taken
    /// back has the "…" menu instead, with the trailer in it.
    private var actions: some View {
        HStack(spacing: 12) {
            if let state {
                StatusCapsule(state: state)
            } else {
                Button { Task { await send() } } label: {
                    Label(title.type == "tv" && details != nil ? seasonsName(seasons, of: Set(details?.seasons.map(\.number) ?? []))
                                                               : "Request", systemImage: "plus")
                }
                .buttonStyle(PrimaryButton())
                .disabled(!canSend)
                .keyboardShortcut(.defaultAction)
            }
            if let deletable {
                MoreMenu {
                    if let trailer = about?.trailerURL {
                        Button("Trailer", systemImage: "play.rectangle") { openURL(trailer) }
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
            if isSending { ProgressView().controlSize(.small) }
        }
    }

    /// Every season not yet asked for starts ticked. One asked for or in the library stays ticked and can't be changed.
    private func seasonGrid(_ all: [TitleDetails.Season]) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline) {
                SectionHeader("Seasons")
                Spacer()
                if requestable.count > 1, state == nil {
                    Button(seasons == requestable ? "Clear" : "Select All") { seasons = seasons == requestable ? [] : requestable }
                        .buttonStyle(QuietLink())
                        .disabled(isSending)
                }
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 170), spacing: Look.gap, alignment: .leading)], alignment: .leading,
                      spacing: 12) {
                ForEach(all) { season in
                    Toggle(isOn: Binding(get: { seasons.contains(season.number) || !season.requestable },
                                         set: { if $0 { seasons.insert(season.number) } else { seasons.remove(season.number) } })) {
                        VStack(alignment: .leading, spacing: 1) {
                            Text("Season \(season.number)")
                            Text(season.requestable ? "^[\(season.episodes) episode](inflect: true)" : "Asked for or in your library")
                                .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                    .toggleStyle(.checkbox)
                    .disabled(!season.requestable || state != nil || isSending)
                }
            }
        }
        .padding(.horizontal, Look.page)
    }

    /// The selector's reasons, a season at a time.
    private func reasons(_ jobs: [RequestList.Looking]) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            SectionHeader("Why It Isn’t Here Yet")
            ForEach(jobs.sorted { ($0.season ?? 0) < ($1.season ?? 0) }) { job in
                VStack(alignment: .leading, spacing: 3) {
                    if let season = job.season {
                        Text("Season \(season) · " + episodeNames(job.episodes)).font(.system(size: 13, weight: .semibold))
                    }
                    Text(job.reason).font(.system(size: 13)).foregroundStyle(.secondary).textSelection(.enabled)
                }
                .frame(maxWidth: 640, alignment: .leading)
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

    private func read() async {
        do {
            let found: TitleDetails = try await Helper.call("title", ["type": title.type, "id": title.id])
            // Ticks made since the page opened stay, unless the seasons that can be asked for changed.
            if details == nil || found.requestable != requestable { seasons = Preferences.startingSeasons(found.requestable) }
            details = found
        } catch is CancellationError {
        } catch {
            result = error.localizedDescription
        }
    }

    private func send() async {
        guard canSend else { return }
        isSending = true
        defer { isSending = false }
        do {
            let reply: RequestOutcome = try await Helper.call("request", [
                "type": title.type, "id": title.id,
                "seasons": title.type == "tv" ? seasons.sorted() : NSNull()], timeout: 60)
            result = [reply.message, reply.detail].compactMap(\.self).joined(separator: " ")
            if !["unavailable", "failed"].contains(reply.outcome) { QuickRequests.shared.requested(title) }
        } catch {
            result = changeProblem(error)
        }
        await read()
        await requests.load()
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
