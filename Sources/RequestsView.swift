import SwiftUI

/// Where the Discover screen can go from its home.
enum Page: Hashable {
    case person(PersonSummary)
    case explore(ExploreChoice)
    case chart(ChartSummary)
}

struct RequestsView: View {
    @Environment(Store.self) private var store
    @State private var query = Preview.word("search") ?? ""
    @State private var results: SearchResults?
    @State private var genres: [Genre] = []
    /// Why the last search failed.
    @State private var failure: String?
    /// The words being looked for. Another search drops this one.
    @State private var searching: String?
    /// The words the results are for.
    @State private var searched = ""
    /// Changes with the list's contents, so each new list starts at the top.
    @State private var listID = 0
    @State private var position = ScrollPosition()
    @State private var deleting: Deletable?
    /// Discover's rows, when they were read and at which refresh.
    @State private var discovery: Discovery?
    @State private var browsed = Date.distantPast
    @State private var browsedAt = -1
    /// The first read of the rows didn't answer, so no picture is coming to fill the space kept for it.
    @State private var rowsFailed = false
    @State private var quick = QuickRequests.shared
    @State private var requests = RequestStore.shared
    /// The window's height, which the picture at the top takes most of.
    @State private var height: CGFloat = 800
    @State private var browseWidth: CGFloat = 0

    private var featured: [SearchResults.Title] { results == nil ? discovery?.featured ?? [] : [] }
    /// The rows are on their way, with a picture on top: its space is kept from the first frame, so Your Requests and
    /// the rest don't move down when it comes.
    private var awaitingHero: Bool {
        results == nil && discovery == nil && !rowsFailed && store.server == .answering
    }
    /// Leaves room under the picture for Your Requests and the names of the rows below.
    private var heroHeight: CGFloat { max(height - 392, 400) }

    var body: some View {
        home
            // The pages go on the window's stack (`store.pages`), over whichever screen is on show.
            .navigationDestination(for: Page.self) { page in
                Group {
                    switch page {
                    case .person(let person):
                        PersonPage(person: person, refresh: quick.sent, choose: open)
                    case .explore(let choice):
                        ExplorePage(choice: choice, services: discovery?.services ?? [], refresh: quick.sent, choose: open)
                    case .chart(let chart):
                        ChartPage(summary: chart, choose: open)
                    }
                }
                .arrivesAsPage()
            }
            .deletes($deleting)
            .whileOnShow(id: store.reloads) { await requests.load(for: [store.reloads], unlessReadIn: 30) }
            .whileOnShow(id: store.reloads) { await readRows() }
            // What is on the person's services, left out or put back (Settings → Discover): the helper leaves it out.
            .onChange(of: Preferences.shared.hidden) { Task { await readRows(again: true) } }
            .overlay(alignment: .bottom) { QuickRequestBar() }
            // Words typed in Movies or TV Shows that nothing there has.
            .onChange(of: store.toDiscover, initial: true) { _, words in
                guard let words else { return }
                (query, store.toDiscover) = (words, nil)
                store.isSearching = true     // The toolbar doesn't notice words put in its field from here.
                Task { await search() }
            }
            .task {
                if genres.isEmpty, let found: Genres = try? await Helper.call("genres") { genres = Genre.all(found) }
                // tests/screens.py starts with a search done and, if asked, a title's page open.
                guard Preview.word("search")?.isEmpty == false else { return }
                await search()
                if let n = Preview.number("open"), let results, results.results.indices.contains(n - 1) { open(results.results[n - 1]) }
            }
            .onChange(of: requests.active.map(\.id)) { _, ids in
                // tests/screens.py: "select:2" opens the second request's page.
                if store.pages.isEmpty, let n = Preview.number("select"), ids.indices.contains(n - 1) { open(requests.active[n - 1]) }
            }
    }

