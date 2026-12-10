import SwiftUI

/// Discover: what's trending, coming and like what the person watched, what they have asked for and isn't in the
/// library yet, and a search for movies, shows and people to ask for, laid out as the search tab in Apple's TV app.
struct RequestsScreen: View {
    @Environment(Store.self) private var store
    @State private var query = Preview.word("search") ?? ""
    @State private var results: SearchResults?
    @State private var list: RequestList?
    @State private var genres: [Genre] = []
    @State private var failure: String?
    @State private var isSearching = false
    @State private var chosen: SearchResults.Title?
    @State private var selected: ActiveRequest?
    @State private var path = NavigationPath()
    @State private var discovery: Discovery?
    @State private var rowsFailed = false
    @State private var browsed = Date.distantPast
    @State private var quick = QuickRequests.shared
    @State private var position = ScrollPosition()
    @State private var shownChart: String?
    @State private var browseWidth: CGFloat = 0
    @Environment(\.horizontalSizeClass) private var sizeClass

    private var active: [ActiveRequest] { list.map(ActiveRequest.from) ?? [] }

    var body: some View {
        NavigationStack(path: $path) {
            ScrollView {
                VStack(alignment: .leading, spacing: 28) {
                    if !Reach.shared.isOnline {
                        // Offline: the placeholder says so.
                    } else if let results {
                        found(results)
                    } else {
                        if let featured = discovery?.featured, !featured.isEmpty {
                            FeaturedCarousel(titles: featured) { chosen = $0 }
                        }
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
                        // With the rows, as on the Mac: alone on top, it moved down when they came.
                        if discovery != nil || rowsFailed { browse(genres).id("genres") }
                    }
                }
                .padding(.vertical, 8)
                .opacity(isSearching ? 0.3 : 1)
            }
            .scrollPosition($position)
            .overlay { placeholder }
            .overlay(alignment: .bottom) { QuickRequestBar() }
            .navigationTitle("Discover")
            .serverItem()
            .searchable(text: $query, prompt: "Movies, Shows and People")
            .onSubmit(of: .search) { Task { await search() } }
            .onChange(of: query) { if query.isEmpty { results = nil } }
            .refreshable {
                await store.pulled("discover") {
                    async let rows: Void = readRows(again: true)
                    await load()
                    await rows
                }
            }
            .task { await load() }
            .task { await readRows() }
            // What is on the person's services, left out or put back (Settings' Discover): the helper leaves it out.
            .onChange(of: Preferences.shared.hidden) { Task { await readRows(again: true) } }
            .onChange(of: quick.sent) { Task { await load() } }
            .task {
                if let found: Genres = try? await Helper.call("genres") { genres = Genre.all(found) }
                // tests/phone-screens.py starts with a search done, or a sheet open.
                if !query.isEmpty { await search() }
                if let n = Preview.number("open"), let titles = results?.results, titles.indices.contains(n - 1) { chosen = titles[n - 1] }
            }
            .onChange(of: active.map(\.id)) { _, ids in
                if selected == nil, let n = Preview.number("select"), ids.indices.contains(n - 1) { selected = active[n - 1] }
            }
            .navigationDestination(for: PersonSummary.self) { PersonPage(person: $0) { chosen = $0 } }
            .navigationDestination(for: ExploreChoice.self) { choice in
                ExplorePage(choice: choice, services: discovery?.services ?? []) { chosen = $0 }
            }
            .navigationDestination(for: ChartSummary.self) { ChartPage(summary: $0) { chosen = $0 } }
        }
        .sheet(item: $chosen, onDismiss: { Task { await load() } }) { RequestSheet(title: $0) }
        .sheet(item: $selected) { RequestDetail(item: $0) }
    }

