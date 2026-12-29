import SwiftUI

/// Discover: what's trending, coming and like what the person watched, what they have asked for and isn't in the
/// library yet, and a search for movies, shows, books and people, laid out as the search tab in Apple's TV app. The
/// search finds what the library has as the person types, and the rest once they press Search, as the iPad's does.
struct RequestsScreen: View {
    @Environment(Store.self) private var store
    @State private var query = Preview.word("search") ?? ""
    @State private var results: SearchResults?
    /// The words being looked for in Discover. Another search, or other words typed, drops this one.
    @State private var searching: String?
    @State private var requests = RequestStore.shared
    @State private var genres: [Genre] = []
    /// The title tests/phone-screens.py opens.
    @State private var chosen: SearchResults.Title?
    @State private var selected: ActiveRequest?
    @State private var path = NavigationPath()
    @State private var discovery: Discovery?
    @State private var rowsFailed = false
    @State private var browsed = Date.distantPast
    @State private var position = ScrollPosition()
    @State private var shownChart: String?
    @State private var browseWidth: CGFloat = 0
    @Environment(\.horizontalSizeClass) private var sizeClass

    private var typed: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }
    /// Nothing shows until the rows come, or can't: Your Requests or Browse alone would move down as they came.
    private var isReading: Bool { discovery == nil && !rowsFailed }

    var body: some View {
        let owned = store.owned(matching: typed)
        let more = (results?.results ?? []).without(owned)
        NavigationStack(path: $path) {
            ScrollView {
                VStack(alignment: .leading, spacing: 28) {
                    if !typed.isEmpty {
                        found(owned, more)
                    } else if !isReading {
                        if let words = store.withoutDocker { Outcome(words).font(.subheadline).pageMargins() }
                        if let featured = discovery?.featured, !featured.isEmpty { FeaturedCarousel(titles: featured) }
                        asked
                        if let discovery {
                            row("Trending", discovery.trending).id("trending")
                            charts(discovery.charts ?? []).id("charts")
                            ForEach(discovery.because) { row("Because You Watched \($0.name)", $0.results) }
                            row("Coming Soon", discovery.coming, dated: true, wide: true).id("coming")
                            row("Popular Movies", discovery.movies, more: ExploreChoice()).id("movies")
                            row("Popular Shows", discovery.shows, more: ExploreChoice(type: "tv")).id("shows")
                            servicesShelf(discovery.services ?? []).id("services")
                        }
                        browse(genres).id("genres")
                    }
                }
                .padding(.vertical, 8)
                .fillsPage()
            }
            .scrollPosition($position)
            .overlay { placeholder(owned, more) }
            .overlay(alignment: .bottom) { QuickRequestBar() }
            .navigationTitle("Discover")
            .serverItem()
            // Always on show: a page this long hides it until it is pulled down, and this is the phone's one search for
            // everything.
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Movies, Shows, Books and People")
            .onSubmit(of: .search) { Task { await search() } }
            .onChange(of: query) { (results, searching) = (nil, nil) }
            .onChange(of: typed.isEmpty) { position.scrollTo(edge: .top) }
            .refreshable {
                await store.pulled("discover") { await readAgain() }
            }
            .task { await requests.load() }
            .task { await readRows() }
            // What is on the person's services, left out or put back (Settings' Discover): the helper leaves it out.
            .onChange(of: Preferences.shared.hidden) { Task { await readRows(again: true) } }
            .task {
                if let found: Genres = try? await Helper.call("genres") { genres = Genre.all(found) }
                // tests/phone-screens.py starts with a search done, or a title open.
                if !query.isEmpty { await search() }
                if let n = Preview.number("open"), let titles = results?.results, titles.indices.contains(n - 1) { chosen = titles[n - 1] }
            }
            .onChange(of: requests.active.map(\.id)) { _, ids in
                if selected == nil, let n = Preview.number("select"), ids.indices.contains(n - 1) { selected = requests.active[n - 1] }
            }
            .libraryDestinations()
            .navigationDestination(for: PersonSummary.self) { PersonPage(person: $0) }
            .navigationDestination(for: ExploreChoice.self) { ExplorePage(choice: $0, services: discovery?.services ?? []) }
            .navigationDestination(for: ChartSummary.self) { ChartPage(summary: $0) }
        }
        .sheet(item: $selected) { RequestDetail(item: $0) }
        .opensTitles(on: $path, chosen: chosen)
    }

    @ViewBuilder private var asked: some View {
        let active = requests.active, upgrades = requests.upgrades
        if !active.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                ShelfHeader("Your Requests")
                Shelf {
                    ForEach(active) { item in
                        // A short state, as the iPad's and the Mac's rows say it: the selector's reason is on its page.
                        let status = item.line
                        Button { selected = item } label: {
                            Tile(picture: item.picture, symbol: item.symbol, title: item.title, note: status,
                                 badge: mark(item.looking.isEmpty || item.brief != nil ? status : "Looking or downloading"))
                        }
                        .buttonStyle(.plain)
                        .posterWidth(128)
                    }
                }
            }
            .id("asked")
        }
        if !upgrades.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                ShelfHeader("In Your Library, Looking for 4K")
                Shelf {
                    ForEach(upgrades) { item in
                        // Its page says why the 4K copy isn't here yet.
                        Button {
                            selected = ActiveRequest(id: item.id, type: "movie", title: item.title, year: "", picture: item.picture,
                                                     tmdbId: item.tmdbId, tvdbId: item.tvdbId, looking: [item])
                        } label: {
                            Tile(picture: item.picture, symbol: item.symbol, title: item.title, note: "Waiting for a 4K copy")
                        }
                        .buttonStyle(.plain)
                        .posterWidth(128)
                    }
                }
            }
        }
    }

    /// Something deliberate whenever there are no posters to show.
    @ViewBuilder private func placeholder(_ owned: [Owned], _ more: [SearchResults.Title]) -> some View {
        if !typed.isEmpty {
            if owned.isEmpty, more.isEmpty, results?.people?.isEmpty ?? true, matching.isEmpty {
                if searching != nil {
                    ProgressView().controlSize(.large)
                } else if results != nil {
                    ContentUnavailableView.search(text: query)
                } else if store.library == nil, store.libraryFailure == nil {
                    ProgressView().controlSize(.large)     // Not read yet, so nobody knows.
                } else {
                    ContentUnavailableView("Not in Your Library", systemImage: "magnifyingglass",
                                           description: Text("Press Search to look for “\(typed)” in Discover."))
                }
            }
        } else if isReading {
            ProgressView()
        } else if requests.list == nil, discovery == nil, genres.isEmpty {
            if let failure = requests.failure {
                EmptyScreen(title: store.server.title, symbol: "wifi.exclamationmark", message: failure,
                            action: ("Try Again", { Task { await readAgain() } }))
            } else {
                ProgressView()
            }
        }
    }

    /// Genres whose name is what was typed, or starts with it.
    private var matching: [Genre] {
        let typed = typed.lowercased()
        return typed.count < 3 ? [] : genres.filter { $0.name.lowercased().hasPrefix(typed) }
    }

    /// What the library has, as the person types; then, once they have pressed Search, what else Discover finds.
    @ViewBuilder private func found(_ owned: [Owned], _ more: [SearchResults.Title]) -> some View {
        let people = results?.people ?? [], peopleFirst = results?.peopleFirst == true
        if !matching.isEmpty { browse(matching, searched: true) }
        // First when what was typed looks like someone's name.
        if peopleFirst, !people.isEmpty { peopleShelf(people) }
        if !owned.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                ShelfHeader("In Your Library")
                PosterGrid { ForEach(owned) { OwnedPoster(item: $0) } }
            }
        }
        if !more.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                ShelfHeader("From Discover")
                TitleGrid(titles: more)
            }
        }
        if !peopleFirst, !people.isEmpty { peopleShelf(people) }
        if !owned.isEmpty || !matching.isEmpty {
            if searching != nil {
                ProgressView().frame(maxWidth: .infinity)
            } else if results == nil {
                Text("Press Search to look in Discover too.").font(.footnote).foregroundStyle(.secondary).pageMargins()
            }
        }
    }

    private func peopleShelf(_ people: [PersonSummary]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            ShelfHeader("People")
            Shelf(spacing: 16) {
                ForEach(people, id: \.self) { person in
                    NavigationLink(value: person) {
                        VStack(spacing: 6) {
                            Portrait(id: person.picture, name: person.name, size: 96)
                            Text(person.name).font(.subheadline).lineLimit(2)
                            if !person.knownFor.isEmpty {
                                Text(person.knownFor).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            }
                        }
                        .multilineTextAlignment(.center)
                        .frame(width: 104)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    /// Ways into Explore as cards: the best rated and the newest, then each genre. Its title opens Explore with every
    /// filter. In search results, only the genres whose name was typed.
    private func browse(_ genres: [Genre], searched: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            if searched {
                ShelfHeader("Genres")
            } else {
                ShelfHeader(title: "Browse") { ExplorePage(choice: ExploreChoice(), services: discovery?.services ?? []) }
            }
            LazyVGrid(columns: BrowseStyle.columns(browseWidth, minimum: sizeClass == .regular ? 240 : 150, spacing: 12), spacing: 12) {
                if !searched {
                    ForEach(BrowseStyle.lists, id: \.0) { name, choice in
                        NavigationLink(value: choice) { BrowseCard(name: name) }.buttonStyle(.plain)
                    }
                }
                ForEach(genres, id: \.self) { genre in
                    NavigationLink(value: ExploreChoice(type: genre.movie == nil ? "tv" : "movie", genre: genre)) {
                        BrowseCard(name: genre.name)
                    }
                    .buttonStyle(.plain)
                }
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { browseWidth = $0 }
            .pageMargins()
        }
    }

    /// A row of titles to request, left out when Seerr gave none. Its title opens Explore when `more` says how.
    @ViewBuilder private func row(_ title: String, _ titles: [SearchResults.Title], dated: Bool = false, wide: Bool = false,
                                  more: ExploreChoice? = nil) -> some View {
        if !titles.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                if let more {
                    ShelfHeader(title: title) { ExplorePage(choice: more, services: discovery?.services ?? []) }
                } else {
                    ShelfHeader(title)
                }
                Shelf {
                    ForEach(titles, id: \.self) { item in
                        DiscoverTile(title: item, note: dated ? item.coming : nil, wide: wide).posterWidth(wide ? 272 : 128)
                    }
                }
            }
        }
    }

    /// IMDb's, Letterboxd's and Rotten Tomatoes' top lists, those the server has read.
    @ViewBuilder private func charts(_ charts: [ChartSummary]) -> some View {
        if !charts.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                ShelfHeader("Top Lists")
                Shelf {
                    ForEach(charts) { chart in
                        NavigationLink(value: chart) { ChartCard(summary: chart) }.buttonStyle(.plain)
                    }
                }
                .scrollPosition(id: $shownChart, anchor: .leading)
            }
        }
    }

    @ViewBuilder private func servicesShelf(_ services: [StreamingService]) -> some View {
        if !services.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                ShelfHeader("Streaming Services")
                Shelf(spacing: 10) {
                    ForEach(services) { service in
                        NavigationLink(value: ExploreChoice(service: service)) { ServiceTile(service: service) }.buttonStyle(.plain)
                    }
                }
            }
        }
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
        if first { found.preview { chosen = $0 } }
        (discovery, browsed) = (found, .now)
        // tests/phone-screens.py: "explore:top" opens Explore on Top Rated, "chart:imdb" a top list.
        if first, let order = Preview.word("explore") {
            path.append(ExploreChoice(order: ExploreChoice.Order(rawValue: order) ?? .popular))
        }
        if first, let id = Preview.word("chart"), let chart = found.charts?.first(where: { $0.id == id }) {
            if let seconds = Preview.number("after") { try? await Task.sleep(for: .seconds(seconds)) }     // As a tap would.
            path.append(chart)
        }
        // tests/phone-screens.py: "scroll:coming" shows Discover from Coming Soon down, "scroll:end" its bottom.
        if let row = Preview.word("scroll") {
            try? await Task.sleep(for: .seconds(1))
            if row == "end" { position.scrollTo(edge: .bottom) } else { position.scrollTo(id: row, anchor: .top) }
        }
        // tests/phone-screens.py: "shelf:rottenTomatoes" moves Top Lists along to that list.
        if let id = Preview.word("shelf") { shownChart = id }
    }

    private func search() async {
        let wanted = typed
        guard !wanted.isEmpty else { return }
        searching = wanted
        do {
            let found: SearchResults = try await Helper.call("search", ["query": wanted])
            if searching == wanted { (results, searching) = (found, nil) }
        } catch {
            if searching == wanted { (store.alert, searching) = (error.localizedDescription, nil) }
        }
    }
}