    private var home: some View {
        let featured = featured, heroed = !featured.isEmpty || awaitingHero
        return ScrollView {
            // Not lazy: under a picture about a window tall, a lazy stack let go of the rows at each return to the top
            // and built them again on the way down, a stall of about 200 ms each time on the server. Each row of
            // posters is built as it first comes into view instead, and kept.
            VStack(alignment: .leading, spacing: Look.section) {
                if !featured.isEmpty {
                    FeaturedHero(titles: featured, height: heroHeight, open: open)
                } else if heroed {
                    Hero(backdrop: nil, height: heroHeight) { EmptyView() }.accessibilityHidden(true)
                }
                // The banner above already says when the server is not answering.
                if let problem = failure ?? requests.failure, store.server == .answering, results != nil || requests.list != nil {
                    Outcome(problem)
                        .padding(.horizontal, Look.page)
                }
                if let results {
                    found(results)
                } else if requests.list != nil || discovery != nil {
                    yourRequests
                    if let discovery {
                        trending(discovery)
                        ForEach(discovery.because) { row("Because You Watched \($0.name)", $0.results) }
                        row("Coming Soon", discovery.coming, dated: true, wide: true).id("coming")
                        row("Popular Movies", discovery.movies, more: ExploreChoice())
                        row("Popular Shows", discovery.shows, more: ExploreChoice(type: "tv"))
                        if let services = discovery.services, !services.isEmpty {
                            WhenSeen {
                                Shelf(title: "Streaming Services") {
                                    ForEach(services) { service in
                                        Button { store.pages.append(Page.explore(ExploreChoice(service: service))) } label: {
                                            ServiceTile(service: service)
                                        }
                                        .buttonStyle(Pressable())
                                        .help("Movies on \(service.name)")
                                    }
                                }
                            }
                            .id("services")
                        }
                    } else if requests.active.isEmpty, requests.upgrades.isEmpty {
                        ContentUnavailableView("Nothing Requested", systemImage: "plus.magnifyingglass",
                                               description: Text("Search for a movie, a show or a person to request it."))
                            .padding(.vertical, 24)
                            .frame(maxWidth: .infinity)
                    }
                    // Not while the rows are on their way: Trending would take the tiles' place a moment later.
                    if discovery != nil || !awaitingHero { browse(genres) }
                }
            }
            .padding(.top, heroed ? 0 : Look.page / 2)
            .padding(.bottom, Look.page)
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .opacity(searching == nil ? 1 : 0.3)
            .allowsHitTesting(searching == nil)
        }
        .scrollPosition($position)
        // No scroll bar where the Mac shows them always: over the picture it reads as a stripe, and in a short window
        // its coming and going changed the rows' width and height in turn without end.
        .scrollIndicators(.never)
        .id(listID)
        // The picture runs under the toolbar, with the tabs on it.
        .ignoresSafeArea(.container, edges: heroed ? .top : [])
        .pictureUnderToolbar(heroed, until: heroHeight - 120, on: .requests)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
        .overlay { placeholder }
        .findable($query, prompt: "Find a movie, show or person") { Task { await search() } }
        .onChange(of: query) {
            guard query.isEmpty else { return }
            (searching, failure) = (nil, nil)
            if results != nil {
                results = nil
                listID += 1
            }
        }
    }

    /// Something deliberate whenever there are no posters to show.
    @ViewBuilder private var placeholder: some View {
        if searching != nil {
            ProgressView().controlSize(.large)
        } else if let results, results.results.isEmpty, results.people?.isEmpty ?? true, matching.isEmpty {
            let typed = query.trimmingCharacters(in: .whitespacesAndNewlines)
            if typed == searched {
                ContentUnavailableView.search(text: searched)
            } else {
                ContentUnavailableView("Search Discover", systemImage: "magnifyingglass",
                                       description: Text("Press Return to look for “\(typed)”."))
            }
        } else if results == nil, requests.list == nil, discovery == nil {
            Placeholder(isLoading: true, failure: requests.failure)
        }
    }

