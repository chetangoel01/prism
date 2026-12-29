import SwiftUI

// Settings' Playback, Books and Discover tabs: kept on the server, so the iPhone, the iPad and the Macs use the same
// (Preferences), and marked All devices. As the phone's Settings pages.

/// A section's title with "All devices" beside it.
struct AllDevicesHeader: View {
    let title: String
    init(_ title: String) { self.title = title }

    var body: some View {
        HStack(spacing: 8) {
            Text(title)
            Text("All devices")
                .font(.caption.weight(.medium))
                .foregroundStyle(Color.secondary)
                .padding(.horizontal, 8)
                .padding(.vertical, 2)
                .background(.fill.tertiary, in: .capsule)
        }
    }
}

extension Preferences {
    /// One of them as a control's value: a change goes to every device.
    static func binding<Value>(_ key: WritableKeyPath<Values, Value>) -> Binding<Value> {
        Binding { shared.values[keyPath: key] } set: { value in shared.change { $0[keyPath: key] = value } }
    }

    /// Page Turning, as the reader lists it: "slide", "none", or "scroll" for Scrolling View.
    static var pageTurning: Binding<String> {
        Binding { shared.values.readerScrolls ? "scroll" : shared.values.readerPageTurn } set: { choice in
            shared.change {
                $0.readerScrolls = choice == "scroll"
                if choice != "scroll" { $0.readerPageTurn = choice }
            }
        }
    }
}

/// How movies and shows play: the audio and subtitles, Up Next and intros, and the shows' remembered picks; and the
/// quality this Mac streams at, its own.
struct PlaybackSettings: View {
    @State private var isForgetting = false
    private var player: Player { .shared }

    var body: some View {
        let prefs = Preferences.shared.values
        Form {
            Section {
                Picker("Language", selection: Preferences.binding(\.audioLanguage)) {
                    Text("Original").tag("original")
                    Divider()
                    languages
                }
            } header: {
                AllDevicesHeader("Audio")
            } footer: {
                note(prefs.audioLanguage == "original" ? "The language the movie or show was made in, when the file has it."
                     : "When the file has it. Otherwise, the language it was made in.")
            }
            Section {
                Picker("Show", selection: Preferences.binding(\.subtitles)) {
                    Text("Automatic").tag("automatic")
                    Text("Always").tag("always")
                    Text("Off").tag("off")
                }
                if prefs.subtitles != "off" {
                    Picker("Language", selection: Preferences.binding(\.subtitleLanguage)) { languages }
                }
            } header: {
                AllDevicesHeader("Subtitles")
            } footer: {
                if prefs.subtitles == "automatic" {
                    note("Automatic: on when the audio isn’t \(Preferences.languageName(prefs.subtitleLanguage)). Otherwise, only for lines in other languages.")
                }
            }
            Section {
                Toggle("Play next episode", isOn: Preferences.binding(\.playNextEpisode))
                Toggle("Skip intros and recaps", isOn: Preferences.binding(\.skipIntros))
                LabeledContent("Remembered picks") {
                    if prefs.tracks.isEmpty {
                        Text("None")
                    } else {
                        Button(prefs.tracks.count == 1 ? "Forget 1 Show…" : "Forget \(prefs.tracks.count) Shows…") { isForgetting = true }
                    }
                }
            } header: {
                AllDevicesHeader("TV Shows")
            }
            Section("Streaming on This Mac") {
                Picker("Quality", selection: Binding { player.quality } set: { quality in Task { await player.choose(quality) } }) {
                    ForEach(Player.Quality.allCases) { Text($0.name).tag($0) }
                }
            }
        }
        .settingsPage()
        .confirmationDialog("Forget the audio and subtitles picked in \(prefs.tracks.count == 1 ? "1 show" : "\(prefs.tracks.count) shows")?",
                            isPresented: $isForgetting) {
            Button("Forget", role: .destructive) { Preferences.shared.forget(Array(prefs.tracks.keys)) }
        } message: {
            Text("Each show plays with these settings again, on every device.")
        }
    }

    private var languages: some View {
        ForEach(Preferences.languages, id: \.self) { Text(Preferences.languageName($0)).tag($0) }
    }
}

/// How books read and listen: the reader's page, typeface, size and page turns, as its Aa menu sets them, and an
/// audiobook's speed and skips; and, on a server with a KOReader sync login, that login, the places it keeps and Keep
/// audiobooks in step.
struct BookSettings: View {
    @State private var sync: BookSyncState?
    @State private var syncFailure: String?
    @State private var isListing = false