private func subtitle(_ type: String, _ more: String...) -> String {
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

/// A poster with its state in the corner and on the lines under it.
struct Tile: View {
    let picture: String?
    let symbol, title, note: String
    var badge: String?
    /// 16:9 for a backdrop, else a poster's 2:3.
    var aspect: CGFloat = 2.0 / 3

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Artwork(id: picture, title: title, symbol: symbol, aspect: aspect, radius: aspect > 1 ? 12 : 10)
                .overlay(alignment: .topTrailing) {
                    if let badge {
                        Image(systemName: badge).font(.caption.weight(.bold)).padding(6)
                            .glassEffect(in: .circle)
                            .padding(6)
                    }
                }
            PosterWords(title: title, note: note, titleLines: aspect > 1 ? 1 : 2)
        }
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
    }
}

/// Movies and shows from Discover, each with its state in the corner.
struct TitleGrid: View {
    let titles: [SearchResults.Title]
    @Environment(\.openTitle) private var openTitle

    var body: some View {
        PosterGrid {
            ForEach(titles, id: \.self) { title in
                Button { openTitle(title) } label: {
                    Tile(picture: title.picture, symbol: title.symbol, title: title.title,
                         note: [title.year, title.note].filter { !$0.isEmpty }.joined(separator: " · "), badge: mark(title.note))
                }
                .buttonStyle(.plain)
            }
        }
    }
}

