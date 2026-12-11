import SwiftUI

/// The iPad's search tab, as the Mac's search on Home: the movies, shows and books in the library whose title has every
/// word typed, as the person types; then, once they press Search, what Discover finds that the library doesn't have and
/// the people it finds, each opening its page on the tab's stack. It is Discover's search too, which has none of its
/// own. Offline, the library alone.
struct PadSearch: View {
    private struct Owned: Identifiable {
        enum Page { case movie(Library.Movie), show(Library.Show), book(BookLibrary.Book) }
        let id, title, subtitle, symbol: String
        let picture: String?
        let aspect: CGFloat
        let added: Double
        let page: Page
        /// "movie-438631", or "tv-the war of the worlds" for a show Sonarr has no TMDB number for: how Discover
        /// would list it.
        var discover: [String] = []
    }

    @Environment(Store.self) private var store
    @State private var query = Preview.word("search") ?? ""
    @State private var found: SearchResults?
    @State private var isFinding = false
    @State private var failure: String?
    @State private var path = NavigationPath()

    var body: some View {
        let owned = owned
        // Not again what is above.
        let shown = Set(owned.flatMap(\.discover))
        let more = (found?.results ?? []).filter {
            !shown.contains("\($0.type)-\($0.id)") && !($0.type == "tv" && shown.contains("tv-" + $0.title.lowercased()))
        }
        let people = found?.people ?? [], peopleFirst = found?.peopleFirst == true
        NavigationStack(path: $path) {
            ScrollView {
                VStack(alignment: .leading, spacing: PadLook.section) {
                    // Offline, one asked before the app knew has no failure to show: the library is all there is, as on the Mac.
                    if let failure, Reach.shared.isOnline {
                        Label(failure, systemImage: "exclamationmark.triangle.fill").symbolRenderingMode(.multicolor)
                            .padding(.horizontal, PadLook.page)
                    }
                    // First when what was typed looks like someone's name.
                    if peopleFirst, !people.isEmpty { peopleShelf(people) }
                    if !owned.isEmpty {
                        VStack(alignment: .leading, spacing: 16) {
                            SectionTitle("In Your Library")
                            PadPosterGrid {
                                ForEach(owned) { item in
                                    link(item)
                                }
                            }
                        }
                    }
                    if !more.isEmpty {
                        VStack(alignment: .leading, spacing: 16) {
                            SectionTitle("From Discover")
                            PadPosterGrid {
                                ForEach(more, id: \.self) { title in DiscoverTile(title: title) { path.append($0) } }
                            }
                        }
                    }
                    if !peopleFirst, !people.isEmpty { peopleShelf(people) }
                    if isFinding, !owned.isEmpty {
                        ProgressView().frame(maxWidth: .infinity)
                    } else if found == nil, !owned.isEmpty, Reach.shared.isOnline {
                        Text("Press Search to look in Discover too.").font(.footnote).foregroundStyle(.secondary)
                            .padding(.horizontal, PadLook.page)
                    }
                }
                .padding(.vertical, 16)
            }
            .overlay {
                if !query.isEmpty, owned.isEmpty, more.isEmpty, people.isEmpty {
                    if isFinding {
                        ProgressView().controlSize(.large)
                    } else if found != nil {
                        ContentUnavailableView.search(text: query)
                    } else if failure == nil || !Reach.shared.isOnline {
                        ContentUnavailableView("Not in Your Library", systemImage: "magnifyingglass",
                                               description: Reach.shared.isOnline ? Text("Press Search to look for “\(query)” in Discover.") : nil)
                    }
                }
            }
            .navigationTitle("Search")
            .searchable(text: $query, placement: .shelf, prompt: "Movies, Shows and Books")
            .onSubmit(of: .search) { Task { await find() } }
            .onChange(of: query) { (found, failure) = (nil, nil) }
            .onChange(of: Reach.shared.isOnline) { failure = nil }     // Or the server back would show it wasn't answering.
            .task {
                guard !query.isEmpty else { return }
                await find()
                // tests/phone-screens.py: "open:N" opens Discover's Nth result (offline, for tests/offline.py, the
                // library's), "person:N" the Nth person's page.
                if let n = Preview.number("open"), let titles = found?.results, titles.indices.contains(n - 1) {
                    path.append(titles[n - 1])
                } else if let n = Preview.number("open"), !Reach.shared.isOnline, let item = owned.dropFirst(n - 1).first {
                    switch item.page {
                    case .movie(let movie): path.append(movie)
                    case .show(let show): path.append(show)
                    case .book(let book): path.append(book)
                    }
                }
                if let n = Preview.number("person"), let people = found?.people, people.indices.contains(n - 1) {
                    path.append(people[n - 1])
                }
            }
            .serverItem()
            .libraryDestinations()
            .navigationDestination(for: PersonSummary.self) { PadPerson(person: $0).serverItem() }
        }
        .environment(\.openTitle) { path.append($0) }
        .pageHistory($path)
    }

