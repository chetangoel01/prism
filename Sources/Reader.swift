import SwiftUI
import WebKit

/// The helper's `ebook` reply: a book's files, unless this Mac has them already, its reading order and its contents.
/// A downloaded ebook keeps it without the files, beside them, as contents.json.
nonisolated struct BookText: Codable {
    struct File: Codable {
        let path: String
        let data: Data
    }
    struct Entry: Codable, Hashable {
        let title, href: String
        let level: Int
    }
    let digest: String
    let files: [File]?
    let spine: [String]
    let toc: [Entry]
}

/// The helper's `readAlong` reply: when each sentence is read in the audiobook, for each file of the book's text.
nonisolated struct ReadAlong: Decodable {
    enum State: String, Decodable {
        case ready, aligning, failed, unavailable
        /// Never matched.
        case idle = "none"
    }
    /// [id, start, end], as the helper sends it.
    struct Sentence: Decodable {
        let id: String
        let start, end: Double

        init(from decoder: Decoder) throws {
            var row = try decoder.unkeyedContainer()
            id = try row.decode(String.self)
            start = try row.decode(Double.self)
            end = try row.decode(Double.self)
        }
    }
    let state: State
    let times: [String: [Sentence]]?
}

/// The helper's `bookSyncPlace` reply: where the KOReader sync server says the person is in a book, as a chapter of the
/// spine and an offset in its text, and when that sentence is read in the audiobook.
nonisolated struct SyncPlace: Decodable {
    struct Place: Decodable {
        let index, offset: Int
        let percentage: Double
        /// "Kindle", "SoundLeaf", another device's name, or "" for this one's own place.
        let device: String
        let mine: Bool
        let at: Double
        let chapter: String
    }
    let place: Place?
    let listenAt: Double?
}

/// The helper's `setBookSyncPlace` reply. `state` is "unreachable" or "refused" when the KOReader server didn't take it.
nonisolated struct SyncSaved: Decodable {
    let saved: Bool
    let state: String
}

/// The book in the reader window. A book with its audiobook matched to it can be read along with: the sentence
/// being read is marked, and a click on a sentence moves the audiobook there.
@Observable final class Reader {
    static let shared = Reader()

    struct Book: Hashable {
        let ebook: String
        /// Its audiobook in Audiobookshelf, if it has one.
        let audio: String?
        let title: String
    }

    /// Where to be in a file of the book once it has loaded.
    private enum Place {
        case fraction(Double), fragment(String)
        /// An offset in the file's text, as the KOReader sync server's places are given.
        case offset(Int)
        /// Wherever the sentence being read is.
        case sentence
    }

    /// The book opened at another device's newer place: which, its chapter and when it was read there.
    struct Arrival {
        let device, chapter: String
        let at: Date
    }

    private(set) var book: Book?
    private(set) var spine: [String] = []
    private(set) var toc: [BookText.Entry] = []
    private(set) var isLoading = false
    private(set) var failure: String?
    private(set) var readAlong: ReadAlong.State?
    /// The file of the book on show.
    private(set) var shown: String?
    /// Which window's worth of that file is on show, and how many it makes, in pages. 0 of 1 while scrolling.
    private(set) var pageIndex = 0
    private(set) var pageCount = 1
    /// Set while the book shows the KOReader sync server's place, until the person moves or goes back.
    private(set) var arrival: Arrival?
    /// When a place last went to the KOReader sync server, so a book's page reads it again.
    private(set) var lastSent: Date?
    /// The ebooks downloaded to this Mac, which open without the server, by their IDs in Audiobookshelf.
    private(set) var kept: Set<String> = Set((try? FileManager.default.contentsOfDirectory(atPath: Reader.keptRoot.path)) ?? [])

    let page: WKWebView
    /// The page, with a picture of the page turned from over it while a new chapter slides in.
    let stage: Stage
    @ObservationIgnored private let pages = Pages()
    @ObservationIgnored private var folder: URL?
    @ObservationIgnored private var sentences: [(start: Double, end: Double, doc: String, id: String)] = []
    @ObservationIgnored private var ids: [String: [String]] = [:]
    @ObservationIgnored private var spoken: (doc: String, id: String)?
    @ObservationIgnored private var isListening = false
    @ObservationIgnored private var pending: Place?
    /// Read Along's place in the audiobook, until the book opens at its sentence.
    @ObservationIgnored private var jump: Double?
    @ObservationIgnored private var tasks: [Task<Void, Never>] = []
    @ObservationIgnored private var isOffline = false
    /// KOReader sync: the server's place, asked for as the book opens; where Go Back goes; the
    /// save 10 s after the person moved.
    @ObservationIgnored private var syncCheck: Task<Void, Never>?
    @ObservationIgnored private var goesBackTo: (String, Place)?
    @ObservationIgnored private var syncSoon: Task<Void, Never>?
    /// Whether the person moved since the book opened; whether the next page shown is
    /// their doing, or theirs by Go Back.
    @ObservationIgnored private var hasMoved = false
    @ObservationIgnored private var movesNext = false
    @ObservationIgnored private var goesBack = false