    @ViewBuilder private var asked: some View {
        let upgrades = list?.looking.filter { $0.upgrade == true } ?? []
        if !active.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                ShelfHeader("Your Requests")
                Shelf {
                    ForEach(active) { item in
                        // A short state, as the iPad's and the Mac's rows say it: the selector's reason is on its page.
                        let status = item.looking.isEmpty ? item.status ?? "" : "Looking for a copy"
                        Button { selected = item } label: {
                            Tile(picture: item.picture, symbol: item.symbol, title: item.title, note: status,
                                 badge: mark(item.looking.isEmpty ? status : "Looking or downloading"))
                        }
                        .buttonStyle(.plain)
                        .frame(width: 128)
                    }
                }
            }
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
                        .frame(width: 128)
                    }
                }
            }
        }
    }

    /// Something deliberate whenever there are no posters to show.
    @ViewBuilder private var placeholder: some View {
        if !Reach.shared.isOnline {
            EmptyScreen(title: "Discover Needs \(Helper.serverName)", symbol: "sparkle.magnifyingglass",
                        message: "Search and requests come back when \(Helper.serverName) can be reached.")
        } else if isSearching {
            ProgressView().controlSize(.large)
        } else if let results, results.results.isEmpty, results.people?.isEmpty ?? true, matching.isEmpty {
            ContentUnavailableView.search(text: query)
        } else if results == nil, list == nil, discovery == nil, genres.isEmpty {
            if let failure {
                EmptyScreen(title: "\(Helper.serverName) Isn’t Answering", symbol: "wifi.exclamationmark", message: failure,
                            action: ("Try Again", { Task { await load() } }))
            } else {
                ProgressView()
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
            VStack(alignment: .leading, spacing: 10) {
                ShelfHeader("Movies and Shows")
                TitleGrid(titles: results.results) { chosen = $0 }
            }
        }
        if results.peopleFirst != true, !people.isEmpty { peopleShelf(people) }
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
                ShelfHeader(title: "Browse") { ExplorePage(choice: ExploreChoice(), services: discovery?.services ?? []) { chosen = $0 } }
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
            .padding(.horizontal)
        }
    }

    /// A row of titles to request, left out when Seerr gave none. Its title opens Explore when `more` says how.
    @ViewBuilder private func row(_ title: String, _ titles: [SearchResults.Title], dated: Bool = false, wide: Bool = false,
                                  more: ExploreChoice? = nil) -> some View {
        if !titles.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                if let more {
                    ShelfHeader(title: title) { ExplorePage(choice: more, services: discovery?.services ?? []) { chosen = $0 } }
                } else {
                    ShelfHeader(title)
                }
                Shelf {
                    ForEach(titles, id: \.self) { item in
                        DiscoverTile(title: item, note: dated ? item.coming : nil, wide: wide) { chosen = $0 }.frame(width: wide ? 272 : 128)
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

    private func load() async {
        do {
            let read: RequestList = try await Helper.call("requests", timeout: 60)
            (list, failure) = (read, nil)
            Notifier.shared.notice(read)
        } catch {
            failure = error.localizedDescription
        }
    }

    private func search() async {
        let wanted = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !wanted.isEmpty, !isSearching else { return }
        isSearching = true
        defer { isSearching = false }
        do {
            let found: SearchResults = try await Helper.call("search", ["query": wanted])
            if !query.isEmpty { results = found }
            failure = nil
        } catch {
            store.alert = error.localizedDescription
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
    default: nil
    }
}

/// A poster with its state in the corner and on the lines under it.
struct Tile: View {
    let picture: String?
    let symbol, title, note: String
    var badge: String?
    /// 16:9 for a backdrop, else a poster's 2:3.
    var aspect: CGFloat = 2.0 / 3
    /// 1 in a Shelf's row, where a tile taller than the first has its poster shrunk to the row's height.
    var noteLines = 2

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
            Text(title).font(.subheadline).lineLimit(1)
            if !note.isEmpty {
                Text(starred: note).font(.caption).foregroundStyle(.secondary).lineLimit(noteLines)
            }
        }
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
    }
}

/// Movies and shows that open the request sheet, each with its state in the corner.
struct TitleGrid: View {
    let titles: [SearchResults.Title]
    let choose: (SearchResults.Title) -> Void

    var body: some View {
        PosterGrid {
            ForEach(titles, id: \.self) { title in
                Button { choose(title) } label: {
                    Tile(picture: title.picture, symbol: title.symbol, title: title.title,
                         note: [title.year, title.note].filter { !$0.isEmpty }.joined(separator: " · "), badge: mark(title.note))
                }
                .buttonStyle(.plain)
            }
        }
    }
}

/// A title in one of Discover's rows. A tap opens its sheet; the + on its corner asks for a movie at once, with a few
/// seconds to undo, and opens a show's sheet for its seasons. On the iPad the + shows only under a pointer, and the
/// poster gives under a touch as the iPad's other posters do.
struct DiscoverTile: View {
    let title: SearchResults.Title
    /// In place of its year and state: "Out Dec 16".
    var note: String?
    /// On its backdrop at 16:9 instead of its poster, as Coming Soon is.
    var wide = false
    let choose: (SearchResults.Title) -> Void

    @State private var requests = QuickRequests.shared
    @State private var isHovered = false
    @Environment(Pad.self) private var pad: Pad?

    /// Written out, as the private state would make the one Swift writes private to this file.
    init(title: SearchResults.Title, note: String? = nil, wide: Bool = false, choose: @escaping (SearchResults.Title) -> Void) {
        (self.title, self.note, self.wide, self.choose) = (title, note, wide, choose)
    }

    private var aspect: CGFloat { wide ? 16.0 / 9 : 2.0 / 3 }

    var body: some View {
        let asked = requests.isAsked(title)
        let state = asked ? "Requested" : title.note
        let button = Button { choose(title) } label: {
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
                Button(action: ask) {
                    Image(systemName: "plus").font(.subheadline.weight(.bold)).frame(width: 32, height: 32).contentShape(.circle)
                }
                .buttonStyle(.plain)
                .glassEffect(.regular.interactive(), in: .circle)
                .padding(6)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                .aspectRatio(aspect, contentMode: .fit)
                .accessibilityLabel(title.type == "movie" ? "Request \(title.title)" : "Request seasons of \(title.title)")
                .transition(pad == nil ? .scale.combined(with: .opacity) : .opacity)
            }
        }
        .onHover { isHovered = $0 }
        .animation(.smooth, value: asked)
        .animation(.snappy(duration: 0.15), value: isHovered)
        .sensoryFeedback(.success, trigger: asked) { _, now in now }
    }

    private func ask() {
        if title.type == "movie" { requests.request(title) } else { choose(title) }
    }
}