/// A title in one of Discover's rows. A tap opens it (`openTitle`); the + on its corner asks for a movie at once, with a
/// few seconds to undo, and opens the page to ask for a show's seasons. On the iPad the + shows only under a pointer, and
/// the poster gives under a touch as the iPad's other posters do.
struct DiscoverTile: View {
    let title: SearchResults.Title
    /// In place of its year and state: "Out Dec 16".
    var note: String?
    /// On its backdrop at 16:9 instead of its poster, as Coming Soon is.
    var wide = false

    @State private var requests = QuickRequests.shared
    @State private var isHovered = false
    @Environment(Pad.self) private var pad: Pad?
    @Environment(\.openTitle) private var openTitle
    @Environment(\.requestTitle) private var requestTitle

    /// Written out, as the private state would make the one Swift writes private to this file.
    init(title: SearchResults.Title, note: String? = nil, wide: Bool = false) {
        (self.title, self.note, self.wide) = (title, note, wide)
    }

    private var aspect: CGFloat { wide ? 16.0 / 9 : 2.0 / 3 }

    var body: some View {
        let asked = requests.isAsked(title)
        let state = asked ? "Requested" : title.note
        let button = Button { openTitle(title) } label: {
            // A backdrop at the size the sheet's header loads, so opening it shows the same picture at once.
            Tile(picture: wide ? title.backdrop.map { "wide:" + $0 } ?? title.picture : title.picture,
                 symbol: title.symbol, title: title.title,
                 note: note.flatMap { $0.isEmpty ? nil : $0 } ?? [title.year, state].filter { !$0.isEmpty }.joined(separator: " · "),
                 badge: mark(state), aspect: aspect)
        }
        Group {
            if pad == nil { button.buttonStyle(.plain) } else { button.buttonStyle(Pressable()) }
        }
        .contextMenu {
            Button(title.type == "movie" ? "Request" : "Request Seasons…", systemImage: "plus") { ask() }
                .disabled(!title.canAsk || asked)
        }
        .overlay(alignment: .topLeading) {
            if title.canAsk, !asked, pad == nil || isHovered {
                AddButton(label: title.type == "movie" ? "Request \(title.title)" : "Request seasons of \(title.title)", action: ask)
                    .padding(6)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                    .aspectRatio(aspect, contentMode: .fit)
                    .transition(pad == nil ? .scale.combined(with: .opacity) : .opacity)
            }
        }
        .onHover { isHovered = $0 }
        .animation(Motion.layout, value: asked)
        .animation(Motion.hover, value: isHovered)
        .sensoryFeedback(.success, trigger: asked) { _, now in now }
    }

