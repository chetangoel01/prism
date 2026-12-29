import SwiftUI

/// Audiobooks: what the person is listening to first, then what was added lately and every audiobook, square covers
/// as Apple's Books has them. A book being listened to plays from where the person left it; any other opens its page.
struct BooksScreen: View {
    @Environment(Store.self) private var store
    @State private var path = NavigationPath()
    private let player = Player.shared

    private var audiobooks: [BookLibrary.Book] { (store.books?.books ?? []).filter { $0.audiobook != nil } }

    /// Started and not finished, or playing now; the one playing, then the last listened to, first.
    private var listening: [BookLibrary.Book] {
        audiobooks.filter { $0.audiobook?.resumeAt != nil || isLoaded($0) }.sorted { heard($0) > heard($1) }
    }

    private func isLoaded(_ book: BookLibrary.Book) -> Bool { book.audiobook != nil && book.audiobook?.item == player.book?.id }

    private func heard(_ book: BookLibrary.Book) -> Double { isLoaded(book) ? .infinity : book.audiobook?.heard ?? 0 }

    var body: some View {
        NavigationStack(path: $path) {
            ScrollView {
                VStack(alignment: .leading, spacing: 60) {
                    if !listening.isEmpty {
                        Shelf(title: "Continue Listening") {
                            ForEach(listening) { book in
                                Button { playBook(book) } label: { AudiobookCard(book: book, note: note(book)) }
                                    .buttonStyle(.borderless)
                                    .contextMenu {
                                        Button("Go to Book", systemImage: "book") { path.append(book) }
                                        Button("Start Over", systemImage: "arrow.counterclockwise") { playBook(book, fromStart: true) }
                                    }
                            }
                        }
                    }
                    let added = Array(audiobooks.sorted { $0.added > $1.added }.prefix(12))
                    if !added.isEmpty {
                        Shelf(title: "Recently Added") {
                            ForEach(added) { book in
                                NavigationLink(value: book) { AudiobookCard(book: book, note: book.author) }.buttonStyle(.borderless)
                            }
                        }
                    }
                    if !audiobooks.isEmpty {
                        VStack(alignment: .leading, spacing: 20) {
                            Text("All Audiobooks").font(.title3.bold()).padding(.horizontal, TVLook.margin)
                            LazyVGrid(columns: Array(repeating: GridItem(.fixed(TVLook.poster), spacing: TVLook.gap), count: 6),
                                      alignment: .leading, spacing: 60) {
                                ForEach(sorted(audiobooks, by: \.title)) { book in
                                    NavigationLink(value: book) { AudiobookCard(book: book, note: book.author) }.buttonStyle(.borderless)
                                }
                            }
                            .padding(.horizontal, TVLook.margin)
                            .padding(.vertical, 30)
                        }
                        .focusSection()
                    }
                }
                .padding(.vertical, 40)
            }
            // A scroll view on the TV is as wide as what it holds: with nothing in it, what says why would have no room.
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .overlay {
                if store.books == nil {
                    if let failure = store.booksFailure {
                        ContentUnavailableView("Couldn’t Load Your Audiobooks", systemImage: "exclamationmark.triangle", description: Text(failure))
                    } else {
                        ProgressView()
                    }
                } else if audiobooks.isEmpty {
                    ContentUnavailableView("No Audiobooks Yet", systemImage: "headphones",
                                           description: Text("Audiobooks you get in Prism on your iPhone or Mac show here."))
                }
            }
            .navigationDestination(for: BookLibrary.Book.self) { BookPage(book: $0).screenWide() }
            .task { await opened() }
        }
    }

    /// "Now Playing", "Paused", or the time left.
    private func note(_ book: BookLibrary.Book) -> String {
        if isLoaded(book) { return player.isPaused ? "Paused" : "Now Playing" }
        return book.audiobook?.left ?? book.author
    }

    /// tests/tv-screens.py: "open:book" opens the first book being listened to, else the first; "play:book" plays it.
    private func opened() async {
        guard Preview.isOn, path.isEmpty else { return }
        while store.books == nil, store.booksFailure == nil, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(200)) }
        guard let book = listening.first ?? audiobooks.first else { return }
        if Preview.word("open") == "book" { path.append(book) }
        if Preview.word("play") == "book" { playBook(book) }
    }
}

