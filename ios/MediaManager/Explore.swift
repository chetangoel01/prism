import SwiftUI

// Discover's ways in beyond its rows: Explore, every movie or show narrowed by genre, decade, score, streaming service
// and language; the top lists from IMDb, Letterboxd and Rotten Tomatoes; and the streaming services to browse by.

/// Movies or shows for one choice, with the choices along the top and more coming as the person scrolls.
struct ExplorePage: View {
    @State private var model: Exploring

    init(choice: ExploreChoice, services: [StreamingService]) {
        _model = State(initialValue: Exploring(choice, services: services))
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                ExploreFilters(model: model)
                PosterGrid {
                    ForEach(model.titles, id: \.self) { DiscoverTile(title: $0) }
                }
                if !model.titles.isEmpty { footer }
            }
            .padding(.vertical, 8)
        }
        .overlay { if model.titles.isEmpty { empty.padding(.top, 60) } }
        .overlay(alignment: .bottom) { QuickRequestBar() }
        .navigationTitle(model.choice.title)
        .navigationBarTitleDisplayMode(.inline)
        .task { await model.start() }
    }

    /// More as the bottom comes into view, read again each time a page arrives while it is still in view.
    @ViewBuilder private var footer: some View {
        if model.hasMore {
            ProgressView().frame(maxWidth: .infinity).padding(.vertical, 24)
                .task(id: model.page) { await model.more() }
        } else if model.failure != nil {
            Button("Try Again") { Task { await model.retry() } }.buttonStyle(.glass).frame(maxWidth: .infinity).padding(.vertical, 24)
        }
    }

    @ViewBuilder private var empty: some View {
        if let failure = model.failure {
            EmptyScreen(title: "Couldn’t Load These", symbol: "exclamationmark.triangle", message: failure,
                        action: ("Try Again", { Task { await model.retry() } }))
        } else if model.isLoading || model.page == 0 {
            ProgressView()
        } else {
            ContentUnavailableView("Nothing Matches", systemImage: "line.3.horizontal.decrease.circle",
                                   description: Text("Try fewer filters."))
        }
    }
}

/// Explore's choices in a row that scrolls sideways: Movies or Shows, then a menu for each choice. One in use is
/// tinted and says what it is set to.
struct ExploreFilters: View {
    @Bindable var model: Exploring

    var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                Picker("Show", selection: Binding(get: { model.choice.type }, set: { model.choice = model.choice.of($0) })) {
                    Text("Movies").tag("movie")
                    Text("Shows").tag("tv")
                }
                .pickerStyle(.segmented)
                .fixedSize()
                menu(model.choice.order.name, symbol: model.choice.order.symbol, isSet: false) {
                    Picker("Order", selection: $model.choice.order) {
                        ForEach(ExploreChoice.Order.allCases) { Label($0.name, systemImage: $0.symbol).tag($0) }
                    }
                }
                menu(model.choice.genre?.name ?? "Genre", isSet: model.choice.genre != nil) {
                    Picker("Genre", selection: $model.choice.genre) {
                        Text("Any Genre").tag(Genre?.none)
                        ForEach(model.choosableGenres, id: \.self) { Text($0.name).tag(Optional($0)) }
                    }
                }
                menu(model.choice.decade.map { "\($0)s" } ?? "Decade", isSet: model.choice.decade != nil) {
                    Picker("Decade", selection: $model.choice.decade) {
                        Text("Any Decade").tag(Int?.none)
                        ForEach(ExploreChoice.decades, id: \.self) { Text("\(String($0))s").tag(Optional($0)) }
                    }
                }
                menu(model.choice.rating.map { "\($0)+ Rated" } ?? "Rating", isSet: model.choice.rating != nil) {
                    Picker("Rating", selection: $model.choice.rating) {
                        Text("Any Rating").tag(Int?.none)
                        ForEach(ExploreChoice.ratings, id: \.self) { Label("\($0) and Up", systemImage: "star").tag(Optional($0)) }
                    }
                }
                if !model.services.isEmpty || model.choice.service != nil {
                    menu(model.choice.service?.name ?? "Streaming", isSet: model.choice.service != nil) {
                        Picker("Streaming On", selection: $model.choice.service) {
                            Text("Any Service").tag(StreamingService?.none)
                            ForEach(model.services) { Text($0.name).tag(Optional($0)) }
                        }
                    }
                }
                menu(model.choice.language.map(ExploreChoice.languageName) ?? "Language", isSet: model.choice.language != nil) {
                    Picker("Original Language", selection: $model.choice.language) {
                        Text("Any Language").tag(String?.none)
                        ForEach(ExploreChoice.languages, id: \.self) { Text(ExploreChoice.languageName($0)).tag(Optional($0)) }
                    }
                }
                if model.choice.isNarrowed {
                    Button("Clear", systemImage: "xmark") {
                        var cleared = ExploreChoice()
                        (cleared.type, cleared.order) = (model.choice.type, model.choice.order)
                        model.choice = cleared
                    }
                    .labelStyle(.iconOnly)
                    .font(.subheadline.weight(.semibold))
                    .keepsToItsRoom()
                    .frame(width: 36, height: 36)
                    .background(Color(.secondarySystemFill), in: .circle)
                    .buttonStyle(.plain)
                }
            }
            .pageMargins()
        }
        .scrollIndicators(.hidden)
        .animation(Motion.layout, value: model.choice)
    }

    private func menu(_ title: String, symbol: String? = nil, isSet: Bool, @ViewBuilder content: () -> some View) -> some View {
        Menu(content: content) {
            HStack(spacing: 5) {
                if let symbol { Image(systemName: symbol).font(.footnote.weight(.semibold)) }
                Text(title).lineLimit(1)
                Image(systemName: "chevron.down").font(.caption2.weight(.bold)).opacity(0.55)
            }
            .font(.subheadline.weight(.semibold))
            .padding(.horizontal, 14)
            .frame(minHeight: 34)
            .foregroundStyle(isSet ? Color.accentColor : .primary)
            .background(isSet ? Color.accentColor.opacity(0.16) : Color(.secondarySystemFill), in: .capsule)
            .contentShape(.capsule)
        }
        .buttonStyle(.plain)
    }
}