    private func ask() {
        if title.type == "movie" { requests.request(title) } else { requestTitle(title, nil) }
    }
}

/// Trending titles on their backdrops, side by side to swipe through, each with its scores and a button to ask for it.
private struct FeaturedCarousel: View {
    let titles: [SearchResults.Title]
    @Environment(\.horizontalSizeClass) private var size
    @Environment(\.pageMargin) private var pageMargin

    var body: some View {
        ScrollView(.horizontal) {
            LazyHStack(spacing: 12) {
                ForEach(Array(titles.enumerated()), id: \.element) { index, title in
                    FeaturedCard(title: title, rank: index + 1)
                        .containerRelativeFrame(.horizontal) { length, _ in size == .regular ? (length - 12) / 2 : length - 20 }
                }
            }
            .scrollTargetLayout()
        }
        .scrollIndicators(.hidden)
        .scrollTargetBehavior(.viewAligned)
        .contentMargins(.horizontal, pageMargin, for: .scrollContent)
    }
}

private struct FeaturedCard: View {
    let title: SearchResults.Title
    let rank: Int
    @State private var abouts = Abouts.shared
    @State private var requests = QuickRequests.shared
    @Environment(\.openTitle) private var openTitle
    @Environment(\.requestTitle) private var requestTitle

    private var wide: String? { title.backdrop.map { "wide:" + $0 } }