/// Trending titles on their backdrops, side by side to swipe through, each with its scores and a button to ask for it.
private struct FeaturedCarousel: View {
    let titles: [SearchResults.Title]
    let choose: (SearchResults.Title) -> Void
    @Environment(\.horizontalSizeClass) private var size

    var body: some View {
        ScrollView(.horizontal) {
            LazyHStack(spacing: 12) {
                ForEach(Array(titles.enumerated()), id: \.element) { index, title in
                    FeaturedCard(title: title, rank: index + 1, choose: choose)
                        .containerRelativeFrame(.horizontal) { length, _ in size == .regular ? (length - 12) / 2 : length - 20 }
                }
            }
            .scrollTargetLayout()
        }
        .scrollIndicators(.hidden)
        .scrollTargetBehavior(.viewAligned)
        .contentMargins(.horizontal, 16, for: .scrollContent)
    }
}

private struct FeaturedCard: View {
    let title: SearchResults.Title
    let rank: Int
    let choose: (SearchResults.Title) -> Void
    @State private var abouts = Abouts.shared
    @State private var requests = QuickRequests.shared

    private var wide: String? { title.backdrop.map { "wide:" + $0 } }

    var body: some View {
        let image = wide.flatMap { Pictures.shared.images[$0] }
        Button { choose(title) } label: {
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
                    .frame(height: 252, alignment: .top)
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
        .animation(.smooth, value: image != nil)
        .task { if let wide { await Pictures.shared.load(wide) } }
        .task { await abouts.load(title.type, title.id) }
    }

    private var words: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("#\(rank) Trending").font(.caption.weight(.bold)).textCase(.uppercase).kerning(0.8).opacity(0.75)
            Text(title.title).font(.title.bold()).lineLimit(1).minimumScaleFactor(0.7)
            Text(subtitle(title.type, title.year)).font(.subheadline).opacity(0.85)
            // Its height kept while the scores are on their way, so the overview doesn't move down when they come.
            Color.clear.frame(height: 24).overlay(alignment: .leading) {
                RatingsLine(about: abouts[title.type, title.id], small: true, onPicture: true)
            }
            Text(title.summary).font(.subheadline).lineLimit(2).opacity(0.85)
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
                    if title.type == "movie" { requests.request(title) } else { choose(title) }
                } label: {
                    Label(title.type == "movie" ? "Request" : "Request Seasons", systemImage: "plus").frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(.plain)
                .foregroundStyle(.black)
                .background(.white, in: .capsule)
            }
            Button { choose(title) } label: {
                Image(systemName: "info").frame(width: 44, height: 44)
            }
            .buttonStyle(.plain)
            .glassEffect(.regular.interactive(), in: .circle)
            .accessibilityLabel("More about \(title.title)")
        }
        .font(.headline)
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
            if let image = id.flatMap({ Pictures.shared.images[$0] }) {
                Image(uiImage: image).resizable().scaledToFill().transition(.opacity)
            } else {
                Text(name.split(separator: " ").prefix(2).compactMap(\.first).map(String.init).joined())
                    .font(.system(size: size * 0.32, weight: .medium, design: .rounded))
                    .foregroundStyle(.secondary)
            }
        }
        .frame(width: size, height: size)
        .clipShape(.circle)
        .animation(.smooth, value: id.flatMap { Pictures.shared.images[$0] } != nil)
        .accessibilityHidden(true)
        .task(id: id) { if let id { await Pictures.shared.load(id) } }
    }
}

