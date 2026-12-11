import SwiftUI

// Discover on the iPad, as the Mac's: trending titles one at a time on a picture under the bars, what the person has
// asked for on one compact row, Trending with the top lists and Explore beside its name, the other rows, then the
// Browse cards. A title opens its page on the tab's own stack, to ask for it. The search tab searches Discover too.
// Offline, only what it needs.

struct PadDiscover: View {
    @Environment(Store.self) private var store
    @State private var genres: [Genre] = []
    @State private var path = NavigationPath()
    @State private var position = ScrollPosition()
    @State private var discovery: Discovery?
    @State private var browsed = Date.distantPast
    @State private var requests = RequestStore.shared
    @State private var quick = QuickRequests.shared
    @State private var deleting: Deletable?
    @State private var isScrolling = false
    @State private var browseWidth: CGFloat = 0

    var body: some View {
        let isOnline = Reach.shared.isOnline
        let featured = isOnline ? discovery?.featured ?? [] : []
        NavigationStack(path: $path) {
            PadHeroPage(hasHero: !featured.isEmpty, below: 392, position: $position, scrolling: { isScrolling = $0 }) { height in
                if !featured.isEmpty { PadFeatured(titles: featured, height: height, isScrolling: isScrolling, open: open) }
                if !isOnline {
                    // The placeholder says what it needs.
                } else if let problem = requests.failure, requests.list != nil {
                    Label(problem, systemImage: "exclamationmark.triangle.fill")
                        .symbolRenderingMode(.multicolor)
                        .padding(.horizontal, PadLook.page)
                }
                if isOnline, requests.list != nil || discovery != nil {
                    yourRequests
                    if let discovery {
                        trending(discovery).id("trending")
                        ForEach(discovery.because) { row("Because You Watched \($0.name)", $0.results) }
                        row("Coming Soon", discovery.coming, dated: true, wide: true).id("coming")
                        row("Popular Movies", discovery.movies, more: ExploreChoice())
                        row("Popular Shows", discovery.shows, more: ExploreChoice(type: "tv"))
                        services(discovery.services ?? []).id("services")
                    } else if requests.active.isEmpty, requests.upgrades.isEmpty {
                        ContentUnavailableView("Nothing Requested", systemImage: "plus.magnifyingglass",
                                               description: Text("Search for a movie, a show or a person to request it."))
                    }
                    browse(genres).id("genres")
                }
            }
            .overlay { placeholder }
            .overlay(alignment: .bottom) { QuickRequestBar() }
            .refreshable {
                await Screens.shared.load(["discover"], fresh: true)
                async let rows: Void = readRows(again: true)
                await requests.load()
                await rows
            }
            // Read again each time Discover comes back on show, so a request sent or deleted on a page shows.
            .task { await requests.load() }
            .task { await readRows() }
            // What is on the person's services, left out or put back (Settings' Discover): the helper leaves it out.
            .onChange(of: Preferences.shared.hidden) { Task { await readRows(again: true) } }
            .onChange(of: quick.sent) { Task { await requests.load() } }
            .task { if genres.isEmpty, let found: Genres = try? await Helper.call("genres") { genres = Genre.all(found) } }
            .onChange(of: requests.active.map(\.id)) { _, ids in
                // tests/phone-screens.py: "select:2" opens the second request's page.
                if path.isEmpty, let n = Preview.number("select"), ids.indices.contains(n - 1) { open(requests.active[n - 1]) }
            }
            .deletes($deleting)
            .serverItem()
            .libraryDestinations()
            .navigationDestination(for: ExploreChoice.self) { PadExplore(choice: $0, services: discovery?.services ?? []).serverItem() }
            .navigationDestination(for: ChartSummary.self) { PadChart(summary: $0).serverItem() }
        }
        .environment(\.openTitle) { path.append($0) }
        .pageHistory($path)
    }

    /// Something deliberate whenever there are no posters to show.
    @ViewBuilder private var placeholder: some View {
        if !Reach.shared.isOnline {
            EmptyScreen(title: "Discover Needs \(Helper.serverName)", symbol: "sparkle.magnifyingglass",
                        message: "Search and requests come back when \(Helper.serverName) can be reached.")
        } else if requests.list == nil, discovery == nil {
            if let failure = requests.failure {
                EmptyScreen(title: store.server.title, symbol: "wifi.exclamationmark", message: failure,
                            action: ("Try Again", { Task { await requests.load() } }))
            } else {
                ProgressView()
            }
        }
    }