    /// Every title asked for and not yet all in the library, then the movies waiting for a 4K copy, each on one quiet
    /// line. The selector's reasons are in the tooltip and on the title's page; Delete… is in the right-click menu.
    @ViewBuilder private var yourRequests: some View {
        let active = requests.active, upgrades = requests.upgrades
        if !active.isEmpty || !upgrades.isEmpty {
            Shelf(title: "Your Requests") {
                ForEach(active) { item in
                    let status = item.line
                    Button { open(item) } label: {
                        RequestRow(picture: item.picture, symbol: item.symbol, title: item.title, status: status,
                                   problem: isTrouble(status))
                    }
                    .buttonStyle(Pressable())
                    .help([item.title, item.note].filter { !$0.isEmpty }.joined(separator: "\n"))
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
                        RequestRow(picture: job.picture, symbol: job.symbol, title: job.title, status: "Waiting for a 4K copy")
                    }
                    .buttonStyle(Pressable())
                    .help([job.title, job.words].joined(separator: "\n"))
                }
            }
        }
    }

    /// Trending, with the top lists and Explore as quiet links on its right.
    @ViewBuilder private func trending(_ discovery: Discovery) -> some View {
        if !discovery.trending.isEmpty {
            WhenSeen {
                Shelf {
                    HStack(alignment: .firstTextBaseline) {
                        SectionHeader("Trending")
                        Spacer()
                        HStack(spacing: 5) {
                            if let charts = discovery.charts, !charts.isEmpty {
                                Menu {
                                    ForEach(charts) { chart in Button(chart.name) { store.pages.append(Page.chart(chart)) } }
                                } label: {
                                    Text("Top Lists")
                                }
                                .menuStyle(.button)
                                .buttonStyle(QuietLink())
                                .menuIndicator(.hidden)
                                .fixedSize()
                                Text("·").font(.system(size: 13)).foregroundStyle(.secondary)
                            }
                            Button("Explore") { store.pages.append(Page.explore(ExploreChoice())) }.buttonStyle(QuietLink())
                        }
                    }
                } content: {
                    ForEach(discovery.trending, id: \.self) { DiscoverTile(title: $0, choose: open) }
                }
            }
        }
    }

    /// Genres whose name is what was searched for, or starts with it.
    private var matching: [Genre] {
        let typed = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return typed.count < 3 ? [] : genres.filter { $0.name.lowercased().hasPrefix(typed) }
    }

    @ViewBuilder private func found(_ results: SearchResults) -> some View {
        let people = results.people ?? []
        if !matching.isEmpty { browse(matching, searched: true) }
        if results.peopleFirst == true, !people.isEmpty { peopleShelf(people) }
        if !results.results.isEmpty {
            VStack(alignment: .leading, spacing: 16) {
                SectionHeader("Movies and Shows", count: results.results.count)
                TitleGrid(titles: results.results, choose: open)
            }
            .padding(.horizontal, Look.page)
        }
        if results.peopleFirst != true, !people.isEmpty { peopleShelf(people) }
    }

    private func peopleShelf(_ people: [PersonSummary]) -> some View {
        Shelf(title: "People", count: people.count) {
            ForEach(people, id: \.self) { person in
                Button { store.pages.append(Page.person(person)) } label: {
                    VStack(spacing: 8) {
                        Portrait(id: person.picture, name: person.name, size: 112)
                        VStack(spacing: 2) {
                            Text(person.name).font(.callout.weight(.medium)).lineLimit(2)
                            if !person.knownFor.isEmpty {
                                Text(person.knownFor).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            }
                        }
                        .multilineTextAlignment(.center)
                    }
                    .frame(width: 124)
                    .contentShape(.rect)
                }
                .buttonStyle(Pressable())
                .help(person.knownFor.isEmpty ? person.name : "\(person.name)\nKnown for \(person.knownFor)")
            }
        }
    }

    /// Ways into Explore as cards: the best rated and the newest, then each genre. All Filters opens Explore with every
    /// filter. In search results, only the genres whose name was typed.
    private func browse(_ genres: [Genre], searched: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .firstTextBaseline) {
                SectionHeader(searched ? "Genres" : "Browse")
                Spacer()
                if !searched { Button("All Filters") { store.pages.append(Page.explore(ExploreChoice())) }.buttonStyle(QuietLink()) }
            }
            LazyVGrid(columns: BrowseStyle.columns(browseWidth, minimum: 230, spacing: Look.gap), spacing: Look.gap) {
                if !searched {
                    ForEach(BrowseStyle.lists, id: \.0) { name, choice in
                        Button { store.pages.append(Page.explore(choice)) } label: { BrowseCard(name: name) }.buttonStyle(Pressable())
                    }
                }
                ForEach(genres, id: \.self) { genre in
                    Button { store.pages.append(Page.explore(ExploreChoice(type: genre.movie == nil ? "tv" : "movie", genre: genre))) } label: {
                        BrowseCard(name: genre.name)
                    }
                    .buttonStyle(Pressable())
                }
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { browseWidth = $0 }
        }
        .padding(.horizontal, Look.page)
        .id("browse")
    }


    /// A row of titles to request, left out when Seerr gave none. See All opens Explore when `more` says how.
    @ViewBuilder private func row(_ title: String, _ titles: [SearchResults.Title], dated: Bool = false, wide: Bool = false,
                                  more: ExploreChoice? = nil) -> some View {
        if !titles.isEmpty {
            WhenSeen {
                Shelf(title: title, more: more.map { choice in { () -> Void in store.pages.append(Page.explore(choice)) } }) {
                    ForEach(titles, id: \.self) { item in
                        DiscoverTile(title: item, note: dated ? item.coming : nil, wide: wide, choose: open)
                    }
                }
            }
        }
    }

    /// A title's page, to ask for it; one in the library opens its library page.
    private func open(_ title: SearchResults.Title) {
        store.pages.append(TitleLink.title(title))
    }

    /// A request's page. One the selector couldn't name has none.
    private func open(_ item: ActiveRequest) {
        if let title = item.listed { store.pages.append(TitleLink.request(title)) }
    }

    /// Discover's rows: read again after a refresh, once they are a quarter of an hour old, or `again`.
    private func readRows(again: Bool = false) async {
        guard again || discovery == nil || browsedAt != store.reloads || browsed.timeIntervalSinceNow < -900 else { return }
        guard let found: Discovery = try? await Helper.call("browse", timeout: 60) else {
            if discovery == nil, !Task.isCancelled { rowsFailed = true }
            return
        }
        rowsFailed = false
        let first = discovery == nil
        if first { found.preview(choose: open) }
        // The first rows fade in, under the picture's space kept for them.
        withAnimation(first ? Motion.appear : nil) { (discovery, browsed, browsedAt) = (found, .now, store.reloads) }
        // tests/screens.py: "explore:top" opens Explore on Top Rated, "chart:imdb" a top list.
        if first, let order = Preview.word("explore") {
            store.pages.append(Page.explore(ExploreChoice(order: ExploreChoice.Order(rawValue: order) ?? .popular)))
        }
        if first, let id = Preview.word("chart"), let chart = found.charts?.first(where: { $0.id == id }) {
            store.pages.append(Page.chart(chart))
        }
        // tests/screens.py: "scroll:coming" shows Discover from Coming Soon down, "scroll:services" from Streaming Services.
        if first, let row = Preview.word("scroll") {
            try? await Task.sleep(for: .seconds(1))
            position.scrollTo(id: row, anchor: .top)
        }
    }

    private func search() async {
        let wanted = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !wanted.isEmpty else { return }
        searching = wanted
        do {
            let found: SearchResults = try await Helper.call("search", ["query": wanted])
            guard searching == wanted else { return }
            (results, searched, searching, failure) = (found, wanted, nil, nil)
            listID += 1
        } catch {
            if searching == wanted { (searching, failure) = (nil, error.localizedDescription) }
        }
    }
}