    var body: some View {
        let prefs = Preferences.shared.values
        Form {
            Section {
                Picker("Theme", selection: Preferences.binding(\.readerTheme)) {
                    ForEach(Reader.Theme.allCases) { Text($0.name).tag($0.rawValue) }
                }
                Picker("Typeface", selection: Preferences.binding(\.readerTypeface)) {
                    ForEach(Reader.typefaces) { Text($0.name).tag($0.name) }
                }
                // The same steps as the reader's Aa menu.
                LabeledContent("Text size") {
                    HStack(spacing: 6) {
                        Text(prefs.readerZoom, format: .percent.precision(.fractionLength(0))).monospacedDigit()
                        Stepper("Text size", value: Binding { prefs.readerZoom } set: { zoom in
                            Preferences.shared.change { $0.readerZoom = (zoom * 10).rounded() / 10 }
                        }, in: Reader.smallest...Reader.largest, step: 0.1).labelsHidden()
                    }
                }
                // As Apple's Books names it: pages slide under the fingers, turn at once, or one long scroll per chapter.
                Picker("Page turning", selection: Preferences.pageTurning) {
                    Text("Slide").tag("slide")
                    Text("None").tag("none")
                    Text("Scroll").tag("scroll")
                }
                .pickerStyle(.segmented)
            } header: {
                AllDevicesHeader("Reading")
            }
            Section {
                Picker("Speed", selection: Preferences.binding(\.bookSpeed)) {
                    ForEach(Preferences.speeds, id: \.self) { Text($0.formatted(.number.precision(.fractionLength(0...2))) + "×").tag($0) }
                }
                skip("Skip back", Preferences.binding(\.skipBack))
                skip("Skip forward", Preferences.binding(\.skipForward))
            } header: {
                AllDevicesHeader("Listening")
            } footer: {
                note("The reader’s Aa menu and the player’s speed button change these too.")
            }
            hardcover
            if ServerParts.shared.has("koreaderSync") {
                Section {
                    if let sync {
                        SyncAccount(sync: sync)
                        if let newest = sync.books.first {
                            LabeledContent("Last synced", value: "\(newest.from), \(newest.ago)")
                        }
                        LabeledContent("Books with a place") {
                            if sync.books.isEmpty {
                                Text("None")
                            } else {
                                Button(sync.books.count == 1 ? "Show 1 Book…" : "Show \(sync.books.count) Books…") { isListing = true }
                            }
                        }
                    } else {
                        NotLoaded("KOReader sync", because: syncFailure) { await loadSync() }
                    }
                    Toggle(isOn: Preferences.binding(\.keepInStep)) {
                        Text("Keep audiobooks in step")
                        Text("Listening moves your reading place, and reading moves the audiobook’s, for books with Read Along.")
                    }
                } header: {
                    AllDevicesHeader("KOReader Sync")
                } footer: {
                    note("A book opens where you last stopped, here or on any device that syncs with KOReader.")
                }
            }
        }
        .settingsPage()
        .task(id: ServerParts.shared.has("koreaderSync") && Reach.shared.isOnline) { await loadSync() }
        .sheet(isPresented: $isListing) { BookPlaces(books: sync?.books ?? []) }
    }

    /// The server's Hardcover token: whether it has one, and Add or Replace, for one Hardcover stopped taking.
    private var hardcover: some View {
        let has = ServerParts.shared.has("hardcover")
        return Section {
            LabeledContent("Token") {
                HStack(spacing: 10) {
                    Text(has ? "Added" : "None").foregroundStyle(.secondary)
                    AddHardcoverToken(title: has ? "Replace…" : "Add…")
                }
            }
        } header: {
            Text("Hardcover")
        } footer: {
            note("Ratings, reviews, and Discover’s trending books, top lists and genres. Kept on \(Helper.serverName).")
        }
    }

    private func loadSync() async {
        guard ServerParts.shared.has("koreaderSync") else { return }
        syncFailure = nil
        do { sync = try await BookSyncState.read() } catch { if !Task.isCancelled { syncFailure = error.localizedDescription } }
    }

    private func skip(_ title: String, _ selection: Binding<Int>) -> some View {
        Picker(title, selection: selection) {
            ForEach(Preferences.skips, id: \.self) { Text("\($0) seconds").tag($0) }
        }
    }
}