    /// Every title asked for and not yet all in the library, then the movies waiting for a 4K copy, each on one quiet
    /// line. Holding one offers Delete….
    @ViewBuilder private var yourRequests: some View {
        let active = requests.active, upgrades = requests.upgrades
        if !active.isEmpty || !upgrades.isEmpty {
            VStack(alignment: .leading, spacing: 14) {
                SectionTitle("Your Requests")
                Shelf(spacing: 24, margin: PadLook.page) {
                    ForEach(active) { item in
                        let status = item.looking.isEmpty ? item.status ?? "" : "Looking for a copy"
                        Button { open(item) } label: {
                            PadRequestRow(picture: item.picture, symbol: item.symbol, title: item.title, status: status,
                                          problem: mark(status) == "nosign")
                        }
                        .buttonStyle(Pressable())
                        .contextMenu {
                            if let deletable = item.type == "movie" ? item.tmdbId.map({ Deletable.movie(tmdb: $0) })
                                                                    : item.tvdbId.map({ Deletable.show(tvdb: $0) }) {
                                Button("Delete…", systemImage: "trash", role: .destructive) { deleting = deletable }
                            }
                        }
                    }
                    ForEach(upgrades) { job in
                        Button {
                            if let tmdb = job.tmdbId {
                                open(SearchResults.Title(id: tmdb, type: "movie", title: job.title, year: "", summary: "", status: 5,
                                                         picture: job.picture))
                            }
                        } label: {
                            PadRequestRow(picture: job.picture, symbol: job.symbol, title: job.title, status: "Waiting for a 4K copy")
                        }
                        .buttonStyle(Pressable())
                    }
                }
            }
        }
    }

    /// Trending, with the top lists and Explore as quiet links on its right.
    @ViewBuilder private func trending(_ discovery: Discovery) -> some View {
        if !discovery.trending.isEmpty {
            VStack(alignment: .leading, spacing: 14) {
                header("Trending") {
                    HStack(spacing: 6) {
                        if let charts = discovery.charts, !charts.isEmpty {
                            Menu("Top Lists") {
                                ForEach(charts) { chart in Button(chart.name) { path.append(chart) } }
                            }
                            Text("·")
                        }
                        Button("Explore") { path.append(ExploreChoice()) }
                    }
                }
                Shelf(spacing: 18, margin: PadLook.page) {
                    ForEach(discovery.trending, id: \.self) { DiscoverTile(title: $0, choose: open).frame(width: PadLook.poster) }
                }
            }
        }
    }

    /// A row of titles to ask for, left out when Seerr gave none. See All opens Explore when `more` says how.
    @ViewBuilder private func row(_ title: String, _ titles: [SearchResults.Title], dated: Bool = false, wide: Bool = false,
                                  more: ExploreChoice? = nil) -> some View {
        if !titles.isEmpty {
            VStack(alignment: .leading, spacing: 14) {
                header(title) {
                    if let more { Button("See All") { path.append(more) } }
                }
                Shelf(spacing: 18, margin: PadLook.page) {
                    ForEach(titles, id: \.self) { item in
                        DiscoverTile(title: item, note: dated ? item.coming : nil, wide: wide, choose: open)
                            .frame(width: wide ? PadLook.wide : PadLook.poster)
                    }
                }
            }
        }
    }

    @ViewBuilder private func services(_ services: [StreamingService]) -> some View {
        if !services.isEmpty {
            VStack(alignment: .leading, spacing: 14) {
                SectionTitle("Streaming Services")
                Shelf(spacing: 14, margin: PadLook.page) {
                    ForEach(services) { service in
                        NavigationLink(value: ExploreChoice(service: service)) { ServiceTile(service: service) }.buttonStyle(Pressable())
                    }
                }
            }
        }
    }