/// Plays a book's audiobook: the one loaded already shows Now Playing (at a chapter, from there), any other starts
/// where the person left it, from its start, or at `at`.
func playBook(_ book: BookLibrary.Book, fromStart: Bool = false, at: Double? = nil) {
    guard let audio = book.audiobook else { return }
    let player = Player.shared
    if player.book?.id == audio.item, player.playback != nil, !fromStart {
        if let at {
            player.seek(to: at)
            if player.isPaused { player.togglePlay() }
        }
        player.isShowingBook = true
        return
    }
    Task { await player.play(.book(audio.item, picture: book.picture), fromStart: fromStart, at: at) }
}

/// A square cover that lifts when focused, how far the person is along it, and a line under it.
struct AudiobookCard: View {
    let book: BookLibrary.Book
    let note: String

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            ZStack(alignment: .bottom) {
                Artwork(id: book.picture, title: book.title, symbol: "headphones", aspect: 1, radius: 12)
                if let audio = book.audiobook, let at = audio.resumeAt, audio.duration > 0 {
                    ZStack(alignment: .leading) {
                        Capsule().fill(.white.opacity(0.35))
                        Capsule().fill(.white).frame(width: max(TVLook.poster * 0.86 * min(at / audio.duration, 1), 8))
                    }
                    .frame(width: TVLook.poster * 0.86, height: 6)
                    .padding(.bottom, 14)
                    .shadow(radius: 4)
                }
            }
            .hoverEffect(.highlight)
            VStack(alignment: .leading, spacing: 2) {
                Text(book.title).font(.caption).lineLimit(1)
                if !note.isEmpty { Text(note).font(.caption2).foregroundStyle(.secondary).lineLimit(1) }
            }
        }
        .frame(width: TVLook.poster)
    }
}

/// The cover blurred to its colors, behind a book's page and Now Playing.
struct CoverGlow: View {
    let picture: String?

    var body: some View {
        ZStack {
            Color.black
            if let picture, let image = Pictures.shared[picture] {
                Image(uiImage: image).resizable().scaledToFill().blur(radius: 80, opaque: true).opacity(0.6)
            }
            LinearGradient(colors: [.black.opacity(0.2), .black.opacity(0.75)], startPoint: .top, endPoint: .bottom)
        }
        .ignoresSafeArea()
        .task(id: picture) { if let picture { await Pictures.shared.load(picture) } }
    }
}

/// One book: its cover, series, authors and narrators, how long it is and how far the person got, Listen or Resume and
/// Start Over, its description, its chapters (each plays from its start) and what Audiobookshelf knows of it.
struct BookPage: View {
    let book: BookLibrary.Book
    @Environment(Store.self) private var store
    @State private var abouts = BookAbouts.shared
    @FocusState private var isListenFocused: Bool
    private let player = Player.shared

    /// As the library has it now: where the person got to changes as they listen.
    private var current: BookLibrary.Book { store.books?.books.first { $0.id == book.id } ?? book }
    private var about: BookAbout? { abouts[book.id] }
    private var isLoaded: Bool { player.book?.id == book.audiobook?.item && player.playback != nil }