/// One top list in its order: its place, poster, year and state on each row, with + to ask for a movie.
struct ChartPage: View {
    @State private var model: Charting
    @State private var hidesOwned = false
    @State private var position = ScrollPosition(edge: .top)
    /// The screens tests' words were acted on: the list reads itself again each time a page closes over it.
    @State private var previewed = false
    @Environment(\.openURL) private var openURL
    @Environment(\.openTitle) private var openTitle

    init(summary: ChartSummary) {
        _model = State(initialValue: Charting(summary))
    }

    private var shown: [SearchResults.Title] {
        (model.chart?.results ?? []).filter { !hidesOwned || ![4, 5].contains($0.status) }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                header
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 340), spacing: 24, alignment: .top)], spacing: 0) {
                    if model.chart == nil, model.failure == nil {
                        ForEach(0..<8, id: \.self) { _ in ChartRowPlaceholder(rank: 34, poster: 54, spacing: 12) }
                    } else {
                        ForEach(shown, id: \.self) { ChartRow(title: $0) }
                    }
                }
                .pageMargins()
            }
            .padding(.vertical, 8)
        }
        .scrollPosition($position)
        .overlay {
            if model.chart == nil, let failure = model.failure {
                EmptyScreen(title: "Couldn’t Load This List", symbol: "exclamationmark.triangle", message: failure,
                            action: ("Try Again", { Task { await model.load() } }))
            }
        }
        .animation(Motion.appear, value: model.chart == nil)
        .overlay(alignment: .bottom) { QuickRequestBar() }
        .nameInBar(model.summary.name, after: 40)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu("Options", systemImage: "ellipsis") {
                    Toggle("Hide Ones in Your Library", systemImage: "checkmark.circle", isOn: $hidesOwned)
                    if let page = model.page {
                        Button("Open the List", systemImage: "safari") { openURL(page) }
                    }
                }
            }
        }
        .animation(Motion.layout, value: hidesOwned)
        .task {
            await model.load()
            await preview()
        }
    }

    /// tests/phone-screens.py: "row:11" brings the list's 11th movie into the middle. "send:plus" then asks for it with
    /// its +, and "send:sheet" opens its sheet, where Request is pressed for it, as tapping its row and Request do.
    private func preview() async {
        guard !previewed, let n = Preview.number("row"), shown.indices.contains(n - 1) else { return }
        previewed = true
        let title = shown[n - 1]
        try? await Task.sleep(for: .seconds(0.5))
        position.scrollTo(id: title, anchor: .center)
        try? await Task.sleep(for: .seconds(0.5))
        switch Preview.word("send") {
        case "plus": QuickRequests.shared.request(title)
        case "sheet": openTitle(title)
        default: break
        }
    }

    private var header: some View {
        HStack(spacing: 14) {
            RatingMark(kind: model.summary.kind, size: 34)
            VStack(alignment: .leading, spacing: 2) {
                Text(model.summary.name).font(.title2.bold())
                Text(model.detail).font(.subheadline).foregroundStyle(.secondary)
            }
        }
        .pageMargins()
    }
}