    /// Ways into Explore as calm cards: the best rated and the newest, then each genre. All Filters opens Explore with
    /// every filter.
    private func browse(_ genres: [Genre]) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            header("Browse") { Button("All Filters") { path.append(ExploreChoice()) } }
            LazyVGrid(columns: BrowseStyle.columns(browseWidth, minimum: 230, spacing: 16), spacing: 16) {
                ForEach(BrowseStyle.lists, id: \.0) { name, choice in
                    NavigationLink(value: choice) { BrowseCard(name: name) }.buttonStyle(Pressable())
                }
                ForEach(genres, id: \.self) { genre in
                    NavigationLink(value: ExploreChoice(type: genre.movie == nil ? "tv" : "movie", genre: genre)) {
                        BrowseCard(name: genre.name)
                    }
                    .buttonStyle(Pressable())
                }
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { browseWidth = $0 }
            .padding(.horizontal, PadLook.page)
        }
    }

    /// A row's name, with quiet links on its right.
    private func header(_ title: String, @ViewBuilder links: () -> some View) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title).font(.title2.bold()).lineLimit(1).accessibilityAddTraits(.isHeader)
            Spacer(minLength: 12)
            links()
                .font(.body)
                .foregroundStyle(.secondary)
                .buttonStyle(.plain)
        }
        .padding(.horizontal, PadLook.page)
    }

    /// A title's page; one in the library opens its library page.
    private func open(_ title: SearchResults.Title) { path.append(title) }

    /// A request's page. One the selector couldn't name has no TMDB number, and no page.
    private func open(_ item: ActiveRequest) {
        guard let tmdb = item.tmdbId else { return }
        open(SearchResults.Title(id: tmdb, type: item.type, title: item.title, year: item.year, summary: "",
                                 status: item.status == "Partly in your library" ? 4 : 2, picture: item.picture))
    }

    /// Discover's rows: read again when pulled, or once they are a quarter of an hour old.
    private func readRows(again: Bool = false) async {
        guard again || discovery == nil || browsed.timeIntervalSinceNow < -900,
              let found: Discovery = try? await Helper.call("browse", timeout: 60) else { return }
        let first = discovery == nil
        if first { found.preview(choose: open) }
        (discovery, browsed) = (found, .now)
        // tests/phone-screens.py: "explore:top" opens Explore on Top Rated, "chart:imdb" a top list.
        if first, let order = Preview.word("explore") {
            path.append(ExploreChoice(order: ExploreChoice.Order(rawValue: order) ?? .popular))
        }
        if first, let id = Preview.word("chart"), let chart = found.charts?.first(where: { $0.id == id }) { path.append(chart) }
        // tests/phone-screens.py: "scroll:coming" shows Discover from Coming Soon down, "scroll:end" its bottom.
        if first, let row = Preview.word("scroll") {
            try? await Task.sleep(for: .seconds(1))
            if row == "end" { position.scrollTo(edge: .bottom) } else { position.scrollTo(id: row, anchor: .top) }
        }
    }
}