    var body: some View {
        let image = wide.flatMap { Pictures.shared[$0] }
        Button { openTitle(title) } label: {
            VStack(spacing: 0) {
                // The backdrop whole at its own shape, fading into a blurred copy of itself under the words: a
                // landscape picture cropped to the card's shape shows only some middle part of it.
                Color.clear
                    .aspectRatio(16.0 / 9, contentMode: .fit)
                    .overlay {
                        if let image { Image(uiImage: image).resizable().scaledToFill().transition(.opacity) }
                    }
                    .clipped()
                    .mask {
                        LinearGradient(stops: [.init(color: .black, location: 0.6), .init(color: .clear, location: 1)],
                                       startPoint: .top, endPoint: .bottom)
                    }
                words
                    .padding(.horizontal, 18)
                    .padding(.top, 2)
                    .padding(.bottom, 22)
                // The room of the buttons, which lie over the card as they are pressed apart from it.
                Label("Request", systemImage: "plus").font(.headline).lineLimit(1).frame(minHeight: 44)
                    .padding(.bottom, 18)
                    .hidden()
            }
            .background {
                if let image {
                    Image(uiImage: image).resizable().scaledToFill().blur(radius: 40, opaque: true)
                        .overlay(Color.black.opacity(0.5))
                        .transition(.opacity)
                } else {
                    Color(white: 0.16)
                }
            }
            .clipShape(.rect(cornerRadius: 22, style: .continuous))
            .contentShape(.rect(cornerRadius: 22, style: .continuous))
        }
        .buttonStyle(.plain)
        .overlay(alignment: .bottom) { buttons.padding(18) }
        .animation(Motion.appear, value: image != nil)
        .task { if let wide { await Pictures.shared.load(wide) } }
        .task { await abouts.load(title.type, title.id) }
    }

    private var words: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("#\(rank) Trending").font(.caption.weight(.bold)).textCase(.uppercase).kerning(0.8).opacity(0.75)
            Text(title.title).font(.title.bold()).lineLimit(1).minimumScaleFactor(0.7)
            Text(subtitle(title.type, title.year)).font(.subheadline).lineLimit(1).opacity(0.85)
            // Its height kept while the scores are on their way, so the overview doesn't move down when they come.
            RatingPills.room.frame(maxWidth: .infinity).overlay(alignment: .leading) {
                RatingsLine(about: abouts[title.type, title.id], small: true, onPicture: true)
            }
            // Two lines whatever it says, so every card in the row is one height.
            Text(title.summary.isEmpty ? " " : title.summary).font(.subheadline).lineLimit(2, reservesSpace: true).opacity(0.85)
        }
        .foregroundStyle(.white)
        .frame(maxWidth: .infinity, alignment: .leading)
        .multilineTextAlignment(.leading)
    }

    private var buttons: some View {
        HStack(spacing: 10) {
            if requests.isAsked(title) || [2, 3].contains(title.status) {
                Label("Requested", systemImage: "clock").frame(maxWidth: .infinity, minHeight: 44)
                    .glassEffect(.regular, in: .capsule)
            } else if title.status == 5 {
                Label("In Your Library", systemImage: "checkmark").frame(maxWidth: .infinity, minHeight: 44)
                    .glassEffect(.regular, in: .capsule)
            } else if title.canAsk {
                Button {
                    if title.type == "movie" { requests.request(title) } else { requestTitle(title, nil) }
                } label: {
                    Label(title.type == "movie" ? "Request" : "Request Seasons", systemImage: "plus").frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(.plain)
                .foregroundStyle(.black)
                .background(.white, in: .capsule)
            }
            Button { openTitle(title) } label: {
                Image(systemName: "info").keepsToItsRoom().frame(width: 44, height: 44)
            }
            .buttonStyle(.plain)
            .glassEffect(.regular.interactive(), in: .circle)
            .accessibilityLabel("More about \(title.title)")
        }
        .font(.headline)
        .lineLimit(1)
        .minimumScaleFactor(0.7)
        .foregroundStyle(.white)
        .environment(\.colorScheme, .dark)
    }
}

/// A round picture of a person, or their initials.
struct Portrait: View {
    let id: String?
    let name: String
    let size: CGFloat

    var body: some View {
        ZStack {
            Circle().fill(.quaternary)
            if let image = id.flatMap({ Pictures.shared[$0] }) {
                Image(uiImage: image).resizable().scaledToFill().transition(.opacity)
            } else {
                Text(name.split(separator: " ").prefix(2).compactMap(\.first).map(String.init).joined())
                    .font(.system(size: size * 0.32, weight: .medium, design: .rounded))
                    .foregroundStyle(.secondary)
            }
        }
        .frame(width: size, height: size)
        .clipShape(.circle)
        .animation(Motion.appear, value: id.flatMap { Pictures.shared[$0] } != nil)
        .accessibilityHidden(true)
        .task(id: id) { if let id { await Pictures.shared.load(id) } }
    }
}

/// What has been asked for, where it stands, why the selector hasn't found it, and Delete; and the way to its own page, for
/// one the library has some of.
private struct RequestDetail: View {
    let item: ActiveRequest
    @Environment(Store.self) private var store
    @Environment(\.openTitle) private var openTitle
    @Environment(\.dismiss) private var dismiss
    @State private var deleting: Deletable?
    @State private var choosing: CopyChoice?
    @State private var requests = RequestStore.shared