    var body: some View {
        let book = current, audio = book.audiobook
        ScrollView {
            VStack(alignment: .leading, spacing: 60) {
                HStack(alignment: .bottom, spacing: 60) {
                    Artwork(id: book.picture, title: book.title, symbol: "headphones", aspect: 1, radius: 16)
                        .frame(width: 440)
                        .shadow(color: .black.opacity(0.5), radius: 30, y: 16)
                    VStack(alignment: .leading, spacing: 16) {
                        if !book.about.isEmpty { Text(book.about).font(.callout.weight(.semibold)).foregroundStyle(.secondary) }
                        Text(book.title).font(.system(size: 64, weight: .bold)).lineLimit(2).minimumScaleFactor(0.6)
                        Text(facts([book.author.isEmpty ? "" : "By \(book.author)",
                                    (audio?.narrators ?? []).isEmpty ? "" : "Read by \((audio?.narrators ?? []).joined(separator: ", "))"]))
                            .font(.callout)
                        Text(facts([audio.map { runtime(Int(($0.duration / 60).rounded())) } ?? "", audio?.progress ?? ""]))
                            .font(.callout).foregroundStyle(.secondary)
                        if let about, !about.description.isEmpty {
                            Text(about.description).font(.callout).lineLimit(4).frame(maxWidth: 1100, alignment: .leading)
                        }
                        let playable = audio.map { Playable.book($0.item) }
                        HStack(spacing: 30) {
                            Button { playBook(book) } label: {
                                // While the server starts it, as the other Play buttons do.
                                if player.isWaiting(for: playable) {
                                    ProgressView()
                                } else {
                                    Label(isLoaded ? "Now Playing" : audio?.resumeAt == nil ? "Listen" : "Resume · \(audio?.left ?? "")",
                                          systemImage: isLoaded ? "waveform" : "play.fill")
                                }
                            }
                            .focused($isListenFocused)
                            if audio?.resumeAt != nil || isLoaded {
                                Button { playBook(book, fromStart: true) } label: { Label("Start Over", systemImage: "arrow.counterclockwise") }
                            }
                        }
                        .disabled(player.isBusy(besides: playable))
                        .padding(.top, 12)
                        .disabled(audio == nil)
                    }
                    .focusSection()
                }
                .padding(.horizontal, TVLook.margin)
                .padding(.top, 60)
                if let chapters = about?.chapters, chapters.count > 1 {
                    VStack(alignment: .leading, spacing: 20) {
                        Text("Chapters").font(.title3.bold())
                        ForEach(Array(chapters.enumerated()), id: \.offset) { index, chapter in
                            Button { playBook(book, at: chapter.start) } label: {
                                HStack(spacing: 30) {
                                    Text("\(index + 1)").foregroundStyle(.secondary).monospacedDigit().frame(width: 60, alignment: .leading)
                                    Text(chapter.title.isEmpty ? "Chapter \(index + 1)" : chapter.title).lineLimit(1)
                                    Spacer()
                                    Text(clock(chapter.end - chapter.start)).foregroundStyle(.secondary).monospacedDigit()
                                }
                            }
                        }
                    }
                    .frame(maxWidth: 1300, alignment: .leading)
                    .padding(.horizontal, TVLook.margin)
                    .focusSection()
                }
                if let about {
                    Information(rows: [
                        ("Genres", about.genres.joined(separator: ", ")),
                        ("Published", facts([about.publishedName, about.publisher])),
                        ("Language", about.languageName),
                        ("Narrated by", (audio?.narrators ?? []).joined(separator: ", ")),
                        ("Length", audio.map { runtime(Int(($0.duration / 60).rounded())) } ?? ""),
                    ])
                }
            }
            .padding(.bottom, 80)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        // The whole screen, edge to edge: the scroll view alone is only as wide as what it holds.
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background { CoverGlow(picture: book.picture) }
        .defaultFocus($isListenFocused, true)
        .ignoresSafeArea(edges: [.horizontal])
        .task { await abouts.load(book.id) }
    }
}

/// Each book's description and chapters, as last read, kept on this device so a page shows them at once. Read again
/// each time a page opens. As the iPhone's.
@Observable final class BookAbouts {
    static let shared = BookAbouts()
    private(set) var found: [String: BookAbout] = [:]
    @ObservationIgnored private var loading: [String: Task<Void, Never>] = [:]
    /// Read from this device once each.
    @ObservationIgnored private var kept: [String: BookAbout?] = [:]

    subscript(id: String) -> BookAbout? {
        if let about = found[id] { return about }
        if let about = kept[id] { return about }
        let about: BookAbout? = Remembered.value("bookAbout", ["id": id])
        kept[id] = about
        return about
    }

    /// Drops every book's: they were another server's.
    func forget() {
        loading.values.forEach { $0.cancel() }
        (found, loading, kept) = ([:], [:], [:])
    }

    func keep(_ about: BookAbout, for id: String) {
        if found[id] == nil { found[id] = about }
    }

    func load(_ id: String) async {
        let task = loading[id] ?? Task {
            if let about: BookAbout = try? await Helper.call("bookAbout", ["id": id], timeout: 60) { found[id] = about }
            loading[id] = nil
        }
        loading[id] = task
        await task.value
    }
}

/// The audiobook playing: its cover, the chapter, a timeline that left and right move along, the controls, and speed,
/// the sleep timer and the chapters under them. Menu leaves it while the book goes on.
struct NowPlayingScreen: View {
    private let player = Player.shared
    @State private var isShowingChapters = false
    @FocusState private var isPlayFocused: Bool