/// Trending titles on the picture at the top, one at a time, cross-fading every nine seconds unless the person is
/// scrolling, has the pointer on it or has Reduce Motion on: the name, facts, scores and first sentence, then Request
/// and the trailer. The name opens the title's page; a dot shows that one.
private struct PadFeatured: View {
    let titles: [SearchResults.Title]
    let height: CGFloat
    let isScrolling: Bool
    let open: (SearchResults.Title) -> Void
    @State private var index = 0
    @State private var isHovered = false
    @State private var abouts = Abouts.shared
    @State private var requests = QuickRequests.shared
    @Environment(\.openURL) private var openURL
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let title = titles[index % titles.count]
        let about = abouts[title.type, title.id]
        PadHero(backdrop: title.backdrop ?? about?.backdrop, height: height) {
            Text("Trending Now")
                .font(.caption.weight(.semibold))
                .textCase(.uppercase)
                .tracking(1.2)
                .foregroundStyle(.white.opacity(0.7))
            // No logo to make room for: the server has them only for the library's movies.
            Button { open(title) } label: { HeroMark(logo: nil, asking: false, title: title.title, width: 360) }
                .buttonStyle(.plain)
                .padding(.top, 12)
            PadFacts(parts: [title.year, about?.genres.first ?? "",
                             title.type == "movie" ? runtime(about?.runtime ?? 0)
                                                   : about?.seasons.map { $0 == 1 ? "1 season" : "\($0) seasons" } ?? ""])
            if let ratings = about?.shownRatings, ratings.hasScores {
                PlainRatings(ratings: ratings, font: .subheadline.weight(.semibold)).padding(.top, 12)
            }
            let overview = firstSentence(title.summary)
            if !overview.isEmpty { PadOverview(text: overview).padding(.top, 14) }
            actions(title, about).padding(.top, 26)
        }
        .id(title.id)
        .transition(.opacity)
        // Level with the buttons.
        .overlay(alignment: .bottomTrailing) { dots.padding(.trailing, PadLook.page).padding(.bottom, 48 + 15) }
        .onHover { isHovered = $0 }
        .task(id: title.id) { await abouts.load(title.type, title.id) }
        .task(id: titles.map(\.id)) { await turn() }
    }

    /// Request, or where it stands once it can't be asked for; the trailer beside it.
    private func actions(_ title: SearchResults.Title, _ about: TitleAbout?) -> some View {
        HStack(spacing: 12) {
            if requests.isAsked(title) || !title.canAsk {
                PadStatus(state: requests.isAsked(title) ? "Requested" : title.note)
            } else {
                Button { if title.type == "movie" { requests.request(title) } else { open(title) } } label: {
                    Label(title.type == "movie" ? "Request" : "Request Seasons", systemImage: "plus")
                }
                .buttonStyle(PadPrimaryButton())
            }
            if let trailer = about?.trailerURL {
                Button { openURL(trailer) } label: { Image(systemName: "play.fill") }
                    .buttonStyle(PadRoundButton())
                    .accessibilityLabel("Trailer")
            }
        }
    }

    /// Where the carousel is, in the system's page control.
    private var dots: some View {
        PageDots(count: titles.count, page: Binding(get: { index % titles.count }, set: { page in
            withAnimation(.easeInOut(duration: 0.5)) { index = page }
        }))
        .fixedSize()
    }

    private func turn() async {
        // tests/phone-screens.py photographs the first.
        guard titles.count > 1, Preview.word("tab") == nil else { return }
        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(9))
            if Task.isCancelled { return }
            if !isHovered, !isScrolling, !reduceMotion {
                withAnimation(.easeInOut(duration: 0.8)) { index = (index + 1) % titles.count }
            }
        }
    }
}

/// A request on Discover's row: a small poster, its name and one quiet line on where it stands, orange only for a
/// problem.
private struct PadRequestRow: View {
    let picture: String?
    let symbol, title, status: String
    var problem = false

    var body: some View {
        HStack(spacing: 12) {
            Artwork(id: picture, title: title, symbol: symbol, radius: 6).frame(width: 40)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.subheadline.weight(.semibold)).lineLimit(1)
                Text(status).font(.subheadline).lineLimit(1)
                    .foregroundStyle(problem ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary))
            }
            Spacer(minLength: 0)
        }
        .frame(width: 260, alignment: .leading)
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
    }
}

// MARK: A title to ask for

/// A title to ask for, pushed on the tab's stack as the Mac's page is: its backdrop under the bars, the facts, scores
/// and overview, Request in the white button with the trailer beside it; then a show's seasons, why its request isn't
/// here yet, More Like This and Information.
struct PadRequestPage: View {
    let title: SearchResults.Title
    @Environment(\.openURL) private var openURL
    @State private var details: TitleDetails?
    @State private var seasons: Set<Int> = []
    /// What Seerr said to the request, or why the title couldn't be read.
    @State private var result: String?
    @State private var isSending = false
    @State private var deleting: Deletable?
    @State private var abouts = Abouts.shared
    @State private var requests = RequestStore.shared
    @State private var position = ScrollPosition()
    @Environment(\.dismiss) private var dismiss

