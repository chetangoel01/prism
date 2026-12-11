import SwiftUI

// Discover's ways in on the iPad, as the Mac's: Explore with its choices as quiet menus, a top list's rows, and a
// person's page. A title opens its page on the tab's stack. The + to ask for a title shows only under a pointer;
// holding a title offers Request.

/// Movies or shows for one choice: the page's title, its choices as quiet menus on one line, then the posters, with
/// more coming as the person scrolls.
struct PadExplore: View {
    @State private var model: Exploring
    @Environment(\.openTitle) private var open

    init(choice: ExploreChoice, services: [StreamingService]) {
        _model = State(initialValue: Exploring(choice, services: services))
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Explore").font(.largeTitle.bold()).accessibilityAddTraits(.isHeader).padding(.horizontal, PadLook.page)
                    PadExploreMenus(model: model)
                }
                PadPosterGrid {
                    ForEach(model.titles, id: \.self) { DiscoverTile(title: $0, choose: open) }
                }
                if !model.titles.isEmpty { footer }
            }
            .padding(.vertical, 16)
        }
        .overlay { if model.titles.isEmpty { empty.padding(.top, 60) } }
        .overlay(alignment: .bottom) { QuickRequestBar() }
        .navigationBarTitleDisplayMode(.inline)
        .task {
            await model.start()
            // tests/phone-screens.py: "filters:set" narrows it by the longest genre name, a decade, a rating and a
            // language.
            if Preview.word("filters") != nil, let genre = model.choosableGenres.max(by: { $0.name.count < $1.name.count }) {
                var narrowed = model.choice
                (narrowed.genre, narrowed.decade, narrowed.rating, narrowed.language) = (genre, 1990, 7, "fr")
                model.choice = narrowed
            }
        }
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

/// Explore's choices as the Mac has them: Movies or Shows, the order, then each filter, saying what it is set to and
/// darker when in use. They scroll sideways when the window is too narrow for them all.
private struct PadExploreMenus: View {
    @Bindable var model: Exploring

    var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 22) {
                PadQuietMenu(title: model.choice.type == "movie" ? "Movies" : "Shows") {
                    Picker("Show", selection: Binding(get: { model.choice.type }, set: { model.choice = model.choice.of($0) })) {
                        Text("Movies").tag("movie")
                        Text("Shows").tag("tv")
                    }
                    .pickerStyle(.inline)
                }
                PadQuietMenu(title: model.choice.order.name) {
                    Picker("Order", selection: $model.choice.order) {
                        ForEach(ExploreChoice.Order.allCases) { Text($0.name).tag($0) }
                    }
                    .pickerStyle(.inline)
                }
                PadQuietMenu(title: model.choice.genre?.name ?? "Any Genre", isSet: model.choice.genre != nil) {
                    Picker("Genre", selection: $model.choice.genre) {
                        Text("Any Genre").tag(Genre?.none)
                        Divider()
                        ForEach(model.choosableGenres, id: \.self) { Text($0.name).tag(Optional($0)) }
                    }
                    .pickerStyle(.inline)
                }
                PadQuietMenu(title: model.choice.decade.map { "\(String($0))s" } ?? "Any Decade", isSet: model.choice.decade != nil) {
                    Picker("Decade", selection: $model.choice.decade) {
                        Text("Any Decade").tag(Int?.none)
                        Divider()
                        ForEach(ExploreChoice.decades, id: \.self) { Text("\(String($0))s").tag(Optional($0)) }
                    }
                    .pickerStyle(.inline)
                }
                PadQuietMenu(title: model.choice.rating.map { "\($0) and Up" } ?? "Any Rating", isSet: model.choice.rating != nil) {
                    Picker("Rating", selection: $model.choice.rating) {
                        Text("Any Rating").tag(Int?.none)
                        Divider()
                        ForEach(ExploreChoice.ratings, id: \.self) { Text("\($0) and Up").tag(Optional($0)) }
                    }
                    .pickerStyle(.inline)
                }
                if !model.services.isEmpty || model.choice.service != nil {
                    PadQuietMenu(title: model.choice.service?.name ?? "Any Service", isSet: model.choice.service != nil) {
                        Picker("Streaming On", selection: $model.choice.service) {
                            Text("Any Service").tag(StreamingService?.none)
                            Divider()
                            ForEach(model.services) { Text($0.name).tag(Optional($0)) }
                        }
                        .pickerStyle(.inline)
                    }
                }
                PadQuietMenu(title: model.choice.language.map(ExploreChoice.languageName) ?? "Any Language",
                             isSet: model.choice.language != nil) {
                    Picker("Language", selection: $model.choice.language) {
                        Text("Any Language").tag(String?.none)
                        Divider()
                        ForEach(ExploreChoice.languages, id: \.self) { Text(ExploreChoice.languageName($0)).tag(Optional($0)) }
                    }
                    .pickerStyle(.inline)
                }
                if model.choice.isNarrowed {
                    Button("Clear") {
                        var cleared = ExploreChoice()
                        (cleared.type, cleared.order) = (model.choice.type, model.choice.order)
                        model.choice = cleared
                    }
                    .font(.body.weight(.medium))
                    .buttonStyle(.plain)
                }
            }
        }
        .contentMargins(.horizontal, PadLook.page, for: .scrollContent)
        .scrollIndicators(.hidden)
        .animation(.smooth, value: model.choice)
    }
}