func subtitle(_ type: String, _ more: String...) -> String {
    ([type == "movie" ? "Movie" : "Show"] + more).filter { !$0.isEmpty }.joined(separator: " · ")
}

/// A mark for the poster's corner, so the state shows at a glance.
func mark(_ status: String) -> String? {
    switch status {
    case "In your library": "checkmark"
    case "Partly in your library": "circle.lefthalf.filled"
    case "Requested", "Looking or downloading": "clock"
    case "Waiting for approval": "hourglass"
    case "Declined", "Blocked", "Failed": "nosign"
    // What became of it on a server without a selector (ActiveRequest.brief).
    case "Download failed", "Downloads are off", "No download client", "No search sites", "Search sites are off":
        "exclamationmark.triangle"
    case "No copy found yet", "Searching", "Not searched yet", "Not added yet", "Not out yet", "Not aired yet",
         "Not downloading", "Not monitored", "Not downloading yet": "clock"
    default: nil
    }
}

/// Whether a row's state is one that needs the person: declined, or stopped by something on the server.
func isTrouble(_ status: String) -> Bool { ["nosign", "exclamationmark.triangle"].contains(mark(status)) }

/// Movies and shows to ask for, as Discover's posters.
private struct TitleGrid: View {
    let titles: [SearchResults.Title]
    let choose: (SearchResults.Title) -> Void

    var body: some View {
        PosterGrid {
            ForEach(titles, id: \.self) { DiscoverTile(title: $0, choose: choose) }
        }
    }
}

/// A title in Discover, with a check or a clock on its corner once it is in the library or asked for. A click opens its
/// page, the library's once the library has any of it; the + in its middle under the pointer asks for a movie at once,
/// with a few seconds to undo, and opens a show's page to ask for its seasons.
struct DiscoverTile: View {
    let title: SearchResults.Title
    /// Under a wide card in place of the year: "Out Dec 16".
    var note: String?
    /// On its backdrop at 16:9 instead of its poster, as Coming Soon is.
    var wide = false
    let choose: (SearchResults.Title) -> Void

    @Environment(Store.self) private var store
    @State private var requests = QuickRequests.shared