    /// Opens with the request state and seasons the server read ahead, when Discover's answers brought them; `read`
    /// asks for them again as it opens.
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
        PadHeroPage(below: title.type == "tv" ? 300 : 210, position: $position) { height in
            PadHero(backdrop: title.backdrop ?? about?.backdrop, height: height) {
                HeroMark(logo: nil, asking: false, title: title.title, width: 360, height: 140)
                PadFacts(parts: facts)
                if let ratings = about?.shownRatings, ratings.hasScores {
                    PlainRatings(ratings: ratings, font: .subheadline.weight(.semibold)).padding(.top, 12)
                }
                let summary = title.summary.isEmpty ? details?.summary ?? "" : title.summary
                if !summary.isEmpty { PadOverview(text: summary).padding(.top, 14) }
                actions.padding(.top, 26)
                if let line = result ?? (state == nil ? details?.message : nil), !line.isEmpty {
                    Text(line)
                        .font(.footnote)
                        .foregroundStyle(.white.opacity(0.7))
                        .frame(maxWidth: 480, alignment: .leading)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, 12)
                }
            }
            if title.type == "tv", let all = details?.seasons, !all.isEmpty { seasonGrid(all) }
            if let jobs = request?.looking, !jobs.isEmpty { reasons(jobs) }
            PadMoreLikeThis(titles: about?.more ?? [])
            PadInformation(rows: information)
        }
        .navigationBarTitleDisplayMode(.inline)
        .serverItem()
        .deletes($deleting)
        .task {
            await read()
            // tests/phone-screens.py: "send:sheet" presses Request, then goes back once it has answered.
            if Preview.word("send") == "sheet" {
                await send()
                try? await Task.sleep(for: .seconds(1.5))
                dismiss()
            }
        }
        .task { await requests.load() }
        .task {
            await abouts.load(title.type, title.id)
            // tests/phone-screens.py: "sheet:end" shows the foot of the page, once all of it is there.
            if Preview.word("sheet") == "end" {
                for _ in 0..<50 where details == nil && result == nil { try? await Task.sleep(for: .milliseconds(100)) }
                try? await Task.sleep(for: .seconds(1.5))
                position.scrollTo(edge: .bottom)
            }
        }
    }

    /// "2026 · Science Fiction · 2 hr 47 min · PG-13", or a show's seasons in place of its length.
    private var facts: [String] {
        let length = title.type == "movie" ? runtime(about?.runtime ?? 0)
            : (about?.seasons).map { $0 == 1 ? "1 season" : "\($0) seasons" } ?? ""
        return [title.year.isEmpty ? details?.year ?? "" : title.year, about?.genres.first ?? "", length, about?.certification ?? ""]
    }

    /// Request, or where it stands once there is nothing to ask for; the trailer beside it. A request that can be taken
    /// back has the "…" instead, with the trailer in it.
    private var actions: some View {
        HStack(spacing: 12) {
            if let state {
                PadStatus(state: state)
            } else {
                Button { Task { await send() } } label: {
                    Label(title.type == "tv" && details != nil ? seasonsName(seasons, of: Set(details?.seasons.map(\.number) ?? []))
                                                               : "Request", systemImage: "plus")
                }
                .buttonStyle(PadPrimaryButton())
                .disabled(!canSend)
            }
            if let deletable {
                PadMoreButton {
                    if let trailer = about?.trailerURL {
                        Button("Trailer", systemImage: "play.rectangle") { openURL(trailer) }
                        Divider()
                    }
                    Button("Delete…", systemImage: "trash", role: .destructive) { deleting = deletable }
                }
            } else if let trailer = about?.trailerURL {
                Button { openURL(trailer) } label: { Image(systemName: "play.fill") }
                    .buttonStyle(PadRoundButton())
                    .accessibilityLabel("Trailer")
            }
            if isSending { ProgressView() }
        }
    }

    /// Every season not yet asked for starts ticked. One asked for or in the library stays ticked and can't be changed.
    private func seasonGrid(_ all: [TitleDetails.Season]) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline) {
                Text("Seasons").font(.title2.bold()).accessibilityAddTraits(.isHeader)
                Spacer()
                if requestable.count > 1, state == nil {
                    Button(seasons == requestable ? "Clear" : "Select All") { seasons = seasons == requestable ? [] : requestable }
                        .buttonStyle(.plain)
                        .foregroundStyle(.secondary)
                        .disabled(isSending)
                }
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 260), spacing: 20, alignment: .leading)], alignment: .leading,
                      spacing: 4) {
                ForEach(all) { season in
                    let isOn = seasons.contains(season.number) || !season.requestable
                    Button {
                        if isOn { seasons.remove(season.number) } else { seasons.insert(season.number) }
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: isOn ? "checkmark.circle.fill" : "circle")
                                .font(.title2)
                                .foregroundStyle(isOn ? AnyShapeStyle(.primary) : AnyShapeStyle(.tertiary))
                            VStack(alignment: .leading, spacing: 1) {
                                Text("Season \(season.number)")
                                Text(season.requestable ? episodeCount(season.episodes) : "Asked for or in your library")
                                    .font(.footnote).foregroundStyle(.secondary).lineLimit(1)
                            }
                            Spacer(minLength: 0)
                        }
                        .frame(minHeight: 52)
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .disabled(!season.requestable || state != nil || isSending)
                    .accessibilityAddTraits(isOn ? .isSelected : [])
                }
            }
        }
        .padding(.horizontal, PadLook.page)
    }

    /// The selector's reasons, a season at a time.
    private func reasons(_ jobs: [RequestList.Looking]) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Why It Isn’t Here Yet").font(.title2.bold()).accessibilityAddTraits(.isHeader)
            ForEach(jobs.sorted { ($0.season ?? 0) < ($1.season ?? 0) }) { job in
                VStack(alignment: .leading, spacing: 3) {
                    if let season = job.season {
                        Text("Season \(season) · " + episodeNames(job.episodes)).font(.subheadline.weight(.semibold))
                    }
                    Text(job.reason).font(.subheadline).foregroundStyle(.secondary).textSelection(.enabled)
                }
                .frame(maxWidth: 640, alignment: .leading)
            }
        }
        .padding(.horizontal, PadLook.page)
    }

    private var information: [(String, String)] {
        [("Request", request?.status ?? ""),
         ("Asked For", seasonNames(Set(request?.requests.flatMap(\.seasons) ?? []).sorted())),
         ("Network", title.type == "tv" ? about?.networks.joined(separator: ", ") ?? "" : ""),
         ("Streaming", about?.streaming.joined(separator: ", ") ?? "")]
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
struct PadStatus: View {
    let state: String

    var body: some View {
        Label(state, systemImage: mark(state) ?? "checkmark")
            .font(.headline)
            .padding(.horizontal, 26)
            .frame(minHeight: 48)
            .glassEffect(.regular, in: .capsule)
    }
}

/// A round glass button beside a page's white one, such as the trailer's.
struct PadRoundButton: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline)
            .frame(width: 48, height: 48)
            .contentShape(.circle)
            .glassEffect(.regular.interactive(), in: .circle)
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .animation(.snappy(duration: 0.14), value: configuration.isPressed)
    }
}

