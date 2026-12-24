import SwiftUI

// Discover on the iPad, as the Mac's: trending titles one at a time on a picture under the bars, what the person has
// asked for on one compact row, Trending with the top lists and Explore beside its name, the other rows, then the
// Browse cards. A title opens its page on the tab's own stack, to ask for it. The search tab searches Discover too.

struct PadDiscover: View {
    @Environment(Store.self) private var store
    @State private var genres: [Genre] = []
    @State private var path = NavigationPath()
    @State private var position = ScrollPosition()
    @State private var discovery: Discovery?
    /// The rows couldn't be read: what can be, shows without them.
    @State private var rowsFailed = false
    @State private var browsed = Date.distantPast
    @State private var requests = RequestStore.shared
    @State private var isScrolling = false
    @State private var browseWidth: CGFloat = 0
    /// Nothing shows until the rows come, or can't: Your Requests alone would move down as the picture came above it.
    private var isReading: Bool { discovery == nil && !rowsFailed }

    var body: some View {
        let featured = discovery?.featured ?? []
        NavigationStack(path: $path) {
            PadHeroPage(hasHero: !featured.isEmpty, below: 392, position: $position, scrolling: { isScrolling = $0 }) { height in
                if !featured.isEmpty { PadFeatured(titles: featured, height: height, isScrolling: isScrolling) }
                if !isReading, let problem = store.withoutDocker ?? (requests.list != nil ? requests.failure : nil) {
                    Outcome(problem).padding(.horizontal, PadLook.page)
                }
                if !isReading, requests.list != nil || discovery != nil {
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
            .refreshable {
                await Screens.shared.load(["discover"], fresh: true)
                await readAgain()
            }
            // Read again each time Discover comes back on show, so a request sent or deleted on a page shows.
            .task { await requests.load() }
            .task { await readRows() }
            // What is on the person's services, left out or put back (Settings' Discover): the helper leaves it out.
            .onChange(of: Preferences.shared.hidden) { Task { await readRows(again: true) } }
            .task { if genres.isEmpty, let found: Genres = try? await Helper.call("genres") { genres = Genre.all(found) } }
            .onChange(of: requests.active.map(\.id)) { _, ids in
                // tests/phone-screens.py: "select:2" opens the second request's page.
                if path.isEmpty, let n = Preview.number("select"), ids.indices.contains(n - 1) { open(requests.active[n - 1]) }
            }
            .serverItem()
            .libraryDestinations()
            .navigationDestination(for: ExploreChoice.self) { PadExplore(choice: $0, services: discovery?.services ?? []).serverItem() }
            .navigationDestination(for: ChartSummary.self) { PadChart(summary: $0).serverItem() }
            // From the phone's Discover, which searches here too (`Places`).
            .navigationDestination(for: PersonSummary.self) { PadPerson(person: $0).serverItem() }
        }
        .opensTitles(on: $path)
        .pageHistory($path)
    }

    /// Something deliberate whenever there are no posters to show.
    @ViewBuilder private var placeholder: some View {
        if isReading {
            ProgressView()
        } else if requests.list == nil, discovery == nil {
            if let failure = requests.failure {
                EmptyScreen(title: store.server.title, symbol: "wifi.exclamationmark", message: failure,
                            action: ("Try Again", { Task { await readAgain() } }))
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
                        let deletable = item.type == "movie" ? item.tmdbId.map { Deletable.movie(tmdb: $0) }
                            : item.tvdbId.map { Deletable.show(tvdb: $0) }
                        Button { open(item) } label: {
                            PadRequestRow(picture: item.picture, symbol: item.symbol, title: item.title, status: status,
                                          problem: mark(status) == "nosign")
                        }
                        .buttonStyle(Pressable())
                        .contextMenu(deleting: deletable) {}
                    }
                    ForEach(upgrades) { job in
                        Button {
                            if let tmdb = job.tmdbId {
                                path.append(SearchResults.Title(id: tmdb, type: "movie", title: job.title, year: "", summary: "", status: 5,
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
                    ForEach(discovery.trending, id: \.self) { DiscoverTile(title: $0).frame(width: PadLook.poster) }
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
                        DiscoverTile(title: item, note: dated ? item.coming : nil, wide: wide)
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

    /// A request's page. One the selector couldn't name has none.
    private func open(_ item: ActiveRequest) {
        if let title = item.listed { path.append(TitleToAsk(title: title)) }
    }

    private func readAgain() async {
        async let rows: Void = readRows(again: true)
        await requests.load()
        await rows
    }

    /// Discover's rows: read again when pulled, or once they are a quarter of an hour old.
    private func readRows(again: Bool = false) async {
        guard again || discovery == nil || browsed.timeIntervalSinceNow < -900 else { return }
        guard let found: Discovery = try? await Helper.call("browse", timeout: 60) else {
            if discovery == nil, !Task.isCancelled { rowsFailed = true }
            return
        }
        rowsFailed = false
        let first = discovery == nil
        if first { found.preview { path.append($0) } }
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

/// Trending titles on the picture at the top, one at a time, cross-fading every nine seconds: the name, facts, scores and
/// first sentence, then Request and the trailer. The name opens the title's page; a dot shows that one.
private struct PadFeatured: View {
    let titles: [SearchResults.Title]
    let height: CGFloat
    let isScrolling: Bool
    @State private var index = 0
    @State private var isHovered = false
    @State private var abouts = Abouts.shared
    @State private var requests = QuickRequests.shared
    @Environment(\.openTitle) private var open
    @Environment(\.requestTitle) private var requestTitle
    @Environment(\.openURL) private var openURL

    var body: some View {
        let title = titles[index % titles.count]
        let about = abouts[title.type, title.id]
        PadHero(backdrop: title.backdrop ?? about?.backdrop, height: height) {
            Text("Trending Now")
                .font(.caption.weight(.semibold))
                .textCase(.uppercase)
                .tracking(1.2)
                .foregroundStyle(.white.opacity(0.7))
                .readableOnPicture()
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
        .overlay(alignment: .bottomTrailing) { PadDots(count: titles.count, index: $index) }
        .onHover { isHovered = $0 }
        .turns($index, among: titles.count, isHeld: isHovered || isScrolling)
        .task(id: title.id) {
            await abouts.load(title.type, title.id)
            // The next one at its largest, so it is sharp a moment after the picture turns to it.
            if let next = titles[(index + 1) % titles.count].backdrop { await Pictures.shared.prefetch("largest:" + next) }
        }
    }

    /// Request, or where it stands once it can't be asked for; the trailer beside it.
    private func actions(_ title: SearchResults.Title, _ about: TitleAbout?) -> some View {
        HStack(spacing: 12) {
            if requests.isAsked(title) || !title.canAsk {
                PadStatus(state: requests.isAsked(title) ? "Requested" : title.note)
            } else {
                Button { if title.type == "movie" { requests.request(title) } else { requestTitle(title, nil) } } label: {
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
                    .foregroundStyle(problem ? AnyShapeStyle(Color.amber) : AnyShapeStyle(.secondary))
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
    @Environment(\.openTitle) private var openTitle
    @Environment(Store.self) private var store
    @State private var asking: Asking
    @State private var deleting: Deletable?
    @State private var choosing: CopyChoice?
    @State private var abouts = Abouts.shared
    @State private var requests = RequestStore.shared
    @State private var position = ScrollPosition()
    @Environment(\.dismiss) private var dismiss

    /// `season` starts ticked alone, when the page was opened to ask for that one.
    init(title: SearchResults.Title, season: Int? = nil) {
        self.title = title
        _asking = State(initialValue: Asking(title, season: season))
    }

    private var about: TitleAbout? { abouts[title.type, title.id] }
    private var details: TitleDetails? { asking.details }
    /// Its request, while it is asked for and not all in the library.
    private var request: ActiveRequest? { requests.active.first { $0.type == title.type && $0.tmdbId == title.id } }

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
                // As one, or a new button's words are in their new place while its shape is still on the way.
                actions.geometryGroup().padding(.top, 26)
                if !asking.line.isEmpty {
                    Text(asking.line)
                        .font(.footnote)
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
            PadMoreLikeThis(titles: about?.more ?? [])
            PadInformation(rows: information)
        }
        .navigationBarTitleDisplayMode(.inline)
        .serverItem()
        .sheet(item: $choosing) {
            CopiesSheet(type: title.type, tmdb: title.id, name: title.title, season: $0.season).presentationSizing(.page)
        }
        .task(id: request?.looking.first?.id) {
            // tests/phone-screens.py: "bypass:open" (and "bypass:allow", "bypass:confirm") opens Choose a Copy once the
            // selector's reason is in.
            guard Preview.word("bypass") != nil, choosing == nil, let job = request?.looking.first else { return }
            try? await Task.sleep(for: .seconds(1))
            choosing = CopyChoice(season: job.season)
        }
        .task {
            await asking.read()
            // tests/phone-screens.py: "send:sheet" presses Request, then goes back once it has answered; "send:stay" stays.
            guard let send = Preview.word("send"), send != "plus" else { return }
            await asking.send()
            guard send == "sheet" else { return }
            try? await Task.sleep(for: .seconds(1.5))
            dismiss()
        }
        .task { await requests.load() }
        .task {
            await abouts.load(title.type, title.id)
            // tests/phone-screens.py: "sheet:end" shows the foot of the page, once all of it is there.
            if Preview.word("sheet") == "end" {
                for _ in 0..<50 where details == nil && asking.unread == nil { try? await Task.sleep(for: .milliseconds(100)) }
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

    /// Request, or where it stands once there is nothing to ask for; the trailer beside it. Try Again after a read or a
    /// request that failed. A request that can be taken back has the "…" instead, with the trailer in it.
    private var actions: some View {
        HStack(spacing: 12) {
            if let state = asking.state {
                PadStatus(state: state)
            } else {
                Button { Task { await asking.press() } } label: {
                    Label(asking.button.name, systemImage: asking.button.symbol)
                }
                .buttonStyle(PadPrimaryButton())
                .disabled(!asking.canPress)
            }
            if let deletable {
                PadMoreButton {
                    // Your Requests lists a show until all of it is in the library.
                    if store.movie(title) != nil || store.show(title) != nil {
                        Button(title.type == "movie" ? "Go to Movie" : "Go to Show", systemImage: title.symbol) { openTitle(title) }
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
                .deletes($deleting)
            } else if let trailer = about?.trailerURL {
                Button { openURL(trailer) } label: { Image(systemName: "play.fill") }
                    .buttonStyle(PadRoundButton())
                    .accessibilityLabel("Trailer")
            }
            if asking.isBusy { ProgressView() }
        }
    }

    /// Every season not yet asked for starts ticked. One asked for or in the library stays ticked and can't be changed.
    private func seasonGrid(_ all: [TitleDetails.Season]) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline) {
                Text("Seasons").font(.title2.bold()).accessibilityAddTraits(.isHeader)
                Spacer()
                if asking.requestable.count > 1, asking.state == nil {
                    let isAll = asking.seasons == asking.requestable
                    Button(isAll ? "Clear" : "Select All") { asking.seasons = isAll ? [] : asking.requestable }
                        .buttonStyle(.plain)
                        .foregroundStyle(.secondary)
                        .disabled(asking.isSending)
                }
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 260), spacing: 20, alignment: .leading)], alignment: .leading,
                      spacing: 4) {
                ForEach(all) { season in
                    let isOn = asking.seasons.contains(season.number) || !season.requestable
                    let isFixed = !season.requestable || asking.state != nil || asking.isSending
                    Button {
                        if isOn { asking.seasons.remove(season.number) } else { asking.seasons.insert(season.number) }
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: isOn ? "checkmark.circle.fill" : "circle")
                                .font(.title2)
                                .foregroundStyle(isOn && !isFixed ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary))
                            VStack(alignment: .leading, spacing: 1) {
                                Text("Season \(season.number)")
                                Text(season.requestable ? episodeCount(season.episodes) : "Requested or in your library")
                                    .font(.footnote).foregroundStyle(.secondary).lineLimit(1)
                            }
                            Spacer(minLength: 0)
                        }
                        .padding(.vertical, 5)     // Within the 52, until larger text fills it.
                        .frame(minHeight: 52)
                        .contentShape(.rect)
                    }
                    .buttonStyle(Pressable())     // The plain style would fade the words of one that can't be changed.
                    .disabled(isFixed)
                    .accessibilityAddTraits(isOn ? .isSelected : [])
                }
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
            .keepsToItsRoom()
            .frame(width: 48, height: 48)
            .contentShape(.circle)
            .glassEffect(.regular.interactive(), in: .circle)
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .animation(Motion.press, value: configuration.isPressed)
    }
}

/// Where a picture at the top is among the titles it turns through, level with its buttons. A dot shows that one.
struct PadDots: View {
    let count: Int
    @Binding var index: Int

    var body: some View {
        PageDots(count: count, page: Binding(get: { index % max(count, 1) }, set: { page in
            withAnimation(.easeOut(duration: 0.3)) { index = page }
        }))
        .fixedSize()
        .padding(.trailing, PadLook.page)
        .padding(.bottom, 48 + 15)
    }
}

extension View {
    /// Moves a picture at the top on to its next title after nine seconds, unless it is held, by a scroll or the pointer
    /// on it, or the person has Reduce Motion on. Another title on show, or letting go, starts the nine seconds again.
    func turns(_ index: Binding<Int>, among count: Int, isHeld: Bool) -> some View {
        modifier(Turns(index: index, count: count, isHeld: isHeld))
    }
}

private struct Turns: ViewModifier {
    @Binding var index: Int
    let count: Int, isHeld: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content.task(id: [index, count, isHeld || reduceMotion ? 1 : 0]) {
            // tests/phone-screens.py photographs the first.
            guard count > 1, !isHeld, !reduceMotion, Preview.word("tab") == nil else { return }
            try? await Task.sleep(for: .seconds(9))
            if !Task.isCancelled { withAnimation(.easeInOut(duration: 0.8)) { index = (index + 1) % count } }
        }
    }
}

/// UIKit's page control, which SwiftUI has only inside a paged TabView: white dots on a picture at the top.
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