    /// Written out, as the private state would make the one Swift writes private to this file.
    init(title: SearchResults.Title, note: String? = nil, wide: Bool = false, choose: @escaping (SearchResults.Title) -> Void) {
        (self.title, self.note, self.wide, self.choose) = (title, note, wide, choose)
    }

    var body: some View {
        let state = requests.isAsked(title) ? "Requested" : title.note
        let canAsk = title.canAsk && !requests.isAsked(title)
        Button { choose(title) } label: {
            if wide {
                WideCard(backdrop: title.backdrop, poster: title.picture, symbol: title.symbol, title: title.title,
                         note: note.flatMap { $0.isEmpty ? nil : $0 } ?? subtitle(title.type, title.year)) {
                    if let badge = mark(state) { Badge(symbol: badge) }
                } actions: {
                    if canAsk { plus }
                }
            } else {
                PosterCard(picture: title.picture, symbol: title.symbol, title: title.title, subtitle: subtitle(title.type, title.year)) {
                    if let badge = mark(state) { Badge(symbol: badge) }
                } actions: {
                    if canAsk { plus }
                }
            }
        }
        .buttonStyle(Pressable())
        .help([title.title, state, title.summary].filter { !$0.isEmpty }.joined(separator: "\n"))
        .contextMenu {
            Button(title.type == "movie" ? "Request" : "Request Seasons…", systemImage: "plus") { ask() }.disabled(!canAsk)
            Button("Show Details", systemImage: "info.circle") { choose(title) }
        }
    }

    private var plus: some View {
        HoverCircle(title: title.type == "movie" ? "Request" : "Request Seasons…", symbol: "plus", action: ask)
    }

    private func ask() {
        if title.type == "movie" { requests.request(title) } else { store.pages.append(TitleLink.request(title)) }
    }
}

/// Trending titles on the picture at the top, one at a time, turning every 9 seconds while the pointer is off it: the
/// name, facts, scores and first sentence, then Request and the trailer. The name opens the title's page.
private struct FeaturedHero: View {
    let titles: [SearchResults.Title]
    let height: CGFloat
    let open: (SearchResults.Title) -> Void
    @State private var index = 0
    @State private var isHovered = false
    @State private var abouts = Abouts.shared
    @State private var requests = QuickRequests.shared
    @Environment(Store.self) private var store
    @Environment(\.openURL) private var openURL

    var body: some View {
        let title = titles[index % titles.count]
        let about = abouts[title.type, title.id]
        Hero(backdrop: title.backdrop, height: height, bottom: 12) {
            Text("Trending Now")
                .font(.system(size: 12, weight: .semibold))
                .textCase(.uppercase)
                .tracking(1.2)
                .foregroundStyle(.white.opacity(0.7))
                .readableOnPicture()
            Button { open(title) } label: { HeroMark(logo: nil, asking: false, title: title.title, width: 360, height: 140) }
                .buttonStyle(.plain)
                .help("Show Details")
                .padding(.top, 12)
            FactsLine(parts: [title.year, about?.genres.first ?? "",
                              title.type == "movie" ? runtime(about?.runtime ?? 0) : about?.seasons.map { $0 == 1 ? "1 season" : "\($0) seasons" } ?? ""])
            if let ratings = about?.shownRatings, ratings.hasScores {
                PlainRatings(ratings: ratings).padding(.top, 10)
            } else if about == nil {
                // The ratings' line, kept while they are asked for, so the rows below don't move down when they come.
                Text(verbatim: " ").font(.system(size: 14, weight: .semibold)).padding(.top, 10).hidden()
            }
            let overview = firstSentence(title.summary)
            if !overview.isEmpty { Overview(text: overview).padding(.top, 14) }
            actions(title, about).padding(.top, 26)
        }
        .id(title.id)
        .transition(.opacity)
        .overlay(alignment: .bottomTrailing) { HeroDots(names: titles.map(\.title), index: $index, bottom: 12) }
        .onHover { isHovered = $0 }
        .turns($index, among: titles.count, isHeld: isHovered)
        .accessibilityElement(children: .contain)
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
                StatusCapsule(state: requests.isAsked(title) ? "Requested" : title.note)
            } else {
                Button { if title.type == "movie" { requests.request(title) } else { store.pages.append(TitleLink.request(title)) } } label: {
                    Label(title.type == "movie" ? "Request" : "Request Seasons", systemImage: "plus")
                }
                .buttonStyle(PrimaryButton())
            }
            if let trailer = about?.trailerURL {
                Button { openURL(trailer) } label: { Image(systemName: "play.fill") }
                    .buttonStyle(GlassButton(round: true))
                    .help("Trailer")
                    .accessibilityLabel("Trailer")
            }
        }
    }
}