/// A Discover title in the library opens its library page, as on the Mac; any other, its page to ask for it.
struct TitleDestination: View {
    let title: SearchResults.Title
    @Environment(Store.self) private var store

    var body: some View {
        if title.type == "movie", let movie = store.library?.movies?.first(where: { $0.tmdbId == title.id }) {
            PadMovie(movie: movie)
        } else if title.type == "tv", let show = store.library?.shows?.first(where: { $0.tmdbId == title.id }) {
            PadShow(show: show)
        } else {
            PadRequestPage(title: title)
        }
    }
}

/// UIKit's page control, which SwiftUI has only inside a paged TabView: white dots for the carousel on the picture.
private struct PageDots: UIViewRepresentable {
    let count: Int
    @Binding var page: Int

    func makeUIView(context: Context) -> UIPageControl {
        let control = UIPageControl()
        control.hidesForSinglePage = true
        control.pageIndicatorTintColor = .white.withAlphaComponent(0.45)
        control.currentPageIndicatorTintColor = .white
        control.addAction(UIAction { [coordinator = context.coordinator] action in
            if let control = action.sender as? UIPageControl { coordinator.page.wrappedValue = control.currentPage }
        }, for: .valueChanged)
        return control
    }

    func updateUIView(_ control: UIPageControl, context: Context) {
        context.coordinator.page = $page
        control.numberOfPages = count
        control.currentPage = page
    }

    func makeCoordinator() -> Coordinator { Coordinator(page: $page) }

    final class Coordinator {
        var page: Binding<Int>
        init(page: Binding<Int>) { self.page = page }
    }
}