/// What has been asked for, where it stands, why the selector hasn't found it, and Delete.
private struct RequestDetail: View {
    let item: ActiveRequest
    @Environment(\.dismiss) private var dismiss
    @State private var deleting: Deletable?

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
                        Label(item.looking.isEmpty ? item.note : "Looking for a copy",
                              systemImage: mark(item.looking.isEmpty ? item.note : "Looking or downloading") ?? "clock")
                            .foregroundStyle(.secondary)
                    }
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
                }
                Section {
                    if let status = item.status, !item.looking.isEmpty { LabeledContent("Request", value: status) }
                    let asked = Set(item.requests.flatMap(\.seasons)).sorted()
                    if !asked.isEmpty { LabeledContent("Asked For", value: seasonNames(asked)) }
                }
                ForEach(item.looking.sorted { ($0.season ?? 0) < ($1.season ?? 0) }) { job in
                    Section(job.season.map { "Season \($0) · " + episodeNames(job.episodes) } ?? "Why It Isn’t Here Yet") {
                        Text(job.reason)
                    }
                }
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Close", systemImage: "xmark") { dismiss() } }
                if let deletable {
                    ToolbarItem(placement: .primaryAction) {
                        Menu("More", systemImage: "ellipsis") {
                            Button("Delete…", systemImage: "trash", role: .destructive) { deleting = deletable }
                        }
                    }
                }
            }
            .deletes($deleting)
        }
    }
}

/// Someone's movies and shows, best known first.
struct PersonPage: View {
    let person: PersonSummary
    let choose: (SearchResults.Title) -> Void
    @State private var details: PersonDetails?
    @State private var failure: String?

    var body: some View {
        ScrollView {
            if let details {
                VStack(alignment: .leading, spacing: 28) {
                    header(details)
                    // A director's own films come first.
                    let sections = [("Appears In", details.cast), ("Directed", details.directing)]
                    ForEach(details.department == "Directing" ? sections.reversed() : sections, id: \.0) { title, titles in
                        if !titles.isEmpty {
                            VStack(alignment: .leading, spacing: 10) {
                                ShelfHeader(title)
                                TitleGrid(titles: titles, choose: choose)
                            }
                        }
                    }
                }
                .padding(.bottom, 40)
            }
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
                Text(facts.joined(separator: " · ")).font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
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

/// Text cut to a few lines, with More under it only when something was cut.
private struct ShortenedText: View {
    let text: String
    let lines: Int
    @Binding var isWhole: Bool
    @State private var whole: CGFloat = 0
    @State private var shown: CGFloat = 0

    var body: some View {
        Text(text).font(.body).lineLimit(isWhole ? nil : lines)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { shown = $0 }
            .background {
                Text(text).font(.body).fixedSize(horizontal: false, vertical: true).hidden()
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { whole = $0 }
            }
        if !isWhole, whole > shown + 1 {
            Button("More") { withAnimation { isWhole = true } }.font(.subheadline.weight(.semibold))
        }
    }
}

/// A title to ask for, with its seasons for a show, its scores and trailer, and more like it to open in turn.
struct RequestSheet: View {
    let title: SearchResults.Title
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            RequestPage(title: title, isFirst: true) { dismiss() }
                .navigationDestination(for: SearchResults.Title.self) { RequestPage(title: $0, isFirst: false) { dismiss() } }
        }
        .presentationSizing(.page)     // On iPad, a page rather than a small card that cuts off the seasons.
    }
}

/// One title in the request sheet, laid out as a movie's page in the library: the backdrop from edge to edge with the
/// title over it, the facts and scores, Request beside the trailer, then the overview, seasons, ratings and more like
/// it. Sends at most one request each time it opens.
private struct RequestPage: View {
    let title: SearchResults.Title
    /// The sheet's own first page; a page opened from More Like This has Back as well.
    let isFirst: Bool
    let close: () -> Void
    @State private var details: TitleDetails?
    @State private var seasons: Set<Int> = []
    @State private var result: String?
    /// Seerr took the request.
    @State private var sent = false
    @State private var isSending = false
    @State private var abouts = Abouts.shared
    @State private var position = ScrollPosition(edge: .top)
    @State private var showsWholeOverview = false
    @Environment(\.openURL) private var openURL