    private var cover: String? { player.book?.picture ?? player.playback?.picture }
    private var chapters: [Playback.Chapter] { player.playback?.chapters ?? [] }

    var body: some View {
        let playback = player.playback
        HStack(spacing: 100) {
            Artwork(id: cover, title: playback?.title ?? "", symbol: "headphones", aspect: 1, radius: 18)
                .frame(width: 620)
                .shadow(color: .black.opacity(0.5), radius: 40, y: 20)
                .scaleEffect(player.isPaused ? 0.92 : 1)
                .animation(.spring(duration: 0.45, bounce: 0.2), value: player.isPaused)
            VStack(alignment: .leading, spacing: 18) {
                if let chapter = player.chapter, chapters.count > 1 {
                    Text("Chapter \(chapter + 1) of \(chapters.count)").font(.callout.weight(.semibold)).foregroundStyle(.secondary)
                }
                Text(playback?.title ?? " ").font(.system(size: 56, weight: .bold)).lineLimit(2).minimumScaleFactor(0.6)
                Text(playback?.subtitle ?? " ").font(.title3).foregroundStyle(.secondary).lineLimit(1)
                if let failure = player.failure { Text(failure).font(.callout).foregroundStyle(.orange) }
                BookTimeline().padding(.top, 30)
                transport.padding(.top, 20)
                extras.padding(.top, 10)
            }
            .frame(maxWidth: 900, alignment: .leading)
        }
        .padding(.horizontal, 120)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background { CoverGlow(picture: cover) }
        .defaultFocus($isPlayFocused, true)
        .onPlayPauseCommand { player.togglePlay() }
        .sheet(isPresented: $isShowingChapters) { ChapterList() }
    }

    private var transport: some View {
        HStack(spacing: 30) {
            round("backward.end.fill", "Previous Chapter") { previousChapter() }.disabled(chapters.count < 2)
            round("gobackward.\(player.skipBack)", "Back \(player.skipBack) Seconds") { player.skip(by: -Double(player.skipBack)) }
            Button { player.togglePlay() } label: {
                Image(systemName: player.isPaused ? "play.fill" : "pause.fill").font(.system(size: 50))
                    .contentTransition(.symbolEffect(.replace)).frame(width: 130, height: 130)
            }
            .buttonBorderShape(.circle)
            .focused($isPlayFocused)
            .accessibilityLabel(player.isPaused ? "Play" : "Pause")
            round("goforward.\(player.skipForward)", "Forward \(player.skipForward) Seconds") { player.skip(by: Double(player.skipForward)) }
            round("forward.end.fill", "Next Chapter") { nextChapter() }.disabled(chapters.count < 2)
        }
        .disabled(player.playback == nil)
    }

    private func round(_ symbol: String, _ name: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: symbol).font(.system(size: 34)).frame(width: 96, height: 96) }
            .buttonBorderShape(.circle)
            .accessibilityLabel(name)
    }

    private var extras: some View {
        HStack(spacing: 30) {
            Menu {
                Picker("Speed", selection: Binding(get: { player.speed }, set: { player.setSpeed($0) })) {
                    ForEach(Preferences.speeds.map { Float($0) }, id: \.self) { Text(speedName($0)).tag($0) }
                }
            } label: {
                Text(speedName(player.speed)).monospacedDigit()
            }
            .accessibilityLabel("Speed")
            Menu {
                Picker("Sleep Timer", selection: Binding(get: { player.sleep }, set: { player.setSleep($0) })) {
                    Text("Off").tag(Player.Sleep?.none)
                    ForEach([5, 10, 15, 30, 45, 60], id: \.self) { Text("\($0) Minutes").tag(Player.Sleep?.some(.minutes($0))) }
                    if chapters.count > 1 { Text("End of Chapter").tag(Player.Sleep?.some(.chapterEnd)) }
                }
            } label: {
                Label(sleepName, systemImage: player.sleep == nil ? "moon.zzz" : "moon.zzz.fill")
            }
            Button { isShowingChapters = true } label: { Label("Chapters", systemImage: "list.bullet") }
                .disabled(chapters.count < 2)
        }
        .font(.callout)
    }

    private var sleepName: String {
        switch player.sleep {
        case nil: "Sleep Timer"
        case .chapterEnd: "End of Chapter"
        case .minutes: player.sleepMinutesLeft.map { "\($0) min" } ?? "Sleep Timer"
        }
    }

    private func speedName(_ speed: Float) -> String { speed.formatted(.number.precision(.fractionLength(0...2))) + "×" }

    /// To the start of the chapter playing, or the one before within its first seconds, as Books does.
    private func previousChapter() {
        guard let index = player.chapter, chapters.indices.contains(index) else { return }
        let start = chapters[index].start
        player.seek(to: player.position - start < 3 && index > 0 ? chapters[index - 1].start : start)
    }

    private func nextChapter() {
        guard let index = player.chapter, chapters.indices.contains(index + 1) else { return }
        player.seek(to: chapters[index + 1].start)
    }
}