/// A request on Discover's row: a small poster, its name and one quiet line on where it stands, amber only for a problem.
private struct RequestRow: View {
    let picture: String?
    let symbol, title, status: String
    var problem = false

    var body: some View {
        HStack(spacing: 12) {
            Picture(id: picture, title: title, symbol: symbol, width: 38)
                .shadow(color: .black.opacity(0.14), radius: 3, y: 1)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.system(size: 14, weight: .semibold)).lineLimit(1)
                Text(status).font(.system(size: 13)).lineLimit(1)
                    .foregroundStyle(problem ? AnyShapeStyle(Look.amber) : AnyShapeStyle(.secondary))
            }
            Spacer(minLength: 0)
        }
        .frame(width: 260, alignment: .leading)
        .contentShape(.rect)
    }
}

/// A round picture of a person, or their initials.
private struct Portrait: View {
    let id: String?
    let name: String
    let size: CGFloat

    var body: some View {
        ZStack {
            Circle().fill(.quaternary)
            if let image = id.flatMap({ Pictures.shared[$0] }) {
                Image(nsImage: image).resizable().scaledToFill().transition(.opacity)
            } else {
                Text(name.split(separator: " ").prefix(2).compactMap(\.first).map(String.init).joined())
                    .font(.system(size: size * 0.3, weight: .medium, design: .rounded))
                    .foregroundStyle(.secondary)
            }
        }
        .frame(width: size, height: size)
        .clipShape(.circle)
        .overlay { Circle().strokeBorder(.primary.opacity(0.1), lineWidth: 0.5) }
        .shadow(color: .black.opacity(0.16), radius: 4, y: 2)
        .animation(Motion.appear, value: id.flatMap { Pictures.shared[$0] } != nil)
        .accessibilityHidden(true)
        .task(id: id) { if let id { await Pictures.shared.load(id) } }
    }
}


/// Someone's movies and shows, best known first.
private struct PersonPage: View {
    let person: PersonSummary
    let refresh: Int
    let choose: (SearchResults.Title) -> Void
    @Environment(Store.self) private var store
    @State private var details: PersonDetails?
    @State private var failure: String?

    var body: some View {
        ScrollView {
            if let details {
                VStack(alignment: .leading, spacing: Look.section) {
                    header(details)
                    // A director's own films come first.
                    let sections = [("Appears In", details.cast), ("Directed", details.directing)]
                    ForEach(details.department == "Directing" ? sections.reversed() : sections, id: \.0) { title, titles in
                        if !titles.isEmpty {
                            VStack(alignment: .leading, spacing: 16) {
                                SectionHeader(title, count: titles.count)
                                TitleGrid(titles: titles, choose: choose)
                            }
                        }
                    }
                }
                .padding(Look.page)
                .frame(maxWidth: .infinity, alignment: .topLeading)
            }
        }
        .background(alignment: .top) { Backdrop(picture: person.picture).frame(height: 300).ignoresSafeArea() }
        .overlay { if details == nil { Placeholder(isLoading: true, failure: failure) } }
        .overlay(alignment: .bottom) { QuickRequestBar() }
        .navigationTitle(person.name)
        .task(id: "\(store.reloads) \(refresh)") {
            do {
                details = try await Helper.call("person", ["id": person.id], timeout: 60)
                failure = nil
            } catch {
                failure = error.localizedDescription
            }
        }
    }

    private func header(_ details: PersonDetails) -> some View {
        HStack(alignment: .center, spacing: 22) {
            Portrait(id: details.picture ?? person.picture, name: details.name, size: 128)
            VStack(alignment: .leading, spacing: 6) {
                Text(details.name).font(.largeTitle.bold())
                let born = (try? Date(details.born, strategy: .iso8601.year().month().day()))?
                    .formatted(Date.FormatStyle(date: .long, time: .omitted, timeZone: .gmt))
                let facts = [details.department, born.map { "Born \($0)" } ?? "", details.place].filter { !$0.isEmpty }
                if !facts.isEmpty { Facts(facts).foregroundStyle(Look.onBackdrop) }
                if !details.biography.isEmpty {
                    Text(details.biography).lineLimit(4).fixedSize(horizontal: false, vertical: true).help(details.biography)
                        .frame(maxWidth: 640, alignment: .leading)
                        .padding(.top, 4)
                }
            }
        }
    }
}