    private static let cache = URL.cachesDirectory.appending(path: (Bundle.main.bundleIdentifier ?? "MediaManager") + "/Books",
                                                             directoryHint: .isDirectory)
    /// Downloaded ebooks: kept with the downloads, which macOS doesn't clear as it can Caches.
    static let keptRoot = Downloaded.root.appending(path: "Books", directoryHint: .isDirectory)
    /// Every load from the network is blocked: a book's own pages can name pictures and fonts elsewhere.
    private static func offline() async -> WKContentRuleList? {
        await withCheckedContinuation { done in
            WKContentRuleListStore.default().compileContentRuleList(
                forIdentifier: "offline", encodedContentRuleList: #"""
                    [{"trigger": {"url-filter": "^https?:"}, "action": {"type": "block"}},
                     {"trigger": {"url-filter": "^wss?:"}, "action": {"type": "block"}},
                     {"trigger": {"url-filter": "^ftp:"}, "action": {"type": "block"}}]
                    """#
            ) { rules, _ in done.resume(returning: rules) }
        }
    }

    private init() {
        let configuration = WKWebViewConfiguration()
        // A book's own scripts never run; the reader's script runs in a world of its own.
        configuration.defaultWebpagePreferences.allowsContentJavaScript = false
        page = WKWebView(frame: .zero, configuration: configuration)
        stage = Stage(page: page)
        page.navigationDelegate = pages
        page.pageZoom = zoom
        // For tests/screens.py on a locked Mac: WebKit stops drawing a page in a window it thinks is covered.
        if Preview.isOn, page.responds(to: Selector(("_setWindowOcclusionDetectionEnabled:"))) {
            page.setValue(false, forKey: "windowOcclusionDetectionEnabled")
        }
        configuration.userContentController.add(pages, contentWorld: .defaultClient, name: "reader")
        restyle()
        // Known before the window first draws, so a dark Mac never sees it light for a moment.
        macIsDark = NSApp.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        macLook = NSApp.observe(\.effectiveAppearance, options: [.new]) { app, _ in
            let isDark = app.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            Task { @MainActor in Reader.shared.macIsDark = isDark }
        }
    }

    /// Opens a book where the person left it, or at the sentence read at `time` in its audiobook, and keeps the
    /// sentence being read marked while its audiobook plays.
    func open(_ book: Book, at time: Double? = nil) async {
        follow()
        jump = time
        // As set now, perhaps in Settings or on another device since the last book.
        if page.pageZoom != zoom { page.pageZoom = zoom }
        restyle()
        guard self.book != book || failure != nil || folder == nil else {
            await checkReadAlong(start: "new")
            if let place = readingAlongPlace() { show(place.0, at: place.1) }
            return
        }
        self.book = book
        stage.finish(dropping: true)
        (spine, toc, failure, readAlong, shown, isLoading) = ([], [], nil, nil, nil, true)
        (sentences, ids, spoken, folder, pending) = ([], [:], nil, nil, nil)
        (arrival, goesBackTo, hasMoved, movesNext, goesBack) = (nil, nil, false, false, false)
        page.loadHTMLString("", baseURL: nil)
        syncCheck?.cancel()
        Task { await Self.sendUnsent() }
        if time == nil { syncCheck = Task { await checkSyncPlace(book) } }
        // For Read Along, the times first, so the first page shown is the one being read.
        if time != nil { await checkReadAlong(start: "new") }
        await load(at: readingAlongPlace() ?? savedPlace(book))
        if time == nil { await checkReadAlong(start: "new") }
    }

    /// Read Along, from a book's page or its player: the text opens at the sentence the audiobook is at, or is to
    /// resume from, and the audiobook plays on from there under the text. What the player window was playing comes
    /// here, so that window can close.
    func readAlong(_ book: Book, from time: Double) async {
        guard let audio = book.audio else { return await open(book) }
        let player = Player.shared
        if player.playback?.id == audio {
            player.hand(to: .reader)
            await open(book, at: player.time ?? time)
        } else {
            Task { await player.play(.book(audio), from: .reader) }
            await open(book, at: time)
        }
    }

    /// Where Read Along opens: the sentence at its place in the audiobook, or where the audiobook is now if it plays.
    /// Once, when the times are here.
    private func readingAlongPlace() -> (String, Place)? {
        guard let at = jump, let audio = book?.audio, !sentences.isEmpty else { return nil }
        jump = nil
        let time = Player.shared.playback?.id == audio ? Player.shared.time ?? at : at
        var low = 0, high = sentences.count
        while low < high {
            let middle = (low + high) / 2
            if sentences[middle].start <= time { low = middle + 1 } else { high = middle }
        }
        let sentence = sentences[max(low - 1, 0)]
        spoken = (sentence.doc, sentence.id)
        return (sentence.doc, .sentence)
    }

    func retry() async {
        guard let book else { return }
        failure = nil
        await load(at: savedPlace(book))
    }

    /// The window closed: what it started playing stops, and the person's place goes to the KOReader sync server now.
    func close() {
        tasks.forEach { $0.cancel() }
        tasks = []
        syncCheck?.cancel()
        stage.finish(dropping: true)
        arrival = nil
        Task { await Player.shared.stop(from: .reader) }
        if let syncSoon {
            syncSoon.cancel()
            self.syncSoon = nil
            Task { await Self.sendUnsent() }
        }
    }

    /// The book's files, fetched only when this Mac doesn't have these, then the file to show. A downloaded one opens
    /// without asking the server.
    private func load(at place: (String, Place)?) async {
        guard let book else { return }
        isLoading = true
        do {
            let reply: BookText, folder: URL
            if kept.contains(book.ebook) {
                folder = Self.keptRoot.appending(path: book.ebook, directoryHint: .isDirectory)
                reply = try JSONDecoder().decode(BookText.self, from: Data(contentsOf: folder.appending(path: "contents.json")))
            } else {
                folder = Self.cache.appending(path: book.ebook, directoryHint: .isDirectory)
                let mark = Self.cache.appending(path: book.ebook + ".digest")
                let have = FileManager.default.fileExists(atPath: folder.path) ? (try? String(contentsOf: mark, encoding: .utf8)) ?? "" : ""
                // Up to 12 MB the first time, over the slowest link.
                reply = try await Helper.call("ebook", ["id": book.ebook, "have": have], timeout: 120)
                guard self.book == book else { return }
                if let files = reply.files {
                    try Self.write(files, to: folder)
                    try reply.digest.write(to: mark, atomically: true, encoding: .utf8)
                } else if have != reply.digest {
                    throw Helper.Failure.noAnswer
                }
            }
            if !isOffline {
                // Before the first page: without the blocker, nothing loads.
                guard let rules = await Self.offline() else { throw Helper.Failure.refused("The reader couldn’t start.") }
                page.configuration.userContentController.add(rules)
                isOffline = true
            }
            // Still loading, with the spinner up, until the first page is drawn (revealWhenDrawn).
            (self.folder, spine, toc) = (folder, reply.spine, reply.toc)
            if spine.isEmpty { isLoading = false }
            if let place, spine.contains(place.0) {
                show(place.0, at: place.1)
            } else if let first = spine.first {
                show(first, at: .fraction(0))
            }
        } catch {
            if self.book == book { (failure, isLoading) = (error.localizedDescription, false) }
        }
    }

    /// Downloads an ebook to this Mac, as a book's Download does: its files, and its contents beside them, and its
    /// read-along times when it has an audiobook, which Helper.call remembers, so Listen
    /// Along works without the server.
    func keep(_ ebook: String, audio: String?, title: String) async {
        do {
            let reply: BookText = try await Helper.call("ebook", ["id": ebook, "have": ""], timeout: 300)
            let folder = Self.keptRoot.appending(path: ebook, directoryHint: .isDirectory)
            let contents = BookText(digest: reply.digest, files: nil, spine: reply.spine, toc: reply.toc)
            // Its contents go in with its files: the folder is there whole or not at all.
            try Self.write((reply.files ?? []) + [BookText.File(path: "contents.json", data: JSONEncoder().encode(contents))], to: folder)
            kept.insert(ebook)
            if let audio { let _: ReadAlong? = try? await Helper.call("readAlong", ["id": ebook, "audio": audio, "start": ""], timeout: 40) }
        } catch {
            Downloaded.shared.failure = "\(title) didn’t download. " + error.localizedDescription
        }
    }

    func forget(_ ebook: String) {
        kept.remove(ebook)
        try? FileManager.default.removeItem(at: Self.keptRoot.appending(path: ebook, directoryHint: .isDirectory))
    }

    /// Writes a book's files into its own folder, replacing what was there. A name that leads out of it is refused.
    private static func write(_ files: [BookText.File], to folder: URL) throws {
        let manager = FileManager.default
        let fresh = folder.deletingLastPathComponent().appending(path: "." + UUID().uuidString, directoryHint: .isDirectory)
        try manager.createDirectory(at: fresh, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: fresh) }
        for file in files {
            let parts = file.path.split(separator: "/", omittingEmptySubsequences: false)
            guard !file.path.hasPrefix("/"), !parts.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." }) else {
                throw Helper.Failure.refused("This ebook can’t be opened.")
            }
            let url = fresh.appending(path: file.path)
            try manager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try file.data.write(to: url)
        }
        try? manager.removeItem(at: folder)
        try manager.moveItem(at: fresh, to: folder)
    }

    // MARK: Pages

    /// A link from the contents, such as "OEBPS/ch1.xhtml#part2".
    func go(to href: String) {
        let (doc, fragment) = Self.split(href)
        movesNext = true
        show(doc, at: fragment.isEmpty ? .fraction(0) : .fragment(fragment))
    }

    /// The next or previous chapter, from its start, or from its last page when turning back a page. With Slide, the
    /// page turned from slides away as the new chapter's first page slides in beside it, once that is drawn, as pages
    /// slide within a chapter. From the keyboard, at once.
    func turn(by step: Int, toEnd: Bool = false, animated: Bool = true) {
        guard let shown, let index = spine.firstIndex(of: shown), spine.indices.contains(index + step) else { return }
        movesNext = true
        let doc = spine[index + step], place = Place.fraction(toEnd ? 1 : 0)
        guard animated, slides else {
            stage.finish()
            return show(doc, at: place)
        }
        stage.cover(direction: step, fades: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion) { [weak self] in
            guard let self, self.shown == shown else { return }
            self.show(doc, at: place)
        }
    }

    /// The arrows at the page's sides: a page, on into the next chapter at the last one; a chapter while scrolling.
    func step(_ step: Int, animated: Bool = true) {
        if scrolls { turn(by: step, animated: animated) } else { run("mm.turn(\(step), \(animated))") }
    }

    /// For tests/screens.py: "scrolls:1" turns Scrolling View on and "page:3" turns on to the third page. For
    /// recordings, "end:1" goes to the chapter's last page first, and "turns:4" then turns four more, slowly, so each
    /// slide can be seen whole (into the next chapter, after "end:1").
    func turnForPreview() async {
        choose(scrolls: Preview.word("scrolls") != nil)     // Each shot sets it, so none carries over to the next.
        let number = Preview.number("page") ?? 1, turns = Preview.number("turns") ?? 0
        guard number > 1 || turns > 0 || Preview.word("end") != nil else { return }
        // Once the chapter is on show: a turn sent before goes nowhere.
        for _ in 0..<100 where isLoading || shown == nil || page.isLoading { try? await Task.sleep(for: .milliseconds(100)) }
        if Preview.word("end") != nil {
            run("mm.go(1)")
            try? await Task.sleep(for: .milliseconds(700))
        }
        for _ in 1..<max(number, 1) {
            step(1)
            try? await Task.sleep(for: .milliseconds(700))
        }
        guard turns > 0 else { return }
        try? await Task.sleep(for: .seconds(2))
        for _ in 0..<turns {
            step(1)
            try? await Task.sleep(for: .milliseconds(1500))
        }
    }

    /// Once the page asked for is drawn, the picture over it slides away, and the book's first page, the spinner over it.
    private func revealWhenDrawn() {
        guard stage.isWaiting || isLoading else { return }
        page.callAsyncJavaScript("await new Promise(done => requestAnimationFrame(() => requestAnimationFrame(done)))",
                                 arguments: [:], in: nil, in: .defaultClient) { [weak self] _ in
            guard let self else { return }
            if self.shown != nil { self.isLoading = false }
            self.stage.reveal()
        }
    }

    /// A file of the book didn't load: never a spinner for ever.
    fileprivate func failedToLoad() {
        isLoading = false
        stage.reveal()
    }

    var canTurnBack: Bool { shown.flatMap(spine.firstIndex) ?? 0 > 0 || !scrolls && pageIndex > 0 }
    var canTurnOn: Bool { shown.flatMap(spine.firstIndex).map { $0 < spine.count - 1 } ?? false || !scrolls && pageIndex < pageCount - 1 }

    /// The contents entry the person is in: the last one at or before the file on show.
    var chapter: Int? {
        guard let shown, let at = spine.firstIndex(of: shown) else { return nil }
        return toc.indices.last { spine.firstIndex(of: Self.split(toc[$0].href).0).map { $0 <= at } ?? false }
    }

    private func show(_ doc: String, at place: Place) {
        guard let folder, isOffline else { return }
        pending = place
        if doc == shown, !page.isLoading {
            arrive()
        } else {
            page.loadFileURL(folder.appending(path: doc), allowingReadAccessTo: folder)
        }
    }

    /// A file of this book, as a path inside its folder.
    fileprivate func inBook(_ url: URL?) -> String? {
        guard let folder, let url, url.isFileURL else { return nil }
        let root = folder.standardizedFileURL.path(percentEncoded: false), path = url.standardizedFileURL.path(percentEncoded: false)
        let base = root.hasSuffix("/") ? root : root + "/"
        return path.hasPrefix(base) ? String(path.dropFirst(base.count)) : nil
    }

    /// A file of the book finished loading.
    fileprivate func loaded(_ url: URL?) {
        guard let doc = inBook(url) else { return }
        shown = doc
        run("mm.sentences(\(Self.json(ids[doc] ?? [])))")
        isListening = false
        arrive()
        // The arrow keys and Space go to the text, which turns its pages.
        if let window = page.window, !(window.firstResponder is NSText) { window.makeFirstResponder(page) }
    }

    /// Goes where the last request said, and marks the sentence being read if it is on this page.
    private func arrive() {
        guard let shown else { return }
        var follows = false
        switch pending {
        case .fraction(let fraction): run("mm.go(\(fraction))")
        case .fragment(let id): run("mm.goTo(\(Self.json(id)))")
        case .offset(let offset): run("mm.goOffset(\(offset))")
        case .sentence: follows = true
        case nil: break
        }
        if let spoken, spoken.doc == shown { run("mm.mark(\(Self.json(spoken.id)), \(follows))") }
        pending = nil
        save(moved: movesNext, stamps: goesBack)
        (movesNext, goesBack) = (false, false)
        revealWhenDrawn()
    }

    /// From the page: where the person is, or a sentence clicked.
    fileprivate func heard(_ message: Any) {
        guard let message = message as? [String: Any] else { return }
        if let step = message["edge"] as? Int {
            turn(by: step, toEnd: step < 0, animated: message["animated"] as? Bool ?? true)
        } else if let numbers = message["pages"] as? [NSNumber], numbers.count == 2 {
            // Turned again while a chapter still slides in: that slide ends where it was going, so this turn shows.
            if stage.isSliding, numbers[0].intValue != pageIndex { stage.finish() }
            (pageIndex, pageCount) = (numbers[0].intValue, max(1, numbers[1].intValue))
        } else if message["place"] is Double {
            save(moved: message["moved"] as? Bool == true)
        } else if let id = message["sentence"] as? String, let shown, let audio = book?.audio,
                  Player.shared.playback?.id == audio,
                  let sentence = sentences.first(where: { $0.doc == shown && $0.id == id }) {
            Player.shared.seek(to: sentence.start)
            spoken = (shown, id)
            run("mm.mark(\(Self.json(id)), false)")
        }
    }

    // MARK: Read-along

    /// "new" matches the audiobook to the text if it never was; "again" tries once more after it failed.
    func checkReadAlong(start: String) async {
        guard let book, let audio = book.audio else { return }
        guard let reply: ReadAlong = try? await Helper.call("readAlong", ["id": book.ebook, "audio": audio, "start": start],
                                                            timeout: 40), self.book == book else { return }
        let was = readAlong
        readAlong = reply.state
        if reply.state == .ready, let times = reply.times, sentences.isEmpty {
            sentences = times.flatMap { doc, list in list.map { (start: $0.start, end: $0.end, doc: doc, id: $0.id) } }
                .sorted { $0.start < $1.start }
            ids = times.mapValues { $0.map(\.id) }
            if was == .aligning {
                // The copy of the text that names every sentence, where the person is.
                shown = nil
                await load(at: readingAlongPlace() ?? savedPlace(book))
            } else if let shown {
                run("mm.sentences(\(Self.json(ids[shown] ?? [])))")
            }
        }
        if reply.state == .aligning {
            tasks.append(Task { [weak self] in
                try? await Task.sleep(for: .seconds(15))
                if !Task.isCancelled { await self?.checkReadAlong(start: "") }
            })
        }
    }

    func listen() {
        guard let audio = book?.audio else { return }
        Task { await Player.shared.play(.book(audio), from: .reader) }
    }

    /// Four times a second: the sentence at the audiobook's place, marked, with its page brought into view.
    private func follow() {
        tasks.forEach { $0.cancel() }
        tasks = [Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(250))
                self?.tick()
            }
        }]
    }

    private func tick() {
        let playing = book?.audio != nil && Player.shared.playback?.id == book?.audio
        if playing != isListening {
            isListening = playing
            run("mm.listening(\(playing))")
        }
        guard playing, let time = Player.shared.time, !sentences.isEmpty else { return }
        var low = 0, high = sentences.count
        while low < high {
            let middle = (low + high) / 2
            if sentences[middle].start <= time { low = middle + 1 } else { high = middle }
        }
        // Between sentences, the last one read stays marked; a long stretch with no text marks none.
        let found = low > 0 && time < sentences[low - 1].end + 3 ? sentences[low - 1] : nil
        guard found?.id != spoken?.id || found?.doc != spoken?.doc else { return }
        let before = spoken
        spoken = found.map { ($0.doc, $0.id) }
        guard let found else {
            run("mm.mark(null, false)")
            return
        }
        if found.doc == shown, pending == nil {
            run("mm.mark(\(Self.json(found.id)), true)")
        } else if spine.contains(found.doc), before == nil || before?.doc == shown || shown == nil {
            // On to the next file, unless the person went to read elsewhere. While the first file loads, as Read Along
            // opens a book where Resume was and the audiobook starts somewhere else, it goes where the audiobook is.
            // The next chapter slides in, as a page turned with two fingers does.
            if slides, let at = shown.flatMap(spine.firstIndex), spine.firstIndex(of: found.doc) == at + 1 {
                let from = shown
                stage.cover(direction: 1, fades: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion) { [weak self] in
                    guard let self, self.shown == from else { return }
                    self.show(found.doc, at: .sentence)
                }
            } else {
                show(found.doc, at: .sentence)
            }
        }
    }

    // MARK: Where the person is

    // MARK: How the text looks

    /// The page's colours, as Apple's Books offers them. Automatic follows the Mac's appearance.
    enum Theme: String, CaseIterable, Identifiable {
        case automatic, white, sepia, night
        var id: Self { self }
        var name: String { rawValue.capitalized }
    }

    /// Apple's Books' typefaces: the name shown, and the CSS for it. The first keeps the book's own.
    struct Typeface: Identifiable {
        let name, css: String
        var id: String { name }
    }
    static let typefaces = [Typeface(name: "Original", css: ""), Typeface(name: "Athelas", css: "Athelas, serif"),
                            Typeface(name: "Charter", css: "Charter, serif"), Typeface(name: "Georgia", css: "Georgia, serif"),
                            Typeface(name: "Iowan", css: "'Iowan Old Style', serif"), Typeface(name: "Palatino", css: "Palatino, serif"),
                            Typeface(name: "San Francisco", css: "-apple-system, sans-serif"), Typeface(name: "Seravek", css: "Seravek, sans-serif"),
                            Typeface(name: "Times New Roman", css: "'Times New Roman', serif")]

    static let smallest = 0.6, largest = 2.4
    // Kept on the server, so every device reads the same way (Preferences; Settings' Books).
    var zoom: Double { Preferences.shared.values.readerZoom }
    var theme: Theme { Theme(rawValue: Preferences.shared.values.readerTheme) ?? .automatic }
    var typeface: String { Preferences.shared.values.readerTypeface }
    /// One long scroll per chapter, as before pages, when Scrolling View is on.
    var scrolls: Bool { Preferences.shared.values.readerScrolls }

    /// How pages turn, as Apple's Books' Page Turning offers: sliding under the fingers, or at once.
    enum PageTurn: String, CaseIterable, Identifiable {
        case slide, none
        var id: Self { self }
        var name: String { rawValue.capitalized }
    }
    var pageTurn: PageTurn { PageTurn(rawValue: Preferences.shared.values.readerPageTurn) ?? .slide }
    /// Whether pages slide: under the fingers on a trackpad, and when an arrow, the wheel or Read Along turns one.
    var slides: Bool { !scrolls && pageTurn == .slide }

    func resize(by step: Double) {
        let zoom = min(max(((zoom + step) * 10).rounded() / 10, Self.smallest), Self.largest)
        Preferences.shared.change { $0.readerZoom = zoom }
        page.pageZoom = zoom
        run("mm.settle()")
    }

    func choose(_ theme: Theme) {
        Preferences.shared.change { $0.readerTheme = theme.rawValue }
        restyle()
    }

    func choose(_ typeface: Typeface) {
        Preferences.shared.change { $0.readerTypeface = typeface.name }
        restyle()
    }

    func choose(scrolls: Bool) {
        Preferences.shared.change { $0.readerScrolls = scrolls }
        if scrolls { (pageIndex, pageCount) = (0, 1) }
        stage.finish()
        restyle()
    }

    /// The look as the server has it now, changed in Settings or on another device while a book is open.
    func lookChanged() {
        if page.pageZoom != zoom {
            page.pageZoom = zoom
            run("mm.settle()")
        }
        if scrolls { (pageIndex, pageCount) = (0, 1) }
        stage.finish()
        restyle()
    }

    /// The reader window's light or dark, as Apple's Books darkens its whole window at night: the book's colours
    /// follow it. Never left to the window, which once dark stays dark.
    var colorScheme: ColorScheme { theme == .night || theme == .automatic && macIsDark ? .dark : .light }
    private(set) var macIsDark = false
    @ObservationIgnored private var macLook: NSKeyValueObservation?

    /// The theme and typeface, on the page on show and, with the reader's script, on every page loaded after, so a
    /// new chapter never shows in the old look first.
    private func restyle() {
        page.underPageBackgroundColor = theme == .sepia ? NSColor(srgbRed: 248 / 255, green: 241 / 255, blue: 227 / 255, alpha: 1) : nil
        let css = Self.typefaces.first { $0.name == typeface }?.css ?? ""
        let look = "mm.slides(\(slides)); mm.look(\(theme == .sepia), \(Self.json(css))); mm.mode(\(!scrolls))"
        let scripts = page.configuration.userContentController
        scripts.removeAllUserScripts()
        scripts.addUserScript(WKUserScript(source: Self.script + "\n" + look, injectionTime: .atDocumentEnd, forMainFrameOnly: true,
                                           in: .defaultClient))
        run(look)
    }

    /// The person's place in a book, kept on this Mac as "file|fraction|offset|time": how far through the file, the
    /// offset of the words at the top of the page in its text, and when they moved there. Places kept before KOReader
    /// sync have only the file and fraction, and count as older than any the server has.
    private struct Spot {
        let doc: String
        let fraction: Double
        let offset: Int?
        let at: Double?

        init(doc: String, fraction: Double, offset: Int?, at: Double?) {
            (self.doc, self.fraction, self.offset, self.at) = (doc, fraction, offset, at)
        }

        init?(_ saved: String?) {
            guard let parts = saved?.split(separator: "|", omittingEmptySubsequences: false).map(String.init), parts.count >= 2 else { return nil }
            doc = parts[0]
            fraction = Double(parts[1]) ?? 0
            offset = parts.count > 2 ? Int(parts[2]) : nil
            at = parts.count > 3 ? Double(parts[3]) : nil
        }

        var text: String { [doc, "\(fraction)", offset.map(String.init) ?? "", at.map { "\($0)" } ?? ""].joined(separator: "|") }
    }

    /// Kept on this Mac: Audiobookshelf's own reader keeps a place in a form of its own.
    private func savedPlace(_ book: Book) -> (String, Place)? {
        guard let spot = Spot(UserDefaults.standard.string(forKey: "readerPlace." + book.ebook)) else { return nil }
        return (spot.doc, spot.offset.map { .offset($0) } ?? .fraction(spot.fraction))
    }

    /// Keeps the person's place on this Mac, and when they moved there themselves, sends it to the KOReader sync server
    /// 10 s later. `stamps` dates the place as the person's without sending it: Go Back.
    private func save(moved: Bool = false, stamps: Bool = false) {
        guard let book, let shown else { return }
        if moved {
            hasMoved = true
            arrival = nil
        }
        page.evaluateJavaScript("[mm.place(), mm.offset()]", in: nil, in: .defaultClient) { result in
            guard case .success(let value) = result, let pair = value as? [NSNumber], pair.count == 2,
                  self.book == book, self.shown == shown else { return }
            let key = "readerPlace." + book.ebook
            let at = moved || stamps ? Date.now.timeIntervalSince1970 : Spot(UserDefaults.standard.string(forKey: key))?.at
            UserDefaults.standard.set(Spot(doc: shown, fraction: pair[0].doubleValue, offset: pair[1].intValue, at: at).text, forKey: key)
            if moved, let at { self.send(book, doc: shown, offset: pair[1].intValue, at: at) }
        }
    }

    // MARK: KOReader sync

    /// Asks the KOReader sync server where the person is in the book, and once its first page is on show, goes there if
    /// another device read on after this Mac's place and it is off the page, with the banner and Go Back. Not once the
    /// person has moved themselves.
    private func checkSyncPlace(_ book: Book) async {
        let local = Spot(UserDefaults.standard.string(forKey: "readerPlace." + book.ebook))
        guard ServerParts.shared.has("koreaderSync"),
              let reply: SyncPlace = try? await Helper.call("bookSyncPlace", ["id": book.ebook, "device": Self.device], timeout: 15),
              let place = reply.place, !place.mine, place.at > local?.at ?? 0 else { return }
        while self.book == book, failure == nil, shown == nil || page.isLoading || isLoading {
            try? await Task.sleep(for: .milliseconds(100))
            if Task.isCancelled { return }
        }
        guard self.book == book, !Task.isCancelled, !hasMoved, let shown, spine.indices.contains(place.index) else { return }
        let doc = spine[place.index]
        if doc == shown, await number("mm.away(\(place.offset))") != 1 { return }
        guard let here = await number("mm.offset()").map(Int.init), self.book == book, self.shown == shown, !hasMoved else { return }
        goesBackTo = (shown, .offset(here))
        arrival = Arrival(device: place.device, chapter: place.chapter, at: Date(timeIntervalSince1970: place.at))
        show(doc, at: .offset(place.offset))
    }

    /// Back to where this Mac was, from the KOReader sync server's place. It is the person's place again here, but the
    /// server keeps the other device's until they move on.
    func goBack() {
        guard let (doc, place) = goesBackTo else { return }
        (arrival, goesBackTo, goesBack) = (nil, nil, true)
        show(doc, at: place)
    }

    /// The KOReader sync server's place in an ebook, for its book's page: nil without the part, or when it has none.
    static func syncPlace(_ ebook: String?) async -> SyncPlace? {
        guard let ebook, ServerParts.shared.has("koreaderSync"),
              let reply: SyncPlace = try? await Helper.call("bookSyncPlace", ["id": ebook, "device": device], timeout: 15),
              reply.place != nil else { return nil }
        return reply
    }

    /// A number the page's script answers; true is 1.
    private func number(_ script: String) async -> Double? {
        await withCheckedContinuation { done in
            page.evaluateJavaScript(script, in: nil, in: .defaultClient) { result in
                done.resume(returning: (try? result.get() as? NSNumber)?.doubleValue)
            }
        }
    }

    /// This Mac as the player names it to the server, so the server's places from here read as its own.
    private static var device: String { Player.device }

    /// Places waiting for the KOReader sync server, by ebook: "index|offset|time|audiobook".
    private static var unsent: [String: String] {
        get { UserDefaults.standard.dictionary(forKey: "readerUnsent") as? [String: String] ?? [:] }
        set { UserDefaults.standard.set(newValue, forKey: "readerUnsent") }
    }

    /// Keeps a place the person moved to for the server and sends it 10 s after their last move. The audiobook goes
    /// with it, for Keep Audiobooks in Step, unless it plays under the text, which moves it itself.
    private func send(_ book: Book, doc: String, offset: Int, at: Double) {
        guard ServerParts.shared.has("koreaderSync"), !Preview.isOn, let index = spine.firstIndex(of: doc) else { return }
        let audio = book.audio.flatMap { Player.shared.playback?.id == $0 ? nil : $0 } ?? ""
        Self.unsent[book.ebook] = "\(index)|\(offset)|\(at)|\(audio)"
        syncSoon?.cancel()
        syncSoon = Task {
            try? await Task.sleep(for: .seconds(10))
            guard !Task.isCancelled else { return }
            syncSoon = nil
            await Self.sendUnsent()
        }
    }

    /// Sends the places waiting for the KOReader sync server. One stays while the server or the KOReader server doesn't
    /// answer; one the helper refuses, as for a book no longer in Audiobookshelf, is dropped.
    static func sendUnsent() async {
        guard ServerParts.shared.has("koreaderSync"), !Preview.isOn else { return }
        for (ebook, entry) in unsent {
            let parts = entry.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
            guard parts.count == 4, let index = Int(parts[0]), let offset = Int(parts[1]), let at = Double(parts[2]) else {
                unsent[ebook] = nil
                continue
            }
            do {
                let reply: SyncSaved = try await Helper.call("setBookSyncPlace", ["id": ebook, "index": index, "offset": offset, "at": at,
                                                                                  "device": Self.device, "audio": parts[3]], timeout: 20)
                if reply.state == "ok", unsent[ebook] == entry { unsent[ebook] = nil }
                if reply.saved { shared.lastSent = .now }
            } catch Helper.Failure.refused {
                if unsent[ebook] == entry { unsent[ebook] = nil }
            } catch {
                return
            }
        }
    }

    // MARK: The page's script

    private func run(_ script: String) {
        page.evaluateJavaScript(script, in: nil, in: .defaultClient) { _ in }
    }

    private static func json(_ value: some Encodable) -> String {
        (try? String(decoding: JSONEncoder().encode(value), as: UTF8.self)) ?? "null"
    }

    private static func split(_ text: String, at mark: Character = "#") -> (String, String) {
        let parts = text.split(separator: mark, maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
        return (parts.first ?? text, parts.count > 1 ? parts[1] : "")
    }

    /// Room around the text, the system's colours in dark mode, the theme and typeface chosen, pages or one long scroll,
    /// the sentence being read marked, and messages back.
    private static let script = #"""
    (() => {
      const MARGIN = {side: 48, top: 40, bottom: 48}, FOLLOW_BELOW = 100, EDGE_TAPS = false;
      const style = document.createElement('style');
      style.textContent = `
        :root { color-scheme: light dark; }
        html { background: Canvas; }
        body { max-width: 36em; margin: 0 auto !important; padding: 40px 48px 120px !important; line-height: 1.6; }
        img, svg, video { max-width: 100%; max-height: 90vh; height: auto; object-fit: contain; }
        @media (prefers-color-scheme: dark) {
          html, body { background: #1e1e1e !important; color: #e4e4e4 !important; }
          body *:not(img):not(svg):not(image) { color: inherit !important; background-color: transparent !important; }
          a, a * { color: #6cb4ff !important; }
        }
        html.mm-sepia, html.mm-sepia body { background: #f8f1e3 !important; color: #4f321c !important; }
        html.mm-sepia body *:not(img):not(svg):not(image) { color: inherit !important; background-color: transparent !important; }
        html.mm-sepia a, html.mm-sepia a * { color: #8c5a2b !important; }
        html.mm-typeface body, html.mm-typeface body *:not(code):not(pre):not(kbd):not(samp):not(tt) {
          font-family: var(--mm-typeface) !important; }
        html.mm-paged { overflow: hidden !important; height: 100% !important; min-width: calc(var(--mm-pages, 1) * 100vw) !important; }
        /* Slide: the pages scroll across under two fingers on a trackpad, and snap to a page, one at a time. */
        html.mm-paged.mm-slides { overflow-x: auto !important; overflow-y: hidden !important; scroll-snap-type: x mandatory;
                                  scrollbar-width: none; }
        html.mm-slides::-webkit-scrollbar { display: none; width: 0; height: 0; }
        #mm-snaps { position: absolute !important; left: 0; top: 0; width: 0; height: 0; pointer-events: none; }
        html:not(.mm-paged) #mm-snaps { display: none !important; }
        #mm-snaps mm-snap { display: block; position: absolute; top: 0; width: 100vw; height: 1px;
                            scroll-snap-align: start; scroll-snap-stop: always; }
        html.mm-paged body {
          box-sizing: border-box !important; width: 100vw !important; max-width: none !important; height: 100vh !important;
          min-height: 0 !important; margin: 0 !important; padding: var(--mm-top) var(--mm-side) var(--mm-bottom) !important;
          column-count: var(--mm-columns, 1) !important; column-gap: calc(2 * var(--mm-side)) !important;
          column-fill: auto !important; overflow: visible !important; background: transparent !important; }
        html.mm-paged img, html.mm-paged svg, html.mm-paged video {
          max-height: calc(100vh - var(--mm-top) - var(--mm-bottom)) !important; break-inside: avoid; }
        html.mm-paged table, html.mm-paged pre, html.mm-paged figure { max-width: 100% !important; }
        html.mm-paged pre { white-space: pre-wrap !important; }
        #mm-end { display: block !important; height: 0 !important; margin: 0 !important; padding: 0 !important; overflow: hidden; }
        html .mm-now { background-color: rgba(255, 204, 0, 0.32) !important; border-radius: 3px;
                       -webkit-box-decoration-break: clone; box-decoration-break: clone; }
        html.mm-listening .mm-said { cursor: pointer; }
      `;
      (document.head || document.documentElement).appendChild(style);
      let said = new Set(), now = null, timer = null;
      // Pages: the chapter laid out in columns one window wide, two side by side in a wide window, and turned by
      // scrolling across. `page` is the window's worth on show, `anchor` the text at its start, so a new size, text
      // size or typeface opens on the same words.
      let paged = false, page = 0, pages = 1, side = MARGIN.side, anchor = null, wheelLock = null;
      // Slide: whether the pages scroll across under the fingers; the page whose first words are read (none while a
      // slide is under way); whether the app is sliding the page itself, so the count doesn't flicker on the way.
      let slides = false, held = -1, gliding = false;
      const root = document.documentElement;
      const post = message => webkit.messageHandlers.reader.postMessage(message);
      const clamp = n => Math.min(Math.max(0, n), pages - 1);
      const width = () => visualViewport?.width || innerWidth;     // innerWidth is rounded at a text size other than 100%
      const pageAt = left => clamp(Math.floor((left + scrollX + 1) / width()));
      const boxOf = thing => {
        const box = thing?.getClientRects()[0];
        if (box) return box;
        const whole = thing?.getBoundingClientRect();
        return whole && (whole.width || whole.height) ? whole : null;
      };
      const pageOf = thing => { const box = boxOf(thing); return box ? pageAt(box.left) : page; };
      // The words at a point: its first letter, or the element there when it holds no text.
      function wordsAt(x, y) {
        const caret = document.caretRangeFromPoint(x, y);
        if (!caret) return null;
        const node = caret.startContainer;
        if (node.nodeType === Node.TEXT_NODE && caret.startOffset < node.length) {
          caret.setEnd(node, caret.startOffset + 1);
          return caret;
        }
        const target = node.nodeType === Node.ELEMENT_NODE ? (node.childNodes[caret.startOffset] || node) : node.parentElement;
        if (target && target.nodeType !== Node.ELEMENT_NODE) {
          const range = document.createRange();
          range.selectNode(target);
          return range;
        }
        return target;
      }
      // A place in a chapter as an offset in its text: code points of the body's text, as the server counts them, so
      // one offset names the same words in the original and in the read-along copy, whose
      // sentence spans split elements.
      const texts = () => {
        const walk = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT), found = [];
        for (let node = walk.nextNode(); node; node = walk.nextNode()) found.push(node);
        return found;
      };
      const points = text => { let n = 0; for (const _ of text) n++; return n; };
      // The offset of a point: in a text, or the first text at or after an element.
      function offsetAt(node, units) {
        let at = 0;
        for (const text of texts()) {
          if (text === node) return at + points(text.data.slice(0, units));
          if (node.nodeType === Node.ELEMENT_NODE && node.compareDocumentPosition(text) & Node.DOCUMENT_POSITION_FOLLOWING) return at;
          at += points(text.data);
        }
        return at;
      }
      // The first letter at or after an offset, as a range.
      function rangeAt(offset) {
        let at = 0;
        for (const text of texts()) {
          const size = points(text.data);
          if (offset < at + size) {
            let units = 0, left = offset - at;
            for (const letter of text.data) {
              if (left-- <= 0 && letter.trim()) break;
              units += letter.length;
            }
            if (units < text.length) {
              const range = document.createRange();
              range.setStart(text, units);
              range.setEnd(text, units + (text.data.codePointAt(units) > 0xffff ? 2 : 1));
              return range;
            }
            offset = at + size;     // Only spaces left here: the next text.
          }
          at += size;
        }
        return null;
      }
      // The words at the top of the page on show, or of the window while scrolling, as an offset.
      function offsetOnShow() {
        let words;
        if (paged) {
          capture();
          words = anchor;
        } else if (document.body) {
          const box = document.body.getBoundingClientRect();
          words = wordsAt(box.left + parseFloat(getComputedStyle(document.body).paddingLeft) + 2, 8);
        }
        if (!words) return 0;
        if (words instanceof Range) {
          const node = words.startContainer;
          return node.nodeType === Node.TEXT_NODE ? offsetAt(node, words.startOffset) : offsetAt(node.childNodes[words.startOffset] || node, 0);
        }
        return offsetAt(words, 0);
      }
      // When the person last moved themselves, with a key, the wheel, a touch or a click: a place they scroll to in the
      // next two seconds is theirs, one a chapter's layout or Read Along scrolls to isn't.
      let movedAt = 0;
      for (const kind of ['keydown', 'wheel', 'touchstart', 'pointerdown']) {
        addEventListener(kind, () => { movedAt = Date.now(); }, {passive: true, capture: true});
      }
      const report = () => post({pages: [page, pages]});
      function capture() {
        if (!paged) return;
        anchor = wordsAt(side + 2, MARGIN.top + 2) || anchor;
      }
      // A page at once, its first words read with it in place. `keep` keeps the words it was asked to find instead,
      // so a window made narrower and wider again comes back to the same words. With Slide, a smooth turn slides it
      // across, as two fingers do, and its first words are read once it stops (rest).
      function show(n, smooth, keep) {
        page = clamp(n);
        report();
        if (smooth && slides) {
          held = -1;
          gliding = true;
          scrollTo({left: page * width(), top: 0, behavior: 'smooth'});
          return;
        }
        gliding = false;
        scrollTo(page * width(), 0);
        if (!keep) capture();
        held = page;
      }
      // The pages stopped: the page in view is the one on show, with its first words read, and never one left
      // halfway, should snapping not have placed it.
      let resting = null, aligning = null;
      function rest() {
        if (!paged) return;
        gliding = false;
        page = clamp(Math.round(scrollX / width()));
        report();
        if (held !== page) { capture(); held = page; }
        clearTimeout(aligning);
        aligning = setTimeout(() => {
          if (paged && Math.abs(scrollX - page * width()) > 1) scrollTo({left: page * width(), top: 0, behavior: slides ? 'smooth' : 'auto'});
        }, 1000);
      }
      // The columns for the window's size: two side by side when it is wider than tall and each still holds a good
      // line, each no wider than a comfortable one, with margins that grow with the window.
      function settle() {
        if (!paged || !document.body) return;
        const em = parseFloat(getComputedStyle(document.body).fontSize) || 16;
        const margin = columns => Math.max(MARGIN.side, Math.round(width() * 0.04), Math.round((width() / columns - 36 * em) / 2));
        const columns = width() > innerHeight && width() / 2 - 2 * margin(2) >= 22 * em ? 2 : 1;
        side = margin(columns);
        root.style.setProperty('--mm-columns', columns);
        root.style.setProperty('--mm-side', side + 'px');
        root.style.setProperty('--mm-top', MARGIN.top + 'px');
        root.style.setProperty('--mm-bottom', MARGIN.bottom + 'px');
        let end = document.getElementById('mm-end');
        if (!end) {
          end = document.createElement('div');
          end.id = 'mm-end';
          document.body.appendChild(end);
        }
        pages = Math.max(1, Math.floor((end.getBoundingClientRect().left + scrollX) / width()) + 1);
        root.style.setProperty('--mm-pages', pages);     // Room to scroll the last page fully into place.
        // A mark at each page's start, for the pages to snap to: the chapter's columns are one box, with none of their own.
        let snaps = document.getElementById('mm-snaps');
        if (!snaps) {
          snaps = document.createElement('div');
          snaps.id = 'mm-snaps';
          root.appendChild(snaps);
        }
        if (snaps.childElementCount !== pages) {
          snaps.replaceChildren(...Array.from({length: pages}, (_, k) => {
            const mark = document.createElement('mm-snap');
            mark.style.left = `calc(${k} * 100vw)`;
            return mark;
          }));
        }
        const follows = root.classList.contains('mm-listening') && now;
        show(follows ? pageOf(now) : anchor ? pageOf(anchor) : page, false, !follows && !!anchor);
      }
      let settling = 0;
      const resettle = () => { cancelAnimationFrame(settling); settling = requestAnimationFrame(settle); };
      window.mm = {
        sentences(ids) {
          document.querySelectorAll('.mm-said').forEach(e => e.classList.remove('mm-said'));
          said = new Set(ids);
          ids.forEach(id => document.getElementById(id)?.classList.add('mm-said'));
        },
        listening(on) { root.classList.toggle('mm-listening', on); },
        slides(on) {
          slides = on;
          root.classList.toggle('mm-slides', on);
        },
        look(sepia, typeface) {
          root.classList.toggle('mm-sepia', sepia);
          root.classList.toggle('mm-typeface', typeface !== '');
          root.style.setProperty('--mm-typeface', typeface);
          resettle();
        },
        // Pages, or one long scroll as before, keeping the words on show.
        mode(on) {
          if (on === paged) return;
          const words = on ? wordsAt(innerWidth / 2, 8) : (capture(), anchor);
          paged = on;
          root.classList.toggle('mm-paged', on);
          if (on) {
            anchor = words;
            settle();
          } else {
            scrollTo(0, 0);
            const box = boxOf(words);
            if (box) scrollTo(0, box.top - 8);
          }
        },
        turn(step, animated = true) {
          movedAt = Date.now();
          if (!paged) return;
          const next = page + step;
          if (next < 0 || next >= pages) post({edge: step, animated}); else show(next, animated);
        },
        mark(id, follow) {
          now?.classList.remove('mm-now');
          now = id ? document.getElementById(id) : null;
          if (!now) return;
          now.classList.add('mm-now');
          if (!follow) return;
          if (paged) {
            // The next page slides in; a jump further goes at once.
            const there = pageOf(now);
            if (there !== page) show(there, Math.abs(there - page) === 1);
          } else {
            const box = now.getBoundingClientRect();
            if (box.top < 40 || box.bottom > innerHeight - FOLLOW_BELOW) now.scrollIntoView({block: 'center', behavior: 'smooth'});
          }
        },
        go(fraction) {
          movedAt = 0;
          if (paged) {
            show(Math.round(fraction * (pages - 1)), false, fraction >= 1);
            // The end stays the end when the pages are counted again after loading.
            if (fraction >= 1) anchor = document.getElementById('mm-end') || anchor;
          }
          else scrollTo(0, fraction * Math.max(0, root.scrollHeight - innerHeight));
        },
        goTo(id) {
          movedAt = 0;
          const target = document.getElementById(id);
          if (!target) return;
          if (paged) show(pageOf(target), false); else target.scrollIntoView({block: 'start'});
        },
        settle: resettle,
        offset: offsetOnShow,
        goOffset(offset) {
          movedAt = 0;
          const words = rangeAt(offset);
          if (!words) return;
          if (paged) {
            anchor = words;
            show(pageOf(words), false, true);
          } else {
            const box = boxOf(words);
            if (box) scrollTo(0, scrollY + box.top - 8);
          }
        },
        // Whether the words at an offset are off the page on show.
        away(offset) {
          const box = boxOf(rangeAt(offset));
          if (!box) return false;
          return paged ? pageAt(box.left) !== page : box.top < 0 || box.top >= innerHeight;
        },
        place() {
          if (paged) return pages > 1 ? page / (pages - 1) : 0;
          const room = root.scrollHeight - innerHeight;
          return room > 0 ? Math.min(1, Math.max(0, scrollY / room)) : 0;
        },
      };
      addEventListener('scroll', () => {
        if (paged) {
          // Under the fingers, the page in view is the one counted.
          const n = clamp(Math.round(scrollX / width()));
          if (!gliding && n !== page) { page = n; report(); }
          clearTimeout(resting);
          resting = setTimeout(rest, 150);
        }
        clearTimeout(timer);
        timer = setTimeout(() => post({place: mm.place(), moved: Date.now() - movedAt < 2000}), 300);
      }, {passive: true});
      addEventListener('resize', resettle);
      addEventListener('load', settle);     // At once: the place asked for at didFinish needs the styled page count.
      document.fonts?.ready.then(resettle);
      // The keyboard turns pages: the arrows, Page Up and Down, and Space. At once: a key pressed hundreds of times a
      // book never waits for a slide.
      addEventListener('keydown', event => {
        if (!paged || event.metaKey || event.ctrlKey || event.altKey) return;
        const step = {ArrowRight: 1, ArrowDown: 1, PageDown: 1, ArrowLeft: -1, ArrowUp: -1, PageUp: -1}[event.key]
          ?? (event.key === ' ' ? (event.shiftKey ? -1 : 1) : 0);
        if (!step) return;
        event.preventDefault();
        mm.turn(step, false);
      });
      // With Slide, two fingers sideways on a trackpad move the pages with them, and they snap to a page as the fingers
      // let go, with the system's own scrolling. Pulled on past the chapter's first or last page by a swipe that began
      // there, the next or previous chapter slides in once the fingers let go; short of that the page springs back.
      // A turn of a mouse's wheel, or a swipe up or down, turns one page, however long it runs on. What runs on from a
      // swipe that turned into this chapter turns nothing more.
      let wheelAt = 0, quietUntil = Date.now() + 500, edge = 0, pull = 0, pulling = null;
      addEventListener('wheel', event => {
        if (!paged) return;
        const at = Date.now(), fresh = at - wheelAt > 160;
        wheelAt = at;
        if (at < quietUntil) {
          quietUntil = at + 160;
          if (event.cancelable) event.preventDefault();
          return;
        }
        if (slides && Math.abs(event.deltaX) >= Math.abs(event.deltaY)) {
          const way = Math.sign(event.deltaX);
          if (fresh) {
            edge = way > 0 && page >= pages - 1 ? 1 : way < 0 && page <= 0 ? -1 : 0;
            pull = 0;
          }
          clearTimeout(pulling);
          if (!edge) return;
          pull += event.deltaX * edge;
          if (pull > 60) pulling = setTimeout(() => { const step = edge; edge = 0; pull = 0; mm.turn(step); }, 140);
          return;
        }
        event.preventDefault();
        if (wheelLock !== null) {
          clearTimeout(wheelLock);
          wheelLock = setTimeout(() => { wheelLock = null; }, 200);
          return;
        }
        const along = Math.abs(event.deltaX) > Math.abs(event.deltaY) ? event.deltaX : event.deltaY;
        if (Math.abs(along) < 4) return;
        mm.turn(Math.sign(along));
        wheelLock = setTimeout(() => { wheelLock = null; }, 200);
      }, {passive: false});
      addEventListener('click', event => {
        for (let node = event.target; node && node !== root; node = node.parentElement) {
          if (node.localName === 'a' && node.hasAttribute('href')) return;     // Lower case in an XHTML chapter too.
        }
        // A tap near either edge turns the page, as in Apple's Books.
        if (paged && EDGE_TAPS && (event.clientX < innerWidth * 0.2 || event.clientX > innerWidth * 0.8)) {
          mm.turn(event.clientX < innerWidth / 2 ? -1 : 1);
          return;
        }
        if (!root.classList.contains('mm-listening')) return;
        for (let node = event.target; node && node !== root; node = node.parentElement) {
          if (node.id && said.has(node.id)) { post({sentence: node.id}); return; }
        }
      });
    })();
    """#
}

/// Loads only the book's own files, opens web links in the browser, and passes the page's messages on.
private final class Pages: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard let url = action.request.url else { return .cancel }
        if Reader.shared.inBook(url) != nil || url.absoluteString == "about:blank" { return .allow }
        if action.navigationType == .linkActivated, ["http", "https", "mailto"].contains(url.scheme ?? "") {
            NSWorkspace.shared.open(url)
        }
        return .cancel
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        Reader.shared.loaded(webView.url)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) {
        Reader.shared.failedToLoad()
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) {
        Reader.shared.failedToLoad()
    }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        Reader.shared.heard(message.body)
    }
}

/// The page, and for a turn into another chapter, pictures of the pages either side of it: one of the page turned from,
/// held over it while the new chapter loads and draws under it, then one of the new page, which slides in as the old one
/// slides away, as pages slide within a chapter. Pictures both, so the slide never waits on when the page shows what it
/// drew, and the page itself never moves. A spring with no bounce (Apple's fluid-interface springs, as Emil Kowalski's
/// apple-design skill puts them); under Reduce Motion the old picture fades instead. Nothing waits for it: another turn
/// ends it where it was going.
final class Stage: NSView {
    let page: WKWebView
    private var picture: NSImageView?
    private var incoming: NSImageView?
    private var direction = 1
    private var fades = false
    private var isRevealing = false
    private var isMoving = false
    private var deadline: DispatchWorkItem?
    private var size = NSSize.zero
    /// What goes on once the picture is up: the new chapter's load.
    private var afterPicture: (() -> Void)?
    /// Counts the slides, so one that was cut short doesn't end the next.
    private var turns = 0

    init(page: WKWebView) {
        self.page = page
        super.init(frame: .zero)
        wantsLayer = true
        layer?.masksToBounds = true
        addSubview(page)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layout() {
        super.layout()
        // A new size ends a turn under way.
        if bounds.size != size {
            size = bounds.size
            finish()
        }
        page.frame = bounds
    }

    /// A picture of the page is up, waiting for the new page to be drawn.
    var isWaiting: Bool { picture != nil && !isMoving && !isRevealing }
    /// The pictures are sliding.
    var isSliding: Bool { isMoving }

    /// Takes a picture of the page as it is now and holds it over it, then goes on: `then` loads the new chapter under
    /// it. `direction` is 1 on, -1 back. A picture that takes too long isn't waited for.
    func cover(direction: Int, fades: Bool, then go: @escaping () -> Void) {
        finish()
        guard window != nil, bounds.width > 0 else { return go() }
        afterPicture = go
        let late = DispatchWorkItem { [weak self] in self?.goOn() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: late)
        let configuration = WKSnapshotConfiguration()
        configuration.afterScreenUpdates = false
        page.takeSnapshot(with: configuration) { [weak self] image, _ in
            late.cancel()
            guard let self, self.afterPicture != nil else { return }
            if let image {
                let view = self.pictureView(image)
                self.addSubview(view, positioned: .above, relativeTo: nil)
                (self.picture, self.direction, self.fades) = (view, direction, fades)
                // Never stuck: a chapter that doesn't draw in time shows as it is.
                let deadline = DispatchWorkItem { [weak self] in self?.slide(to: nil) }
                self.deadline = deadline
                DispatchQueue.main.asyncAfter(deadline: .now() + 4, execute: deadline)
            }
            self.goOn()
        }
    }

    private func pictureView(_ image: NSImage) -> NSImageView {
        let view = NSImageView(frame: bounds)
        view.image = image
        view.imageScaling = .scaleAxesIndependently
        view.wantsLayer = true
        return view
    }

    /// The new chapter loads, once, with or without a picture over the page.
    private func goOn() {
        let go = afterPicture
        afterPicture = nil
        go?()
    }

    /// The new page is drawn: a picture of it, as it shows on screen, then the slide.
    func reveal() {
        guard isWaiting else { return }
        isRevealing = true
        let configuration = WKSnapshotConfiguration()
        configuration.afterScreenUpdates = true
        page.takeSnapshot(with: configuration) { [weak self] image, _ in
            guard let self, self.isRevealing else { return }
            self.slide(to: image)
        }
    }

    /// The picture of the old page slides away as the new one's slides in, or, under Reduce Motion or without a picture
    /// of the new page, fades over the page.
    private func slide(to image: NSImage?) {
        deadline?.cancel()
        deadline = nil
        isRevealing = false
        guard let cover = picture, !isMoving else { return }
        isMoving = true
        turns += 1
        let turn = turns, width = bounds.width, step = CGFloat(direction)
        let arriving = image.map { image in
            let view = pictureView(image)
            addSubview(view, positioned: .below, relativeTo: cover)
            return view
        }
        incoming = arriving
        var duration = 0.2
        if fades || arriving == nil {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = duration
                context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                cover.animator().alphaValue = 0
            }
        } else {
            // Critically damped, settling in about 0.35 s to the eye.
            let response = 0.35
            func spring(_ from: CGFloat, _ to: CGFloat) -> CASpringAnimation {
                let animation = CASpringAnimation(keyPath: "transform.translation.x")
                animation.mass = 1
                animation.stiffness = pow(2 * .pi / response, 2)
                animation.damping = 4 * .pi / response
                (animation.fromValue, animation.toValue) = (from, to)
                animation.duration = animation.settlingDuration
                animation.fillMode = .forwards
                animation.isRemovedOnCompletion = false
                return animation
            }
            let away = spring(0, -step * width), into = spring(step * width, 0)
            cover.layer?.add(away, forKey: "turn")
            arriving?.layer?.add(into, forKey: "turn")
            // Gone once the slide is within a pixel or so, so the page under it takes clicks again.
            duration = min(away.duration, 0.5)
        }
        let end = DispatchWorkItem { [weak self] in self?.moved(turn) }
        DispatchQueue.main.asyncAfter(deadline: .now() + duration + 0.02, execute: end)
    }

    /// The slide is over: the pictures go, unless another turn took their place.
    private func moved(_ turn: Int) {
        guard turn == turns, isMoving else { return }
        clear()
    }

    private func clear() {
        for view in [picture, incoming].compactMap(\.self) {
            view.layer?.removeAllAnimations()
            view.removeFromSuperview()
        }
        (picture, incoming, isMoving, isRevealing) = (nil, nil, false, false)
    }

    /// Ends a turn at once where it was going: the new chapter loads now, or with `dropping`, as another book opens or
    /// the window closes, never.
    func finish(dropping: Bool = false) {
        deadline?.cancel()
        deadline = nil
        if dropping { afterPicture = nil } else { goOn() }
        clear()
    }
}

/// The reader window, kept as quiet as Apple's Books keeps it: the book's text, with arrows at its sides on hover, its
/// contents and look in the toolbar, and the audiobook's controls only while it plays under the text.
struct ReaderWindow: View {
    private var reader: Reader { .shared }
    private var player: Player { .shared }
    @State private var showsLook = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var look: [String] {
        let values = Preferences.shared.values
        return [values.readerTheme, values.readerTypeface, "\(values.readerZoom)", "\(values.readerScrolls)", values.readerPageTurn]
    }
    /// The audiobook plays under the text, or is starting to, or didn't start.
    private var isListening: Bool {
        guard let audio = reader.book?.audio, reader.readAlong == .ready else { return false }
        return player.playback?.id == audio || player.seat == .reader && (player.isStarting || player.failure != nil)
    }

    var body: some View {
        Group {
            if let failure = reader.failure {
                ContentUnavailableView {
                    Label("Didn’t Open", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(failure)
                } actions: {
                    Button("Try Again") { Task { await reader.retry() } }
                }
            } else {
                BookPage()
                    .overlay { if reader.isLoading { ProgressView().controlSize(.large) } }
                    // Arrows in the margins, shown as the pointer comes near, as Apple's Books has them.
                    .overlay {
                        if !reader.scrolls, !reader.isLoading {
                            HStack(spacing: 0) {
                                TurnArrow(step: -1)
                                Spacer(minLength: 0)
                                TurnArrow(step: 1)
                            }
                        }
                    }
                    // Where the person is in the chapter, in the room under the text, as
                    // Apple's Books counts its pages.
                    .overlay(alignment: .bottom) {
                        if !reader.scrolls, reader.pageCount > 1, !reader.isLoading {
                            Text("\(reader.pageIndex + 1) of \(reader.pageCount)")
                                .font(.caption)
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                                .padding(.bottom, 16)
                                .allowsHitTesting(false)
                                .accessibilityLabel("Page \(reader.pageIndex + 1) of \(reader.pageCount) in this chapter")
                        }
                    }
                    // Above the page, which settles below it with the same words at its start, so it covers none of them.
                    .safeAreaInset(edge: .top, spacing: 0) {
                        if let arrival = reader.arrival { ArrivalBanner(arrival: arrival).padding(.top, 12).padding(.bottom, 4) }
                    }
                    .animation(Motion.appear, value: reader.arrival?.at)
            }
        }
        .frame(minWidth: 420, minHeight: 360)
        // From the bottom, where it goes back to, and only while it plays.
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if isListening { ListenBar().transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity)) }
        }
        .animation(reduceMotion ? Motion.appear : .spring(duration: 0.35, bounce: 0), value: isListening)
        .preferredColorScheme(reader.colorScheme)
        // Sepia tints the whole window, its toolbar too, as Apple's Books does.
        .toolbarBackground(Swatch.sepia, for: .windowToolbar)
        .toolbarBackgroundVisibility(reader.theme == .sepia ? .visible : .hidden, for: .windowToolbar)
        .navigationTitle(reader.book?.title ?? "")
        .navigationSubtitle(reader.chapter.map { reader.toc[$0].title } ?? "")
        .toolbar {
            if !reader.toc.isEmpty {
                Menu {
                    Picker("Contents", selection: Binding(get: { reader.chapter }, set: { index in
                        if let index { reader.go(to: reader.toc[index].href) }
                    })) {
                        ForEach(Array(reader.toc.enumerated()), id: \.offset) { index, entry in
                            Text(String(repeating: "    ", count: entry.level) + entry.title).tag(Optional(index))
                        }
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                } label: {
                    Label("Contents", systemImage: "list.bullet")
                }
            }
            // Listen Along, once the audiobook is matched to the text: on while it plays under the text.
            if reader.book?.audio != nil, let state = reader.readAlong, [.ready, .aligning, .failed].contains(state) {
                if state == .failed {
                    // Its own symbol, so it never looks ready; the menu says what happened, as the iPhone's does.
                    Menu {
                        Section("The audiobook couldn’t be matched to the text.") {
                            Button("Match the Audiobook Again", systemImage: "arrow.clockwise") {
                                Task { await reader.checkReadAlong(start: "again") }
                            }
                        }
                    } label: {
                        Label("Listen Along", systemImage: "waveform.badge.exclamationmark")
                    }
                    .help("The audiobook couldn’t be matched to the text")
                } else {
                    Toggle(isOn: Binding(get: { isListening }, set: { on in
                        if on { reader.listen() } else { Task { await player.stop(from: .reader) } }
                    })) {
                        Label("Listen Along", systemImage: "headphones")
                    }
                    .toggleStyle(.button)
                    .disabled(state == .aligning)
                    .help(state == .aligning ? "Matching the audiobook to the text" : isListening ? "Stop Listening" : "Listen Along")
                }
            }
            // The arrow keys, the arrows at the page's sides and two fingers on a trackpad turn pages; ⌘[ and ⌘] are in
            // the View menu.
            Button("Appearance", systemImage: "textformat.size") { showsLook.toggle() }
                .popover(isPresented: $showsLook, arrowEdge: .bottom) { LookPanel() }
        }
        .focusedSceneValue(\.reader, true)
        .onChange(of: look) { reader.lookChanged() }
        .onAppear { Dock.update() }
        .task {
            // "appearance:1" opens the Appearance panel, for screens.
            guard Preview.word("appearance") != nil else { return }
            try? await Task.sleep(for: .seconds(3))
            showsLook = true
        }
        .onDisappear {
            reader.close()
            Dock.update()
        }
    }
}

/// The book opened at another device's newer place, from the KOReader sync server, with the way back.
struct ArrivalBanner: View {
    let arrival: Reader.Arrival

    var body: some View {
        HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Opened at \(arrival.device == "Kindle" ? "your Kindle" : arrival.device)’s place").font(.callout.weight(.semibold))
                Text(([arrival.chapter] + ["read " + arrival.at.formatted(.relative(presentation: .named))]).filter { !$0.isEmpty }
                        .joined(separator: " · "))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            Button("Go Back") { Reader.shared.goBack() }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .frame(maxWidth: 420)
        .background(.regularMaterial, in: .rect(cornerRadius: 12))
        .shadow(color: .black.opacity(0.12), radius: 8, y: 2)
        .padding(.horizontal, 20)
        .transition(.move(edge: .top).combined(with: .opacity))
    }
}

/// Text size, the page's colours and the typeface, laid out as Apple's Books lays them out.
private struct LookPanel: View {
    private var reader: Reader { .shared }

    var body: some View {
        VStack(spacing: 14) {
            HStack(spacing: 0) {
                size("Smaller", points: 13, by: -0.1).disabled(reader.zoom <= Reader.smallest)
                Divider().frame(height: 20)
                size("Larger", points: 21, by: 0.1).disabled(reader.zoom >= Reader.largest)
            }
            .background(.quaternary.opacity(0.6), in: .rect(cornerRadius: 8))
            HStack(spacing: 14) {
                ForEach(Reader.Theme.allCases) { theme in
                    Button { reader.choose(theme) } label: { Swatch(theme: theme, isChosen: reader.theme == theme) }
                        .buttonStyle(.plain)
                        .help(theme.name)
                        .accessibilityLabel(theme.name)
                        .accessibilityAddTraits(reader.theme == theme ? .isSelected : [])
                }
            }
            Divider()
            VStack(spacing: 0) {
                ForEach(Reader.typefaces) { typeface in
                    Button { reader.choose(typeface) } label: {
                        HStack {
                            Text(typeface.name).font(typeface.css.isEmpty ? .system(size: 14) : .custom(typeface.css.face, size: 15))
                            Spacer()
                            Image(systemName: "checkmark").foregroundStyle(.tint).opacity(reader.typeface == typeface.name ? 1 : 0)
                                .accessibilityHidden(true)
                        }
                        .padding(.horizontal, 8)
                        .frame(height: 28)
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(reader.typeface == typeface.name ? .isSelected : [])
                }
            }
            Divider()
            // As Apple's Books names it: pages slide under the fingers, turn at once, or one long scroll per chapter.
            Picker("Page Turning", selection: Preferences.pageTurning) {
                Text("Slide").tag("slide")
                Text("None").tag("none")
                Text("Scroll").tag("scroll")
            }
            .pickerStyle(.menu)
            .controlSize(.small)
            .padding(.horizontal, 8)
        }
        .padding(14)
        .frame(width: 240)
    }

    private func size(_ name: String, points: CGFloat, by step: Double) -> some View {
        Button { reader.resize(by: step) } label: {
            Text("A").font(.system(size: points)).frame(maxWidth: .infinity, minHeight: 34).contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(name)
    }
}

/// A theme's colours, in a circle, ringed when chosen. Automatic is half each.
struct Swatch: View {
    let theme: Reader.Theme
    let isChosen: Bool
    static let white = Color.white, sepia = Color(red: 248 / 255, green: 241 / 255, blue: 227 / 255)
    static let night = Color(white: 0.12)

    var body: some View {
        Circle()
            .fill(fill)
            .overlay { Circle().strokeBorder(.primary.opacity(0.25)) }
            .frame(width: 30, height: 30)
            .padding(3)
            .overlay { Circle().strokeBorder(isChosen ? Color.accentColor : .clear, lineWidth: 2) }
    }

    private var fill: AnyShapeStyle {
        switch theme {
        case .automatic: AnyShapeStyle(LinearGradient(stops: [.init(color: Self.white, location: 0.5), .init(color: Self.night, location: 0.5)],
                                                      startPoint: .topLeading, endPoint: .bottomTrailing))
        case .white: AnyShapeStyle(Self.white)
        case .sepia: AnyShapeStyle(Self.sepia)
        case .night: AnyShapeStyle(Self.night)
        }
    }
}

extension String {
    /// The first family in a CSS font list, as a font's name.
    var face: String { split(separator: ",").first.map { $0.trimmingCharacters(in: CharacterSet(charactersIn: " '")) } ?? self }
}

private struct BookPage: NSViewRepresentable {
    func makeNSView(context: Context) -> Stage { Reader.shared.stage }
    func updateNSView(_ view: Stage, context: Context) {}
}

/// An arrow in the page's margin that turns a page, shown while the pointer is near it.
private struct TurnArrow: View {
    let step: Int
    @State private var isNear = false
    private var reader: Reader { .shared }

    var body: some View {
        let can = step < 0 ? reader.canTurnBack : reader.canTurnOn, name = step < 0 ? "Previous Page" : "Next Page"
        Button { reader.step(step) } label: {
            Image(systemName: step < 0 ? "chevron.left" : "chevron.right")
                .font(.title2.weight(.medium))
                .foregroundStyle(.secondary)
                .opacity(isNear && can ? 1 : 0)
                .frame(width: 44)
                .frame(maxHeight: .infinity)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .disabled(!can)
        .onHover { near in withAnimation(Motion.hover) { isNear = near } }
        .help(name)
        .accessibilityLabel(name)
    }
}

/// The audiobook's controls, while it plays under the text: Listen Along in the toolbar starts it.
private struct ListenBar: View {
    private var reader: Reader { .shared }
    private var player: Player { .shared }

    var body: some View {
        if let audio = reader.book?.audio {
            HStack(spacing: 10) {
                if player.playback?.id != audio, player.seat == .reader, let failure = player.failure {
                    Text(failure).foregroundStyle(.secondary)
                    Button("Try Again") { Task { await player.retry() } }
                } else {
                    ListeningControls(playback: player.playback?.id == audio ? player.playback : nil, isCompact: true).padding(.horizontal, 20)
                }
            }
            .frame(maxWidth: .infinity, minHeight: 60)
            .background(reader.theme == .sepia ? AnyShapeStyle(Swatch.sepia) : AnyShapeStyle(.bar))
        }
    }
}

/// Opens the reader on a book.
struct ReadButton: View {
    let book: Reader.Book
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button("Read", systemImage: "book") {
            openWindow(id: "reader")
            Task { await Reader.shared.open(book) }
        }
    }
}