    /// Its jobs as last read, so a rule let go once shows as soon as Choose a Copy has done it.
    private var looking: [RequestList.Looking] {
        requests.active.first { $0.id == item.id }?.looking ?? item.looking
    }

    /// Radarr knows a movie by its TMDB number and Sonarr a show by its TVDB one. Not a movie waiting for a 4K copy,
    /// which is in the library.
    private var deletable: Deletable? {
        if item.looking.contains(where: { $0.upgrade == true }) { return nil }
        return item.type == "movie" ? item.tmdbId.map { .movie(tmdb: $0) } : item.tvdbId.map { .show(tvdb: $0) }
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    DetailHeader(picture: item.picture, title: item.title, symbol: item.symbol,
                                 facts: [subtitle(item.type, item.year)], stretches: false) {
                        // On a server without a selector, what became of it, in Radarr's or Sonarr's words.
                        let isLooking = !item.looking.isEmpty && item.brief == nil
                        let words = isLooking ? "Looking for a copy" : item.note
                        let symbol = mark(isLooking ? "Looking or downloading" : item.brief ?? item.note) ?? "clock"
                        // In one text with its symbol, which a second line then stays centred under.
                        Text("\(Image(systemName: symbol)) \(words)")
                            .multilineTextAlignment(.center)
                            .foregroundStyle(.secondary)
                            .accessibilityLabel(words)
                    }
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
                }
                Section {
                    if let status = item.status, !item.looking.isEmpty { LabeledContent("Request", value: status) }
                    let asked = Set(item.requests.flatMap(\.seasons)).sorted()
                    if !asked.isEmpty { LabeledContent("Asked For", value: seasonNames(asked)) }
                    if let title = item.listed, store.movie(title) != nil || store.show(title) != nil {
                        Button(item.type == "movie" ? "Go to Movie" : "Go to Show", systemImage: item.symbol) {
                            dismiss()
                            openTitle(title)
                        }
                    }
                }
                ForEach(looking.sorted { ($0.season ?? 0) < ($1.season ?? 0) }) { job in
                    Section {
                        Text(job.words)
                        if let line = job.allowedLine { Text(line).foregroundStyle(.secondary) }
                        if item.tmdbId ?? job.tmdbId != nil {
                            Button("Choose a Copy…") { choosing = CopyChoice(season: job.season) }
                        }
                    } header: {
                        Text(job.season.map { "Season \($0) · " + episodeNames(job.episodes) } ?? "Why It Isn’t Here Yet")
                    } footer: {
                        Text("See every copy found and what turned it down, to download one anyway or let some rules go once.")
                    }
                }
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Close", systemImage: "xmark") { dismiss() } }
                let movieJob = item.type == "movie" && (item.tmdbId ?? looking.first?.tmdbId) != nil ? looking.first : nil
                if deletable != nil || movieJob != nil {
                    ToolbarItem(placement: .primaryAction) {
                        Menu("More", systemImage: "ellipsis") {
                            if let movieJob {
                                Button("Choose a Copy…", systemImage: "list.bullet.rectangle") { choosing = CopyChoice(season: movieJob.season) }
                            }
                            if let deletable {
                                Button("Delete…", systemImage: "trash", role: .destructive) { deleting = deletable }
                            }
                        }
                        .deletes($deleting)
                    }
                }
            }
            .sheet(item: $choosing) { choice in
                if let tmdb = item.tmdbId ?? looking.first?.tmdbId {
                    CopiesSheet(type: item.type, tmdb: tmdb, name: item.title, season: choice.season)
                }
            }
            .task {
                // tests/phone-screens.py: "bypass:open" (and "bypass:allow", "bypass:confirm") opens Choose a Copy.
                guard Preview.word("bypass") != nil, let job = looking.first else { return }
                try? await Task.sleep(for: .seconds(1))
                choosing = CopyChoice(season: job.season)
            }
        }
    }
}