/// Where the person is in the book: the time gone, the chapter and the time left. Focused, it grows a knob, and left
/// and right go back and on by the person's skips.
private struct BookTimeline: View {
    private let player = Player.shared
    @FocusState private var isFocused: Bool

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.5)) { _ in
            let length = max(player.length, 1), at = min(max(player.position, 0), length)
            VStack(spacing: 14) {
                GeometryReader { geometry in
                    let part = CGFloat(at / length)
                    ZStack(alignment: .leading) {
                        Capsule().fill(.white.opacity(0.3)).frame(height: isFocused ? 12 : 8)
                        Capsule().fill(.white.opacity(isFocused ? 1 : 0.85)).frame(width: max(geometry.size.width * part, 8), height: isFocused ? 12 : 8)
                        if isFocused {
                            Circle().fill(.white).frame(width: 30, height: 30).offset(x: geometry.size.width * part - 15)
                                .shadow(color: .black.opacity(0.4), radius: 6)
                        }
                    }
                    .frame(maxHeight: .infinity)
                }
                .frame(height: 30)
                HStack {
                    Text(clock(at)).frame(minWidth: 120, alignment: .leading)
                    Spacer()
                    Text(chapterTitle(at)).lineLimit(1)
                    Spacer()
                    Text("-" + clock(length - at)).frame(minWidth: 120, alignment: .trailing)
                }
                .font(.caption.weight(.medium))
                .monospacedDigit()
                .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 10)
        .focusable()
        .focused($isFocused)
        .onMoveCommand { direction in
            switch direction {
            case .left: player.skip(by: -Double(player.skipBack))
            case .right: player.skip(by: Double(player.skipForward))
            default: break
            }
        }
        .animation(.easeOut(duration: 0.15), value: isFocused)
        .accessibilityElement()
        .accessibilityLabel("Position")
        .accessibilityValue(clock(player.position) + " of " + clock(player.length))
    }

    private func chapterTitle(_ at: Double) -> String {
        guard let chapters = player.playback?.chapters, let index = chapters.lastIndex(where: { $0.start <= at + 0.5 }) else { return "" }
        return chapters[index].title
    }
}

/// The book's chapters, the one playing marked; one plays from its start.
private struct ChapterList: View {
    private let player = Player.shared
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let chapters = player.playback?.chapters ?? []
        NavigationStack {
            List {
                ForEach(Array(chapters.enumerated()), id: \.offset) { index, chapter in
                    Button {
                        player.seek(to: chapter.start)
                        dismiss()
                    } label: {
                        HStack(spacing: 30) {
                            Text("\(index + 1)").foregroundStyle(.secondary).monospacedDigit().frame(width: 60, alignment: .leading)
                            Text(chapter.title.isEmpty ? "Chapter \(index + 1)" : chapter.title).lineLimit(1)
                            Spacer()
                            if index == player.chapter { Image(systemName: "speaker.wave.2.fill").foregroundStyle(.secondary) }
                            let end = chapters.indices.contains(index + 1) ? chapters[index + 1].start : player.length
                            Text(clock(end - chapter.start)).foregroundStyle(.secondary).monospacedDigit()
                        }
                    }
                }
            }
            .navigationTitle("Chapters")
        }
    }
}

/// "1:02:03", or "4:05" under an hour.
func clock(_ seconds: Double) -> String {
    let whole = Int(max(seconds.isFinite ? seconds : 0, 0).rounded(.down))
    let (hours, minutes, rest) = (whole / 3600, whole / 60 % 60, whole % 60)
    return hours > 0 ? String(format: "%d:%02d:%02d", hours, minutes, rest) : String(format: "%d:%02d", minutes, rest)
}
