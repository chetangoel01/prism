import SwiftUI

/// The iPad's search tab, as the Mac's search on Home: the movies, shows and books in the library whose title has every
/// word typed, as the person types; then, once they press Search, what Discover finds that the library doesn't have and
/// the people it finds, each opening its page on the tab's stack. It is Discover's search too, which has none of its
/// own.
struct PadSearch: View {
    @Environment(Store.self) private var store
    @State private var query = Preview.word("search") ?? ""
    @State private var found: SearchResults?
    /// The words being looked for in Discover. Another search, or other words typed, drops this one.
    @State private var finding: String?
    @State private var failure: String?
    @State private var path = NavigationPath()

    var body: some View {
        let owned = store.owned(matching: query)
        let more = (found?.results ?? []).without(owned)
        let people = found?.people ?? [], peopleFirst = found?.peopleFirst == true
        NavigationStack(path: $path) {
            ScrollView {
                VStack(alignment: .leading, spacing: PadLook.section) {
                    if let failure {
                        Outcome(failure)
                            .padding(.horizontal, PadLook.page)
                    }
                    // First when what was typed looks like someone's name.
                    if peopleFirst, !people.isEmpty { peopleShelf(people) }
                    if !owned.isEmpty {
                        VStack(alignment: .leading, spacing: 16) {
                            SectionTitle("In Your Library")
                            PadPosterGrid { ForEach(owned) { OwnedPoster(item: $0) } }
                        }
                    }
                    if !more.isEmpty {
                        VStack(alignment: .leading, spacing: 16) {
                            SectionTitle("From Discover")
                            PadPosterGrid { ForEach(more, id: \.self) { DiscoverTile(title: $0) } }
                        }
                    }
                    if !peopleFirst, !people.isEmpty { peopleShelf(people) }
                    if finding != nil, !owned.isEmpty {
                        ProgressView().frame(maxWidth: .infinity)
                    } else if found == nil, !owned.isEmpty {
                        Text("Press Search to look in Discover too.").font(.footnote).foregroundStyle(.secondary)
                            .padding(.horizontal, PadLook.page)
                    }
                }
                .padding(.vertical, 16)
                .fillsPage()
            }
            .overlay {
                if !query.isEmpty, owned.isEmpty, more.isEmpty, people.isEmpty {
                    if finding != nil {
                        ProgressView().controlSize(.large)
                    } else if found != nil {
                        ContentUnavailableView.search(text: query)
                    } else if failure == nil, store.library == nil, store.libraryFailure == nil {
                        ProgressView().controlSize(.large)     // Not read yet, so nobody knows.
                    } else if failure == nil {
                        ContentUnavailableView("Not in Your Library", systemImage: "magnifyingglass",
                                               description: Text("Press Search to look for “\(query)” in Discover."))
                    }
                }
            }
            .overlay(alignment: .bottom) { QuickRequestBar() }
            // No name over the field, which with the tab chosen says it: the system's stands further left than the results.
            .searchable(text: $query, placement: .shelf, prompt: "Movies, Shows and Books")
            .onSubmit(of: .search) { Task { await find() } }
            .onChange(of: query) { (found, finding, failure) = (nil, nil, nil) }
            .task {
                guard !query.isEmpty else { return }
                await find()
                // tests/phone-screens.py: "open:N" opens Discover's Nth result, "person:N" the Nth person's page.
                if let n = Preview.number("open"), let titles = found?.results, titles.indices.contains(n - 1) {
                    path.append(titles[n - 1])
                }
                if let n = Preview.number("person"), let people = found?.people, people.indices.contains(n - 1) {
                    path.append(people[n - 1])
                }
            }
            .serverItem()
            .libraryDestinations()
            .navigationDestination(for: PersonSummary.self) { PadPerson(person: $0).serverItem() }
        }
        .opensTitles(on: $path)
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

    private func find() async {
        let wanted = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !wanted.isEmpty else { return }
        (finding, failure) = (wanted, nil)
        do {
            let results: SearchResults = try await Helper.call("search", ["query": wanted])
            if finding == wanted { (found, finding) = (results, nil) }
        } catch {
            if finding == wanted { (failure, finding) = (error.localizedDescription, nil) }
        }
    }
}