    /// Opens with the request state and seasons the server read ahead, when Discover's answers brought them; the sheet
    /// asks for them again as it opens.
    init(title: SearchResults.Title, isFirst: Bool, close: @escaping () -> Void) {
        self.title = title
        self.isFirst = isFirst
        self.close = close
        let kept: TitleDetails? = Screens.shared.peek("title", ["type": title.type, "id": title.id])
        _details = State(initialValue: kept)
        _seasons = State(initialValue: kept.map { Preferences.startingSeasons($0.requestable) } ?? [])
    }

    private var about: TitleAbout? { abouts[title.type, title.id] }
    private var backdrop: String? { title.backdrop ?? about?.backdrop }
    private var requestable: Set<Int> { details?.requestable ?? [] }
    private var canSend: Bool {
        details?.canRequest == true && result == nil && !isSending && (title.type == "movie" || !seasons.isEmpty)
    }

    /// "2026 · Science Fiction · 2 hr, 47 min · PG-13", as much as is known.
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
                if let more = about?.more, !more.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        ShelfHeader("More Like This")
                        Shelf {
                            ForEach(more, id: \.self) { item in
                                NavigationLink(value: item) {
                                    Tile(picture: item.picture, symbol: item.symbol, title: item.title, note: item.year, badge: mark(item.note))
                                }
                                .buttonStyle(.plain)
                                .frame(width: 112)
                            }
                        }
                    }
                }
            }
            .padding(.bottom, 40)
        }
        .scrollPosition($position)
        .heroBar(title.title, hasPicture: backdrop != nil)
        .toolbar {
            ToolbarItem(placement: isFirst ? .cancellationAction : .topBarTrailing) {
                Button(result == nil ? "Close" : "Done", systemImage: result == nil ? "xmark" : "checkmark", action: close)
                    .disabled(isSending)
            }
        }
        .interactiveDismissDisabled(isSending)
        .animation(.smooth, value: about != nil)
        .animation(.smooth, value: result)
        .task {
            do {
                let found: TitleDetails = try await Helper.call("title", ["type": title.type, "id": title.id])
                // Every season not yet asked for starts ticked: the main button says how many it asks for. Ticks made
                // since the sheet opened stay, unless the seasons that can be asked for changed.
                if details == nil || found.requestable != requestable { seasons = Preferences.startingSeasons(found.requestable) }
                details = found
            } catch {
                result = error.localizedDescription
            }
            // tests/phone-screens.py: "send:sheet" presses Request, then closes the sheet once it has answered.
            if isFirst, Preview.word("send") == "sheet" {
                await send()
                try? await Task.sleep(for: .seconds(1.5))
                close()
            }
        }
        .task {
            await abouts.load(title.type, title.id)
            // tests/phone-screens.py: "sheet:end" shows the bottom of the sheet, once all of it is there.
            if isFirst, Preview.word("sheet") == "end" {
                for _ in 0..<50 where details == nil && result == nil { try? await Task.sleep(for: .milliseconds(100)) }
                try? await Task.sleep(for: .seconds(1.5))
                position.scrollTo(edge: .bottom)
            }
        }
    }

    /// Request, as the library's Play: the page's one main button, with the trailer round beside it.
    private var actions: some View {
        VStack(spacing: 10) {
            HStack(spacing: 12) {
                if let state = asked {
                    Label(state, systemImage: mark(state) ?? "checkmark")
                        .font(.headline)
                        .frame(maxWidth: .infinity, minHeight: 50)
                        .glassEffect(.regular, in: .capsule)
                } else {
                    sendButton
                }
                if let trailer = about?.trailerURL {
                    Button { openURL(trailer) } label: {
                        Image(systemName: "play.rectangle").font(.title3.weight(.semibold)).frame(width: 50, height: 50)
                    }
                    .buttonStyle(.plain)
                    .glassEffect(.regular.interactive(), in: .circle)
                    .accessibilityLabel("Trailer")
                    .accessibilityHint("Opens YouTube")
                }
            }
            if let result {
                Text(result).font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
            } else if let details, !details.canRequest, !details.message.isEmpty, asked == nil {
                Text(details.message).font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
            }
        }
    }

    private var sendButton: some View {
        Button { Task { await send() } } label: {
            if isSending {
                ProgressView().tint(Color(.systemBackground))
            } else {
                Label(requestName, systemImage: "plus")
            }
        }
        .buttonStyle(MainButtonStyle())
        .disabled(!canSend)
    }

    /// What the main button says once nothing more can be asked for: "Requested" or "In your library".
    private var asked: String? {
        if sent { return "Requested" }
        guard let details, !details.canRequest else { return nil }
        return title.note.isEmpty ? nil : title.note
    }

    private var requestName: String {
        guard title.type == "tv", let details else { return "Request" }
        return seasonsName(seasons, of: Set(details.seasons.map(\.number)))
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
                    ShortenedText(text: summary, lines: 4, isWhole: $showsWholeOverview)
                }
                if !streaming.isEmpty {
                    StreamingLine(streaming: streaming, yours: about?.yours ?? [])
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal)
        }
    }

    /// A show's seasons to tick, as a card; one already asked for or in the library stays ticked.
    private func seasonList(_ all: [TitleDetails.Season]) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Text("Seasons").font(.title3.bold())
                Spacer()
                if requestable.count > 1, result == nil {
                    Button(seasons == requestable ? "Clear" : "Select All") { seasons = seasons == requestable ? [] : requestable }
                        .font(.subheadline.weight(.semibold))
                        .disabled(isSending)
                }
            }
            VStack(spacing: 0) {
                ForEach(all) { season in
                    Toggle(isOn: Binding(get: { seasons.contains(season.number) || !season.requestable },
                                         set: { if $0 { seasons.insert(season.number) } else { seasons.remove(season.number) } })) {
                        VStack(alignment: .leading, spacing: 1) {
                            Text("Season \(season.number)").font(.body)
                            Text(season.requestable ? episodeCount(season.episodes) : "Requested or in your library")
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                    .disabled(!season.requestable || result != nil || isSending)
                    .padding(.horizontal, 16)
                    .frame(minHeight: 56)
                    if season.id != all.last?.id { Divider().padding(.leading, 16) }
                }
            }
            .background(.background.secondary, in: .rect(cornerRadius: 16, style: .continuous))
            // A long list puts the main button out of sight, so it is under the seasons as well.
            if all.count > 4, asked == nil, details?.canRequest == true { sendButton }
        }
        .padding(.horizontal)
    }

    private func send() async {
        guard canSend else { return }
        isSending = true
        defer { isSending = false }
        do {
            let reply: RequestOutcome = try await Helper.call("request", [
                "type": title.type, "id": title.id,
                "seasons": title.type == "tv" ? seasons.sorted() : NSNull()], timeout: 60)
            sent = !["unavailable", "failed"].contains(reply.outcome)
            result = [reply.message, reply.detail].compactMap(\.self).joined(separator: " ")
            // Its row on a top list and its poster in Explore show Requested once the sheet closes, as after its +.
            if sent { QuickRequests.shared.requested(title) }
        } catch {
            result = changeProblem(error)
        }
    }
}