/// KOReader sync as the server last read it (`bookSyncState`, read again there every ten minutes): the login, whether
/// the server answered (nil: not read yet), and the library's books with a place on it, newest first. As the phone's.
nonisolated struct BookSyncState: Decodable {
    struct Book: Decodable, Identifiable {
        let id: String
        let title: String
        let percentage: Double
        /// "" for this device's own place.
        let device: String
        let mine: Bool
        let at: Double

        var from: String { mine ? "This \(Helper.device)" : device }
        var ago: String { Date(timeIntervalSince1970: at).formatted(.relative(presentation: .numeric, unitsStyle: .abbreviated)) }
        var detail: String { "Read to \(percentage.formatted(.percent.precision(.fractionLength(0)))) · \(from), \(ago)" }
    }

    let user: String
    let host: String
    /// "ok", "refused" (the login) or "unreachable".
    let state: String?
    let books: [Book]

    /// The device as the player names it to the helper, so a place of its own reads as This Mac.
    @MainActor static func read() async throws -> BookSyncState { try await Helper.call("bookSyncState", ["device": Player.device]) }
}

/// The sync login: its user, and its server with a green dot while it answers, or what is wrong.
private struct SyncAccount: View {
    let sync: BookSyncState

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "arrow.triangle.2.circlepath")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 32, height: 32)
                .background(Color(white: 0.15).gradient, in: .rect(cornerRadius: 8, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text(sync.user).font(.headline)
                HStack(spacing: 6) {
                    switch sync.state {
                    case "ok": dot(.green)
                    case "refused": dot(.red)
                    case "unreachable": dot(.orange)
                    default: EmptyView()
                    }
                    switch sync.state {
                    case "refused": Text("\(sync.host) refused the login")
                    case "unreachable": Text("\(sync.host) isn’t answering")
                    default: Text(sync.host)
                    }
                }
                .foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func dot(_ color: Color) -> some View {
        Circle().fill(color).frame(width: 7, height: 7)
    }
}

/// The library's books with a place on the KOReader server, newest first: how far, where and when.
private struct BookPlaces: View {
    let books: [BookSyncState.Book]
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Books with a Place").font(.headline).padding([.horizontal, .top], 20).padding(.bottom, 10)
            List(books) { book in
                VStack(alignment: .leading, spacing: 2) {
                    Text(book.title)
                    Text(book.detail).font(.callout).foregroundStyle(.secondary)
                }
                .padding(.vertical, 2)
            }
            .frame(height: 280)
            HStack {
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
            .padding(20)
        }
        .frame(width: 420)
    }
}

/// What Discover shows: the streaming services the person has, and whether what is on them is left out; the sites'
/// ratings; and the seasons a show's request starts with.
struct DiscoverSettings: View {
    @State private var services: [StreamingService] = []
    @State private var failure: String?

    var body: some View {
        let prefs = Preferences.shared.values
        Form {
            Section {
                if services.isEmpty { NotLoaded("the services", because: failure) { await loadServices() } }
                ForEach(services) { service in
                    Toggle(isOn: Binding { prefs.services.contains(service.id) } set: { _ in toggle(service) }) {
                        Label { Text(service.name) } icon: { ServiceLogo(service: service, size: 24) }
                    }
                }
                Toggle("Hide what’s on them", isOn: Preferences.binding(\.hideOnServices))
                    .disabled(prefs.services.isEmpty)
            } header: {
                AllDevicesHeader("Your Streaming Services")
            } footer: {
                note("Titles on your services say so, and Discover can leave them out.")
            }
            Section {
                rating("IMDb", "imdb")
                rating("Rotten Tomatoes", "rottenTomatoes")
                rating("Letterboxd", "letterboxd")
                rating("Hardcover", "hardcover")
            } header: {
                AllDevicesHeader("Ratings")
            }
            Section {
                Picker("A show’s seasons", selection: Preferences.binding(\.showSeasons)) {
                    Text("All").tag("all")
                    Text("Latest").tag("latest")
                    Text("First").tag("first")
                }
            } header: {
                AllDevicesHeader("Requests")
            } footer: {
                note("What a show’s request starts with ticked.")
            }
        }
        .settingsPage()
        .task(id: Reach.shared.isOnline) { if services.isEmpty { await loadServices() } }
    }

    private func rating(_ name: String, _ site: String) -> some View {
        Toggle(name, isOn: Binding { Preferences.shared.values.ratings[site] ?? true } set: { on in
            Preferences.shared.change { $0.ratings[site] = on }
        })
    }

    private func toggle(_ service: StreamingService) {
        Preferences.shared.change { values in
            if let index = values.services.firstIndex(of: service.id) { values.services.remove(at: index) } else { values.services.append(service.id) }
        }
    }

    private func loadServices() async {
        failure = nil
        do { services = try await StreamingService.all() } catch { if !Task.isCancelled { failure = error.localizedDescription } }
    }
}

/// A section's footnote, as macOS sets them under a grouped form's section.
private func note(_ text: String) -> some View {
    Text(text).font(.callout).foregroundStyle(.secondary)
}