/// A top list's row while the list comes, in the row's own shape: its place's width, its poster and two lines.
struct ChartRowPlaceholder: View {
    let rank: CGFloat
    let poster: CGFloat
    let spacing: CGFloat

    var body: some View {
        HStack(spacing: spacing) {
            Color.clear.frame(width: rank, height: 1)
            RoundedRectangle(cornerRadius: 6, style: .continuous).fill(.primary.opacity(0.08)).frame(width: poster, height: poster * 1.5)
            PendingLines(widths: [180, 60], tops: [0, 3], line: 20)
            Spacer(minLength: 0)
        }
        .padding(.vertical, 8)
        .accessibilityHidden(true)
    }
}

/// A top list's row: its place, poster, name, year, Tomatometer and state, with + to ask for a movie.
private struct ChartRow: View {
    let title: SearchResults.Title
    @Environment(\.openTitle) private var openTitle
    @State private var requests = QuickRequests.shared

    var body: some View {
        let asked = requests.isAsked(title)
        let state = asked ? "Requested" : title.note
        HStack(spacing: 12) {
            Button { openTitle(title) } label: {
                HStack(spacing: 12) {
                    Text(title.rank.map(String.init) ?? "")
                        .font(.title3.weight(.bold)).monospacedDigit()
                        .foregroundStyle(.secondary)
                        .frame(minWidth: 34, alignment: .trailing)
                    Artwork(id: title.picture, title: title.title, symbol: title.symbol, radius: 6).frame(width: 54)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(title.title).font(.headline).lineLimit(2)
                        HStack(spacing: 6) {
                            Text(title.year)
                            if let score = title.tomatometer {
                                RatingMark(kind: .tomatoes, size: 13, fresh: score >= 60)
                                Text("\(score)%")
                            }
                        }
                        .font(.subheadline).foregroundStyle(.secondary)
                        if let symbol = mark(state) {
                            Label(state, systemImage: symbol).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            if title.canAsk, !asked {
                AddButton(label: "Request \(title.title)") { requests.request(title) }
                    .transition(.scale.combined(with: .opacity))
            }
        }
        .padding(.vertical, 8)
        .animation(Motion.layout, value: asked)
        .sensoryFeedback(.success, trigger: asked) { _, now in now }
    }
}

/// Discover's Top Lists: a card for each, with its mark and the first few posters fanned out. Larger text makes it
/// taller, every one in the row alike, and at the largest sizes one poster leaves the name its room.
struct ChartCard: View {
    let summary: ChartSummary
    /// Two lines of name and the count.
    @ScaledMetric(relativeTo: .headline) private var words: CGFloat = 66
    @Environment(\.dynamicTypeSize) private var size

    private var tint: Color {
        switch summary.kind {
        case .imdb: Color(red: 0.35, green: 0.28, blue: 0.02)
        case .letterboxd: Color(red: 0.12, green: 0.16, blue: 0.2)
        case .tomatoes: Color(red: 0.42, green: 0.07, blue: 0.04)
        case .hardcover, .goodreads, .storygraph: .gray     // Books have no top lists.
        }
    }

    var body: some View {
        let posters = Array(summary.pictures.prefix(size.isAccessibilitySize ? 1 : 3))
        HStack(alignment: .bottom, spacing: 0) {
            VStack(alignment: .leading, spacing: 6) {
                RatingMark(kind: summary.kind, size: 24)
                Spacer(minLength: 0)
                Text(summary.name).font(.headline).lineLimit(2).minimumScaleFactor(0.85).multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                Text("\(summary.count) movies").font(.caption).lineLimit(1).opacity(0.75)
            }
            .frame(maxHeight: .infinity, alignment: .topLeading)
            .layoutPriority(1)     // The posters give way to the name.
            Spacer(minLength: 4)
            ZStack(alignment: .bottomTrailing) {
                ForEach(Array(posters.enumerated().reversed()), id: \.offset) { index, picture in
                    Artwork(id: picture, title: "", symbol: "film", radius: 6)
                        .frame(width: 62)
                        .shadow(color: .black.opacity(0.35), radius: 6, y: 3)
                        .rotationEffect(.degrees(Double(index) * -6), anchor: .bottom)
                        .offset(x: CGFloat(index) * -22)
                }
            }
            // Offsets and turns don't take up room, so the frame holds the whole fan: three posters 22 pt
            // apart plus what the back one leans, and the name never runs under them.
            .frame(width: size.isAccessibilitySize ? 62 : 62 + 2 * 22 + 8, alignment: .bottomTrailing)
            .padding(.trailing, 4)
        }
        .foregroundStyle(.white)
        .padding(16)
        .frame(width: 300, height: 84 + words)
        .background(tint.gradient, in: .rect(cornerRadius: 20, style: .continuous))
        .contentShape(.rect(cornerRadius: 20, style: .continuous))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(summary.name), \(summary.count) movies")
    }
}

/// A streaming service to browse by: its logo, or its name on a tile when there is none.
struct ServiceTile: View {
    let service: StreamingService
    @Environment(\.dynamicTypeSize) private var size

    var body: some View {
        VStack(spacing: 6) {
            ZStack {
                RoundedRectangle(cornerRadius: 18, style: .continuous).fill(.quaternary)
                if let image = service.picture.flatMap({ Pictures.shared[$0] }) {
                    Image(uiImage: image).resizable().scaledToFill().transition(.opacity)
                } else {
                    Text(service.name).font(.subheadline.weight(.bold)).multilineTextAlignment(.center).padding(6)
                        .minimumScaleFactor(0.7)
                }
            }
            .frame(width: 76, height: 76)
            .clipShape(.rect(cornerRadius: 18, style: .continuous))
            // An edge for a logo as dark as the page, as Netflix's is in dark mode.
            .overlay { RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(.separator, lineWidth: 0.5) }
            Text(service.name).font(.caption).lineLimit(size > .xLarge ? 2 : 1, reservesSpace: true)
                .multilineTextAlignment(.center).foregroundStyle(.secondary)
        }
        .frame(width: size.isAccessibilitySize ? 112 : 84)
        .contentShape(.rect)
        .task(id: service.picture) { if let picture = service.picture { await Pictures.shared.load(picture) } }
        .animation(Motion.appear, value: service.picture.flatMap { Pictures.shared[$0] } != nil)
    }
}

/// A way into Explore as a card: one quiet colour, its symbol in the top corner and its name at the bottom, and
/// nothing else, so the grid reads calmly. Books' cards have their own colours, and a top list's the years it spans.
struct BrowseCard: View {
    let name: String
    var style: BrowseStyle?
    /// In the top corner opposite the symbol: "1953 – 2026".
    var note = ""
    var lines = 1
    @Environment(\.horizontalSizeClass) private var sizeClass

    var body: some View {
        let style = style ?? BrowseStyle.of(name)
        let regular = sizeClass == .regular
        let shape = RoundedRectangle(cornerRadius: 18, style: .continuous)
        LinearGradient(colors: [style.top, style.bottom], startPoint: .topLeading, endPoint: .bottomTrailing)
            .overlay(alignment: .topTrailing) {
                Image(systemName: style.symbol)
                    .font(.system(size: regular ? 25 : 22))
                    .foregroundStyle(.white.opacity(0.92))
                    // One flat outline in both looks: some symbols (face.smiling) fill in dark mode, and some (tv) tint
                    // a layer of their own.
                    .symbolRenderingMode(.monochrome)
                    .environment(\.colorScheme, .light)
                    .padding(.top, 13)
                    .padding(.trailing, 14)
                    .accessibilityHidden(true)
            }
            .overlay(alignment: .topLeading) {
                if !note.isEmpty {
                    Text(note)
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(.white.opacity(0.8))
                        .monospacedDigit()
                        .lineLimit(1)
                        .padding(.top, 14)
                        .padding(.leading, 14)
                }
            }
            .overlay(alignment: .bottomLeading) {
                Text(name)
                    .font(.system(size: regular ? 19 : 17, weight: .semibold))
                    .foregroundStyle(.white)
                    .lineLimit(lines)
                    .minimumScaleFactor(0.8)
                    .padding(.horizontal, 14)
                    .padding(.bottom, 12)
            }
            .frame(height: regular ? 104 : 92)
            .clipShape(shape)
            .contentShape(shape)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(name)
    }
}
