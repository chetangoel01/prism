import SwiftUI

/// How books read and listen on every device: the reader's page, typeface, size and page turns, as its Aa menu sets
/// them, and an audiobook's speed and skips; and, on a server with a KOReader sync login, that login, the places it
/// keeps and Keep Audiobooks in Step.
struct BookSettings: View {
    @State private var sync: BookSyncState?
    @State private var syncFailure: String?

    var body: some View {
        let prefs = Preferences.shared.values
        ScrollViewReader { proxy in
            List {
                Section {
                    Picker("Theme", selection: Preferences.binding(\.readerTheme)) {
                        ForEach(Reader.Theme.allCases) { Text($0.name).tag($0.rawValue) }
                    }
                    NavigationLink(value: SettingsPage.typeface) { LabeledContent("Typeface", value: prefs.readerTypeface) }
                    // The same steps as the reader's Aa menu.
                    LabeledContent("Text Size") {
                        HStack(spacing: 12) {
                            Text(prefs.readerZoom, format: .percent.precision(.fractionLength(0))).monospacedDigit()
                            Stepper("Text Size", value: Binding(get: { prefs.readerZoom }, set: { zoom in
                                Preferences.shared.change { $0.readerZoom = (zoom * 10).rounded() / 10 }
                            }), in: Reader.smallest...Reader.largest, step: 0.1).labelsHidden()
                        }
                    }
                    // As the reader's Themes & Settings lists them.
                    Picker("Page Turning", selection: Preferences.pageTurning) {
                        Text("Slide").tag("slide")
                        Text("None").tag("none")
                        Text("Scroll").tag("scroll")
                    }
                } header: {
                    AllDevicesHeader("Reading")
                }
                Section {
                    Picker("Speed", selection: Preferences.binding(\.bookSpeed)) {
                        ForEach(Preferences.speeds, id: \.self) { Text($0.formatted(.number.precision(.fractionLength(0...2))) + "×").tag($0) }
                    }
                    skip("Skip Back", Preferences.binding(\.skipBack))
                    skip("Skip Forward", Preferences.binding(\.skipForward))
                } header: {
                    AllDevicesHeader("Listening")
                } footer: {
                    Text("The reader’s Aa menu and the player’s speed button change these too.")
                }
                Section {
                    LabeledContent("Token", value: ServerParts.shared.has("hardcover") ? "Added" : "None")
                    AddHardcoverToken(title: ServerParts.shared.has("hardcover") ? "Replace Token…" : "Add Token…")
                } header: {
                    Text("Hardcover")
                } footer: {
                    Text("Ratings, reviews, and Discover’s trending books, top lists and genres. Kept on \(Helper.serverName).")
                }
                if ServerParts.shared.has("koreaderSync") {
                    Section {
                        if let sync {
                            SyncAccount(sync: sync)
                            if let newest = sync.books.first {
                                LabeledContent("Last Synced", value: "\(newest.from), \(newest.ago)")
                            }
                            if sync.books.isEmpty {
                                LabeledContent("Books With a Place", value: "None")
                            } else {
                                NavigationLink(value: SettingsPage.bookPlaces) {
                                    LabeledContent("Books With a Place", value: "\(sync.books.count)")
                                }
                            }
                        } else {
                            NotLoaded("KOReader sync", because: syncFailure) { await loadSync() }
                        }
                        Toggle(isOn: Preferences.binding(\.keepInStep)) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Keep Audiobooks in Step")
                                Text("Listening moves your reading place, and reading moves the audiobook’s, for books with Read Along.")
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .tint(.green)
                    } header: {
                        AllDevicesHeader("KOReader Sync")
                    } footer: {
                        Text("A book opens where you last stopped, here or on any device that syncs with KOReader.")
                    }
                    .id("koreader")
                }
            }
            .task {
                // "scroll:koreader" shows KOReader Sync, for tests/phone-screens.py.
                guard Preview.word("scroll") == "koreader" else { return }
                try? await Task.sleep(for: .seconds(2))
                proxy.scrollTo("koreader", anchor: .top)
            }
        }
        .navigationTitle("Books")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: ServerParts.shared.has("koreaderSync") && Reach.shared.isOnline) { await loadSync() }
    }

    private func loadSync() async {
        guard ServerParts.shared.has("koreaderSync") else { return }
        syncFailure = nil
        do { sync = try await BookSyncState.read() } catch { if !Task.isCancelled { syncFailure = error.localizedDescription } }
    }

    private func skip(_ title: String, _ selection: Binding<Int>) -> some View {
        Picker(title, selection: selection) {
            ForEach(Preferences.skips, id: \.self) { Text("\($0) Seconds").tag($0) }
        }
    }
}