/// One top list in its order, as the Mac's: its mark, name and source over two columns of rows, each with its place,
/// poster, year and state. Hiding what is in the library and opening the list are in the toolbar's menu.
struct PadChart: View {
    @State private var model: Charting
    @State private var hidesOwned = false
    @State private var position = ScrollPosition(edge: .top)
    /// The screens tests' words were acted on: the list reads itself again each time a page closes over it.
    @State private var previewed = false
    @Environment(\.openURL) private var openURL
    @Environment(\.openTitle) private var open

    init(summary: ChartSummary) {
        _model = State(initialValue: Charting(summary))
    }

    private var shown: [SearchResults.Title] {
        (model.chart?.results ?? []).filter { !hidesOwned || ![4, 5].contains($0.status) }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                HStack(spacing: 16) {
                    RatingMark(kind: model.summary.kind, size: 40)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(model.summary.name).font(.largeTitle.bold()).lineLimit(2).minimumScaleFactor(0.7)
                            .accessibilityAddTraits(.isHeader)
                        Text(model.detail).foregroundStyle(.secondary)
                    }
                }
                .padding(.horizontal, PadLook.page)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 380), spacing: 28, alignment: .top)], spacing: 4) {
                    if model.chart == nil, model.failure == nil {
                        ForEach(0..<10, id: \.self) { _ in ChartRowPlaceholder(rank: 40, poster: 56, spacing: 14).padding(.horizontal, 10) }
                    } else {
                        ForEach(shown, id: \.self) { PadChartRow(title: $0) }
                    }
                }
                .padding(.horizontal, PadLook.page - 10)     // The rows' own inset, for the pointer's highlight.
            }
            .padding(.vertical, 16)
        }
        .scrollPosition($position)
        .overlay {
            if model.chart == nil, let failure = model.failure {
                EmptyScreen(title: "Couldn’t Load This List", symbol: "exclamationmark.triangle", message: failure,
                            action: ("Try Again", { Task { await model.load() } }))
            }
        }
        .animation(.easeOut(duration: 0.2), value: model.chart == nil)
        .overlay(alignment: .bottom) { QuickRequestBar() }
        .navigationBarTitleDisplayMode(.inline)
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
        .animation(.smooth, value: hidesOwned)
        .task {
            await model.load()
            await preview()
        }
    }

    /// tests/phone-screens.py: "row:11" brings the list's 11th movie into view. "send:plus" then asks for it as its +
    /// does, and "send:sheet" opens its page, where Request is pressed for it, and comes back.
    private func preview() async {
        guard !previewed, let n = Preview.number("row"), shown.indices.contains(n - 1) else { return }
        previewed = true
        let title = shown[n - 1]
        try? await Task.sleep(for: .seconds(0.5))
        position.scrollTo(id: title, anchor: .center)
        try? await Task.sleep(for: .seconds(0.5))
        switch Preview.word("send") {
        case "plus": QuickRequests.shared.request(title)
        case "sheet": open(title)
        default: break
        }
    }
}

/// A top list's row: its place, poster, name, year, Tomatometer and state, with + to ask for the title, as the phone's.
/// Under a pointer it lights; holding it offers Request.
private struct PadChartRow: View {
    let title: SearchResults.Title
    @Environment(\.openTitle) private var open
    @State private var requests = QuickRequests.shared
    @State private var isHovered = false