/// Someone's movies and shows, best known first.
struct PersonPage: View {
    let person: PersonSummary
    @State private var details: PersonDetails?
    @State private var failure: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                if let details {
                    header(details)
                    // A director's own films come first.
                    let sections = [("Appears In", details.cast), ("Directed", details.directing)]
                    ForEach(details.department == "Directing" ? sections.reversed() : sections, id: \.0) { title, titles in
                        if !titles.isEmpty {
                            VStack(alignment: .leading, spacing: 10) {
                                ShelfHeader(title)
                                TitleGrid(titles: titles)
                            }
                        }
                    }
                }
            }
            .padding(.bottom, 40)
            .fillsPage()
        }
        .overlay {
            if details == nil {
                if let failure { EmptyScreen(title: "Couldn’t Load This", symbol: "exclamationmark.triangle", message: failure) } else { ProgressView() }
            }
        }
        .navigationTitle(person.name)
        .navigationBarTitleDisplayMode(.inline)
        .task {
            do {
                details = try await Helper.call("person", ["id": person.id], timeout: 60)
            } catch {
                failure = error.localizedDescription
            }
        }
    }

    private func header(_ details: PersonDetails) -> some View {
        VStack(spacing: 10) {
            Portrait(id: details.picture ?? person.picture, name: details.name, size: 140)
            Text(details.name).font(.title.bold())
            let born = (try? Date(details.born, strategy: .iso8601.year().month().day()))?
                .formatted(Date.FormatStyle(date: .long, time: .omitted, timeZone: .gmt))
            let facts = [details.department, born.map { "Born \($0)" } ?? "", details.place].filter { !$0.isEmpty }
            if !facts.isEmpty {
                Facts(facts).font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
            }
            if !details.biography.isEmpty {
                Text(details.biography).font(.callout).lineLimit(5).padding(.top, 4)
            }
        }
        .padding(.horizontal, 20)
        .frame(maxWidth: 600)
        .frame(maxWidth: .infinity)
    }
}

/// A title to ask for, with its seasons for a show, its scores and trailer, and more like it to open in turn: one the
/// library has on its own page (`open`), under the sheet, which closes.
struct RequestSheet: View {
    let asked: TitleToAsk
    let open: (SearchResults.Title) -> Void
    @State private var path = NavigationPath()
    @Environment(Store.self) private var store
    @Environment(\.dismiss) private var dismiss

    /// Written out, as the private state would make the one Swift writes private to this file.
    init(asked: TitleToAsk, open: @escaping (SearchResults.Title) -> Void) { (self.asked, self.open) = (asked, open) }

    var body: some View {
        NavigationStack(path: $path) {
            RequestPage(asked, isFirst: true) { dismiss() }
                .navigationDestination(for: SearchResults.Title.self) { RequestPage(TitleToAsk(title: $0), isFirst: false) { dismiss() } }
        }
        .environment(\.openTitle) { title in
            if store.movie(title) != nil || store.show(title) != nil {
                dismiss()
                open(title)
            } else {
                path.append(title)
            }
        }
        .presentationSizing(.page)     // On iPad, a page rather than a small card that cuts off the seasons.
    }
}

/// One title in the request sheet, laid out as a movie's page in the library: the backdrop from edge to edge with the
/// title over it, the facts and scores, Request beside the trailer, then the overview, seasons, ratings and more like
/// it. Seerr takes at most one request each time it opens; one that failed can be tried again.
struct RequestPage: View {
    let title: SearchResults.Title
    /// The sheet's own first page; a page opened from More Like This has Back as well.
    let isFirst: Bool
    /// Closes the sheet. Nothing on a tab's own stack.
    let close: (() -> Void)?
    @State private var asking: Asking
    @State private var abouts = Abouts.shared
    @State private var position = ScrollPosition(edge: .top)
    @Environment(\.openURL) private var openURL

    init(_ asked: TitleToAsk, isFirst: Bool, close: (() -> Void)? = nil) {
        (title, self.isFirst, self.close) = (asked.title, isFirst, close)
        _asking = State(initialValue: Asking(asked.title, season: asked.season))
    }

    private var about: TitleAbout? { abouts[title.type, title.id] }
    private var backdrop: String? { title.backdrop ?? about?.backdrop }
    private var details: TitleDetails? { asking.details }
    /// "Requested" once Seerr has taken a request, or where the title stands when there is nothing to ask for.
    private var state: String? { asking.sent ? "Requested" : asking.state }