/// KOReader sync as the server last read it (`bookSyncState`, read again there every ten minutes): the login, whether
/// the server answered (nil: not read yet), and the library's books with a place on it, newest first. As the Mac's.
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

    /// The device as the player names it to the helper, so a place of its own reads as This iPhone.
    @MainActor static func read() async throws -> BookSyncState { try await Helper.call("bookSyncState", ["device": Helper.deviceName]) }
}

/// The sync login: its user, and its server with a green dot while it answers, or what is wrong.
private struct SyncAccount: View {
    let sync: BookSyncState

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "arrow.triangle.2.circlepath")
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 44, height: 44)
                .background(Color(white: 0.15).gradient, in: .rect(cornerRadius: 10, style: .continuous))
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
                .font(.subheadline)
                .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }

    private func dot(_ color: Color) -> some View {
        Circle().fill(color).frame(width: 8, height: 8)
    }
}

/// The library's books with a place on the KOReader server, newest first: how far, where and when.
struct BookPlaces: View {
    @State private var sync: BookSyncState?
    @State private var failure: String?

    var body: some View {
        List {
            if sync == nil { NotLoaded("your places", because: failure) { await load() } }
            ForEach(sync?.books ?? []) { book in
                VStack(alignment: .leading, spacing: 2) {
                    Text(book.title)
                    Text(book.detail).font(.subheadline).foregroundStyle(.secondary)
                }
            }
        }
        .navigationTitle("Books With a Place")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: Reach.shared.isOnline) { await load() }
    }

    private func load() async {
        failure = nil
        do { sync = try await BookSyncState.read() } catch { if !Task.isCancelled { failure = error.localizedDescription } }
    }
}

/// A page's colours with "Aa" on them, its name under, ringed when chosen. Automatic is half each, as the reader's.
/// The reader's Themes & Settings shows them.
struct ThemeTile: View {
    let theme: Reader.Theme
    let isChosen: Bool

    var body: some View {
        VStack(spacing: 6) {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(fill)
                .overlay { RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(.separator) }
                .overlay {
                    Text("Aa").font(.custom("Georgia", size: 28)).foregroundStyle(ink)
                        .blendMode(theme == .automatic ? .difference : .normal)
                }
                .aspectRatio(0.8, contentMode: .fit)
                .padding(3)
                .overlay {
                    RoundedRectangle(cornerRadius: 15, style: .continuous).strokeBorder(isChosen ? Color.accentColor : .clear, lineWidth: 3)
                }
            Text(theme.name)
                .font(.footnote.weight(isChosen ? .semibold : .regular))
                .foregroundStyle(isChosen ? Color.accentColor : .secondary)
        }
        .frame(maxWidth: .infinity)
        .contentShape(.rect)
    }

    private var fill: AnyShapeStyle {
        switch theme {
        case .automatic: AnyShapeStyle(LinearGradient(stops: [.init(color: Swatch.white, location: 0.5), .init(color: Swatch.night, location: 0.5)],
                                                      startPoint: .topTrailing, endPoint: .bottomLeading))
        case .white: AnyShapeStyle(Swatch.white)
        case .sepia: AnyShapeStyle(Swatch.sepia)
        case .night: AnyShapeStyle(Swatch.night)
        }
    }

    private var ink: Color {
        switch theme {
        case .automatic: .white
        case .white: .black
        case .sepia: Swatch.sepiaText
        case .night: Color(white: 0.85)
        }
    }
}

/// The reader's typefaces, each in its own face; the book's own first.
struct TypefaceList: View {
    var body: some View {
        let chosen = Preferences.shared.values.readerTypeface
        List {
            ForEach(Reader.typefaces) { typeface in
                Button { Preferences.shared.change { $0.readerTypeface = typeface.name } } label: {
                    HStack {
                        Text(typeface.name).font(typeface.css.isEmpty ? .body : .custom(typeface.css.face, size: 17))
                        Spacer()
                        Image(systemName: "checkmark").foregroundStyle(.tint).fontWeight(.semibold).opacity(chosen == typeface.name ? 1 : 0)
                    }
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(chosen == typeface.name ? .isSelected : [])
            }
        }
        .navigationTitle("Typeface")
        .navigationBarTitleDisplayMode(.inline)
    }
}
