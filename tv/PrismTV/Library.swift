import SwiftUI

/// Every movie, or every show, as a wall of posters in title order.
struct LibraryGrid: View {
    enum Kind { case movies, shows }

    let kind: Kind
    @Environment(Store.self) private var store

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVGrid(columns: Array(repeating: GridItem(.fixed(TVLook.poster), spacing: TVLook.gap), count: 6),
                          alignment: .leading, spacing: 60) {
                    switch kind {
                    case .movies:
                        ForEach(sorted(store.library?.movies ?? [], by: \.title)) { movie in
                            NavigationLink(value: movie) {
                                PosterCard(picture: movie.picture, title: movie.title, subtitle: movie.year > 0 ? String(movie.year) : "")
                            }
                            .buttonStyle(.borderless)
                        }
                    case .shows:
                        ForEach(sorted(store.library?.shows ?? [], by: \.title)) { show in
                            NavigationLink(value: show) {
                                PosterCard(picture: show.picture, title: show.title, subtitle: seasonCount(show), symbol: "tv")
                            }
                            .buttonStyle(.borderless)
                        }
                    }
                }
                .padding(.horizontal, TVLook.margin)
                .padding(.vertical, 40)
            }
            .overlay {
                if store.library == nil {
                    if let failure = store.libraryFailure {
                        ContentUnavailableView("Couldn’t Load Your Library", systemImage: "exclamationmark.triangle", description: Text(failure))
                    } else {
                        ProgressView()
                    }
                } else if isEmpty {
                    ContentUnavailableView(kind == .movies ? "No Movies Yet" : "No Shows Yet", systemImage: kind == .movies ? "film" : "tv",
                                           description: Text("What you request in Prism on your iPhone or Mac shows here once it downloads."))
                }
            }
            .libraryDestinations()
        }
    }

    private var isEmpty: Bool { kind == .movies ? store.library?.movies?.isEmpty != false : store.library?.shows?.isEmpty != false }
}

/// By title as a person reads a shelf: "The Batman" under B.
func sorted<Item>(_ items: [Item], by title: KeyPath<Item, String>) -> [Item] {
    items.sorted { sortKey($0[keyPath: title]).localizedStandardCompare(sortKey($1[keyPath: title])) == .orderedAscending }
}

private func sortKey(_ title: String) -> String {
    for article in ["The ", "A ", "An "] where title.hasPrefix(article) { return String(title.dropFirst(article.count)) }
    return title
}

/// Search, with the system's own field and keyboard: the library's movies, shows and audiobooks by title, then
/// movies and shows to ask for and people, from Seerr, as Discover has them.
struct SearchScreen: View {
    @Environment(Store.self) private var store
    @State private var text = Preview.word("search")?.replacing("_", with: " ") ?? ""
    @State private var found: SearchResults?
    @State private var searched = ""
    @State private var failure: String?

    private var words: String { text.trimmingCharacters(in: .whitespaces) }

    private var movies: [Library.Movie] {
        words.isEmpty ? [] : sorted((store.library?.movies ?? []).filter { $0.title.localizedStandardContains(words) }, by: \.title)
    }

    private var shows: [Library.Show] {
        words.isEmpty ? [] : sorted((store.library?.shows ?? []).filter { $0.title.localizedStandardContains(words) }, by: \.title)
    }

    private var books: [BookLibrary.Book] {
        words.isEmpty ? [] : sorted((store.books?.books ?? []).filter { $0.audiobook != nil && $0.matches(words) }, by: \.title)
    }

    /// Seerr's titles the library doesn't have yet: those it has are in the rows above.
    private var toAsk: [SearchResults.Title] {
        guard searched == words else { return [] }
        return (found?.results ?? []).filter { !store.owns($0) }
    }

    private var people: [PersonSummary] { searched == words ? found?.people ?? [] : [] }

    private var isSearching: Bool { !words.isEmpty && searched != words && failure == nil }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 40) {
                    if !movies.isEmpty {
                        Shelf(title: "Movies") {
                            ForEach(movies) { movie in
                                NavigationLink(value: movie) {
                                    PosterCard(picture: movie.picture, title: movie.title, subtitle: movie.year > 0 ? String(movie.year) : "")
                                }
                                .buttonStyle(.borderless)
                            }
                        }
                    }
                    if !shows.isEmpty {
                        Shelf(title: "TV Shows") {
                            ForEach(shows) { show in
                                NavigationLink(value: show) {
                                    PosterCard(picture: show.picture, title: show.title, subtitle: seasonCount(show), symbol: "tv")
                                }
                                .buttonStyle(.borderless)
                            }
                        }
                    }
                    if !books.isEmpty {
                        Shelf(title: "Audiobooks") {
                            ForEach(books) { book in
                                NavigationLink(value: book) { AudiobookCard(book: book, note: book.author) }.buttonStyle(.borderless)
                            }
                        }
                    }
                    if found?.peopleFirst == true { peopleShelf }
                    TitleShelf(title: "Movies and Shows to Request", titles: toAsk)
                    if found?.peopleFirst != true { peopleShelf }
                }
                .padding(.bottom, 60)
            }
            .overlay {
                if isSearching, movies.isEmpty, shows.isEmpty, books.isEmpty {
                    ProgressView()
                } else if let failure, movies.isEmpty, shows.isEmpty, books.isEmpty {
                    ContentUnavailableView("Couldn’t Search", systemImage: "exclamationmark.triangle", description: Text(failure))
                } else if !words.isEmpty, !isSearching, movies.isEmpty, shows.isEmpty, books.isEmpty, toAsk.isEmpty, people.isEmpty {
                    ContentUnavailableView.search(text: text)
                }
            }
            .searchable(text: $text, prompt: "Movies, Shows, Audiobooks and People")
            .titleDestinations()
            .navigationDestination(for: BookLibrary.Book.self) { BookPage(book: $0).screenWide() }
            // Seerr is asked once the words stay put for a moment, as each letter is typed with the remote.
            .task(id: words) {
                failure = nil
                guard !words.isEmpty else { return (found, searched) = (nil, "") }
                try? await Task.sleep(for: .milliseconds(500))
                guard !Task.isCancelled else { return }
                let wanted = words
                do {
                    let reply: SearchResults = try await Helper.call("search", ["query": wanted])
                    if wanted == words { (found, searched) = (reply, wanted) }
                } catch where !(error is CancellationError) {
                    if wanted == words { failure = error.localizedDescription }
                } catch {}
            }
        }
        // Over the pages opened from here too: a poster held on a person's page asks for its movie as well.
        .overlay(alignment: .bottom) { QuickRequestNote() }
    }

    @ViewBuilder private var peopleShelf: some View {
        if !people.isEmpty {
            Shelf(title: "People") {
                ForEach(people, id: \.self) { person in
                    NavigationLink(value: person) { PersonCard(name: person.name, detail: person.knownFor, picture: person.picture) }
                        .buttonStyle(.borderless)
                }
            }
        }
    }
}