    /// "2026 · Science Fiction · 2 hr 47 min · PG-13", as much as is known.
    private var facts: [String] {
        [title.year, about?.genres.first ?? "", (about?.runtime ?? 0) > 0 ? length(Double((about?.runtime ?? 0) * 60)) : "",
         about?.certification ?? "", title.type == "tv" ? about?.networks.first ?? "" : ""]
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                let top = VStack(spacing: 18) {
                    RatingsLine(about: about)
                    actions
                }
                if let backdrop {
                    HeroHeader(backdrop: backdrop, logo: nil, title: title.title, facts: facts) { top }
                } else {
                    DetailHeader(picture: title.picture, title: title.title, symbol: title.symbol, facts: facts) { top }
                }
                // A show's seasons come straight after its buttons, as picking them is what the sheet is for.
                if let details, !details.seasons.isEmpty { seasonList(details.seasons) }
                overview
                RatingsCard(about: about, showsTrailer: false)
                MoreLikeThis(titles: about?.more ?? [])
            }
            .padding(.bottom, 40)
        }
        .scrollPosition($position)
        .heroBar(title.title, hasPicture: backdrop != nil)
        .toolbar {
            if let close {
                ToolbarItem(placement: isFirst ? .cancellationAction : .topBarTrailing) {
                    Button(asking.sent ? "Done" : "Close", systemImage: asking.sent ? "checkmark" : "xmark", action: close)
                        .disabled(asking.isSending)
                }
            }
        }
        .interactiveDismissDisabled(asking.isSending)
        .animation(Motion.appear, value: about != nil)
        .animation(Motion.appear, value: asking.line)
        .task {
            await asking.read()
            // tests/phone-screens.py: "send:sheet" presses Request, then closes the sheet once it has answered; "send:stay"
            // leaves it open.
            guard isFirst, let send = Preview.word("send"), send != "plus" else { return }
            await asking.send()
            guard send == "sheet" else { return }
            try? await Task.sleep(for: .seconds(1.5))
            close?()
        }
        .task {
            await abouts.load(title.type, title.id)
            // tests/phone-screens.py: "sheet:end" shows the bottom of the sheet, once all of it is there.
            if isFirst, Preview.word("sheet") == "end" {
                for _ in 0..<50 where details == nil && asking.unread == nil { try? await Task.sleep(for: .milliseconds(100)) }
                try? await Task.sleep(for: .seconds(1.5))
                position.scrollTo(edge: .bottom)
            }
        }
    }

    /// Request, as the library's Play: the page's one main button, with the trailer round beside it.
    private var actions: some View {
        VStack(spacing: 10) {
            HStack(spacing: 12) {
                if let state {
                    Label(state, systemImage: mark(state) ?? "checkmark")
                        .font(.headline)
                        .frame(maxWidth: .infinity, minHeight: 50)
                        .glassEffect(.regular, in: .capsule)
                } else {
                    sendButton
                }
                if let trailer = about?.trailerURL {
                    Button { openURL(trailer) } label: {
                        Image(systemName: "play.rectangle").font(.title3.weight(.semibold)).keepsToItsRoom()
                            .frame(width: 50, height: 50)
                    }
                    .buttonStyle(.plain)
                    .glassEffect(.regular.interactive(), in: .circle)
                    .accessibilityLabel("Trailer")
                    .accessibilityHint("Opens YouTube")
                }
            }
            if !asking.line.isEmpty {
                Text(asking.line).font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
            }
        }
    }

    /// Request, or Try Again after a read or a request that failed.
    private var sendButton: some View {
        Button { Task { await asking.press() } } label: {
            if asking.isBusy {
                ProgressView().tint(Color(.systemBackground))
            } else {
                Label(asking.button.name, systemImage: asking.button.symbol)
            }
        }
        .buttonStyle(MainButtonStyle())
        .disabled(!asking.canPress)
    }

    @ViewBuilder private var overview: some View {
        let summary = details?.summary ?? title.summary
        let streaming = about?.streaming ?? []
        if !summary.isEmpty || !streaming.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                if let tagline = about?.tagline, !tagline.isEmpty {
                    Text(tagline).font(.headline)
                }
                if !summary.isEmpty {
                    Overview(text: summary)
                }
                if !streaming.isEmpty {
                    StreamingLine(streaming: streaming, yours: about?.yours ?? [])
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .pageMargins()
        }
    }

    /// A show's seasons to tick, as a card; one already asked for or in the library stays ticked.
    private func seasonList(_ all: [TitleDetails.Season]) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Text("Seasons").font(.title3.bold())
                Spacer()
                if asking.requestable.count > 1, state == nil {
                    let isAll = asking.seasons == asking.requestable
                    Button(isAll ? "Clear" : "Select All") { asking.seasons = isAll ? [] : asking.requestable }
                        .font(.subheadline.weight(.semibold))
                        .disabled(asking.isSending)
                }
            }
            VStack(spacing: 0) {
                ForEach(all) { season in
                    Toggle(isOn: Binding(get: { asking.seasons.contains(season.number) || !season.requestable },
                                         set: { if $0 { asking.seasons.insert(season.number) } else { asking.seasons.remove(season.number) } })) {
                        VStack(alignment: .leading, spacing: 1) {
                            Text("Season \(season.number)").font(.body)
                            Text(season.requestable ? episodeCount(season.episodes) : "Requested or in your library")
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                    .disabled(!season.requestable || state != nil || asking.isSending)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 7)     // Within the 56, until larger text fills it.
                    .frame(minHeight: 56)
                    if season.id != all.last?.id { Divider().padding(.leading, 16) }
                }
            }
            .background(.background.secondary, in: .rect(cornerRadius: 16, style: .continuous))
            // A long list puts the main button out of sight, so it is under the seasons as well.
            if all.count > 4, state == nil, details?.canRequest == true { sendButton }
        }
        .pageMargins()
    }
}