    var body: some View {
        let asked = requests.isAsked(title)
        let state = asked ? "Requested" : title.note
        Button { open(title) } label: {
            HStack(spacing: 14) {
                Text(title.rank.map(String.init) ?? "")
                    .font(.title2.weight(.bold)).monospacedDigit()
                    .foregroundStyle(.secondary)
                    .frame(minWidth: 40, alignment: .trailing)
                Artwork(id: title.picture, title: title.title, symbol: title.symbol, radius: 6).frame(width: 56)
                VStack(alignment: .leading, spacing: 3) {
                    Text(title.title).font(.headline).lineLimit(2)
                    HStack(spacing: 6) {
                        Text(title.year)
                        if let score = title.tomatometer {
                            RatingMark(kind: .tomatoes, size: 13, fresh: score >= 60)
                            Text("\(score)%")
                        }
                    }
                    .foregroundStyle(.secondary)
                    if let symbol = mark(state) {
                        Label(state, systemImage: symbol).font(.caption).foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.vertical, 8)
            .padding(.horizontal, 10)
            .background(Color.primary.opacity(isHovered ? 0.06 : 0), in: .rect(cornerRadius: 10))
            .contentShape(.rect)
        }
        .buttonStyle(Pressable())
        .overlay(alignment: .trailing) {
            if title.canAsk, !asked {
                Button { requests.request(title) } label: {
                    Image(systemName: "plus").font(.subheadline.weight(.bold)).frame(width: 32, height: 32).contentShape(.circle)
                }
                .buttonStyle(.plain)
                .glassEffect(.regular.interactive(), in: .circle)
                .padding(.trailing, 12)
                .accessibilityLabel("Request \(title.title)")
                .transition(.opacity)
            }
        }
        .contextMenu {
            Button("Request", systemImage: "plus") { requests.request(title) }.disabled(!title.canAsk || asked)
        }
        .onHover { isHovered = $0 }
        .animation(.snappy(duration: 0.15), value: isHovered)
        .animation(.smooth, value: asked)
        .sensoryFeedback(.success, trigger: asked) { _, now in now }
    }
}

/// Someone's page, as the Mac's: their portrait, name, a line of facts and the start of their biography over a blur of
/// the portrait, then what they appear in and directed, a director's own films first.
struct PadPerson: View {
    let person: PersonSummary
    @Environment(\.openTitle) private var open
    @State private var details: PersonDetails?
    @State private var failure: String?

    var body: some View {
        ScrollView {
            if let details {
                VStack(alignment: .leading, spacing: PadLook.section) {
                    header(details)
                    let sections = [("Appears In", details.cast), ("Directed", details.directing)]
                    ForEach(details.department == "Directing" ? sections.reversed() : sections, id: \.0) { title, titles in
                        if !titles.isEmpty {
                            VStack(alignment: .leading, spacing: 16) {
                                SectionTitle(title)
                                PadPosterGrid {
                                    ForEach(titles, id: \.self) { DiscoverTile(title: $0, choose: open) }
                                }
                            }
                        }
                    }
                }
                .padding(.vertical, 16)
            }
        }
        .background(alignment: .top) { PortraitBlur(picture: details?.picture ?? person.picture) }
        .overlay {
            if details == nil {
                if let failure { EmptyScreen(title: "Couldn’t Load This", symbol: "exclamationmark.triangle", message: failure) } else { ProgressView() }
            }
        }
        .overlay(alignment: .bottom) { QuickRequestBar() }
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
        HStack(alignment: .center, spacing: 24) {
            Portrait(id: details.picture ?? person.picture, name: details.name, size: 128)
            VStack(alignment: .leading, spacing: 6) {
                Text(details.name).font(.largeTitle.bold()).accessibilityAddTraits(.isHeader)
                let born = (try? Date(details.born, strategy: .iso8601.year().month().day()))?
                    .formatted(Date.FormatStyle(date: .long, time: .omitted, timeZone: .gmt))
                let facts = [details.department, born.map { "Born \($0)" } ?? "", details.place].filter { !$0.isEmpty }
                if !facts.isEmpty { Text(facts.joined(separator: " · ")).foregroundStyle(.secondary) }
                if !details.biography.isEmpty {
                    Text(details.biography).lineLimit(4).frame(maxWidth: 640, alignment: .leading).padding(.top, 4)
                }
            }
        }
        .padding(.horizontal, PadLook.page)
    }
}

/// A portrait blurred across the top of the page and up under the bars, fading into it.
private struct PortraitBlur: View {
    let picture: String?

    private var image: UIImage? { picture.flatMap { Pictures.shared.images[$0] } }

    var body: some View {
        Color.clear
            .frame(height: 340)
            .overlay {
                if let image {
                    Image(uiImage: image).resizable().scaledToFill().blur(radius: 60, opaque: true).saturation(1.4)
                        .overlay { Color(.systemBackground).opacity(0.3) }
                        .transition(.opacity)
                }
            }
            .clipped()
            .mask { LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom) }
            .ignoresSafeArea()
            .animation(.easeOut(duration: 0.25), value: image != nil)
            .accessibilityHidden(true)
    }
}