    private func peopleShelf(_ people: [PersonSummary]) -> some View {
        PadShelf(title: "People") {
            ForEach(people, id: \.self) { person in
                NavigationLink(value: person) {
                    VStack(spacing: 8) {
                        Portrait(id: person.picture, name: person.name, size: 112)
                        VStack(spacing: 2) {
                            Text(person.name).font(.subheadline.weight(.medium)).lineLimit(2)
                            if !person.knownFor.isEmpty {
                                Text(person.knownFor).font(.footnote).foregroundStyle(.secondary).lineLimit(1)
                            }
                        }
                        .multilineTextAlignment(.center)
                    }
                    .frame(width: 124)
                    .contentShape(.rect)
                }
                .buttonStyle(Pressable())
            }
        }
    }

    @ViewBuilder private func link(_ item: Owned) -> some View {
        let cell = PadPoster(picture: item.picture, title: item.title, subtitle: item.subtitle, symbol: item.symbol, aspect: item.aspect)
        switch item.page {
        case .movie(let movie): NavigationLink(value: movie) { cell }.buttonStyle(Pressable())
        case .show(let show): NavigationLink(value: show) { cell }.buttonStyle(Pressable())
        case .book(let book): NavigationLink(value: book) { cell }.buttonStyle(Pressable())
        }
    }

    private var owned: [Owned] {
        let words = Self.words(query).split(separator: " ")
        guard !words.isEmpty else { return [] }
        let matches = { (title: String) in
            let text = " " + Self.words(title)
            return words.allSatisfy { text.contains(" " + $0) }
        }
        let movies = (store.library?.movies ?? []).filter { matches($0.title) }.map { movie in
            Owned(id: "movie-\(movie.tmdbId)", title: movie.title, subtitle: movie.year > 0 ? String(movie.year) : "", symbol: "film",
                  picture: movie.picture, aspect: 2.0 / 3, added: movie.added ?? 0, page: .movie(movie), discover: ["movie-\(movie.tmdbId)"])
        }
        let shows = (store.library?.shows ?? []).filter { matches($0.title) }.map { show in
            Owned(id: "show-\(show.tvdbId)", title: show.title, subtitle: show.year > 0 ? String(show.year) : "", symbol: "tv",
                  picture: show.picture, aspect: 2.0 / 3, added: show.added ?? 0, page: .show(show),
                  discover: [show.tmdbId.map { "tv-\($0)" }, "tv-" + show.title.lowercased()].compactMap(\.self))
        }
        let books = (store.books?.books ?? []).filter { matches($0.title) }.map { book in
            Owned(id: "book-\(book.id)", title: book.title, subtitle: book.author, symbol: "book.closed", picture: book.picture,
                  aspect: 2.0 / 3, added: book.added, page: .book(book))
        }
        return (movies + shows).sorted { $0.added > $1.added } + books.sorted { $0.added > $1.added }
    }

    /// Lower case, without accents, and with anything but letters and digits as a space: "Spider-Man" as "spider man".
    private static func words(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .replacing(/[^\p{L}\p{N}]+/, with: " ")
            .trimmingCharacters(in: .whitespaces)
    }

    private func find() async {
        let wanted = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !wanted.isEmpty, !isFinding, Reach.shared.isOnline else { return }
        isFinding = true
        defer { isFinding = false }
        do {
            let results: SearchResults = try await Helper.call("search", ["query": wanted])
            if query.trimmingCharacters(in: .whitespacesAndNewlines) == wanted { found = results }
            failure = nil
        } catch {
            failure = error.localizedDescription
        }
    }
}
