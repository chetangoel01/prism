import SwiftUI
import WebKit

/// The helper's `ebook` reply: a book's files, unless this phone has them already, its reading order and its contents.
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

/// The book in the reader, as the Mac's Reader. A book with its audiobook matched to it can be read along with: the
/// sentence being read is marked, and a tap on a sentence moves the audiobook there.
@Observable final class Reader {
    static let shared = Reader()

    struct Book: Hashable, Identifiable {
        let ebook: String
        /// Its audiobook in Audiobookshelf, if it has one, and its cover.
        let audio: String?
        let title: String
        let picture: String?
        var id: String { ebook }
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
    /// The controls over the page, shown by a tap in its middle and hidden again by a tap or a turn, as in Apple's Books.
    var showsControls = false
    /// How far through the chapter the place on show is, 0 to 1, as the page last said; for Scrolling View.
    private(set) var placeInChapter = 0.0
    /// The ebooks downloaded to this phone, which open without the server, by their IDs in Audiobookshelf; and those
    /// downloading.
    private(set) var kept: Set<String> = Set((try? FileManager.default.contentsOfDirectory(atPath: Reader.keptRoot.path)) ?? [])
    private(set) var keeping: Set<String> = []

    let page: WKWebView
    /// The page, and over it for a turn into another chapter, a picture of the page turned from.
    let stage: Stage
    @ObservationIgnored private let pages = Pages()
    /// With None, a swipe turns the page at once; with Slide, the page itself follows the finger.
    @ObservationIgnored private var swipes: [UISwipeGestureRecognizer] = []
    /// The size of each file of the book, in its reading order, for how far through the book a place is.
    @ObservationIgnored private var sizes: [Double] = []
    /// Room the text keeps clear of, in points: the screen's edges, and above and below, the controls'.
    @ObservationIgnored private var room = UIEdgeInsets(top: 100, left: 0, bottom: 80, right: 0)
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

    private static let cache = URL.cachesDirectory.appending(path: "Books", directoryHint: .isDirectory)
    /// Downloaded ebooks: kept with the downloads, which iOS doesn't clear as it can Caches.
    private static let keptRoot = Downloaded.root.appending(path: "Books", directoryHint: .isDirectory)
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
        page.isOpaque = false
        configuration.userContentController.add(pages, contentWorld: .defaultClient, name: "reader")
        // In pages, the page's own scrolling turns them, a page wide at a time: it follows the finger, keeps its speed
        // when let go, and can be caught mid-turn, as Apple's Books' Slide does. With None, a swipe turns at once.
        page.scrollView.delegate = pages
        for direction in [UISwipeGestureRecognizer.Direction.left, .right] {
            let swipe = UISwipeGestureRecognizer(target: pages, action: #selector(Pages.swiped(_:)))
            swipe.direction = direction
            swipe.delegate = pages
            page.addGestureRecognizer(swipe)
            swipes.append(swipe)
        }
        scrolling()
        restyle()
    }

    /// Opens a book where the person left it, or at the sentence read at `time` in its audiobook, and keeps the
    /// sentence being read marked while its audiobook plays.
    func open(_ book: Book, at time: Double? = nil) async {
        follow()
        jump = time
        // As set now, perhaps in Settings or on another device since the last book.
        if page.pageZoom != zoom { page.pageZoom = zoom }
        showsControls = Preview.word("controls") != nil
        stage.finish(dropping: true)
        scrolling()
        restyle()
        guard self.book != book || failure != nil || folder == nil else {
            await checkReadAlong(start: "new")
            if let place = readingAlongPlace() { show(place.0, at: place.1) }
            return
        }
        self.book = book
        (spine, toc, failure, readAlong, shown, isLoading) = ([], [], nil, nil, nil, true)
        (sentences, ids, spoken, folder, pending) = ([], [:], nil, nil, nil)
        (arrival, goesBackTo, hasMoved, movesNext, goesBack) = (nil, nil, false, false, false)
        (sizes, placeInChapter, pageIndex, pageCount) = ([], 0, 0, 1)
        page.loadHTMLString("", baseURL: nil)
        syncCheck?.cancel()
        Task { await Self.sendUnsent() }
        if time == nil { syncCheck = Task { await checkSyncPlace(book) } }
        // For Read Along, the times first, so the first page shown is the one being read.
        if time != nil { await checkReadAlong(start: "new") }
        await load(at: readingAlongPlace() ?? savedPlace(book))
        if time == nil { await checkReadAlong(start: "new") }
    }

    /// Read Along, from a book's page or Now Playing: the text opens at the sentence the audiobook is at, or is to
    /// resume from, and the audiobook plays on from there under the text.
    func readAlong(_ book: Book, from time: Double) async {
        guard let audio = book.audio else { return await open(book) }
        let player = Player.shared
        if player.book?.id == audio {
            await open(book, at: player.playback == nil ? time : player.position)
        } else {
            Task { await player.play(.book(audio, picture: book.picture), fromStart: false, inReader: true) }
            await open(book, at: time)
        }
    }

    /// Where Read Along opens: the sentence at its place in the audiobook, or where the audiobook is now if it plays.
    /// Once, when the times are here.
    private func readingAlongPlace() -> (String, Place)? {
        guard let at = jump, let audio = book?.audio, !sentences.isEmpty else { return nil }
        jump = nil
        let player = Player.shared
        let time = player.playback?.id == audio ? player.position : at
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

    /// The reader closed. Its audiobook plays on, behind the mini player. The person's place goes
    /// to the KOReader sync server now.
    func close() {
        save()
        stage.finish(dropping: true)
        showsControls = false
        tasks.forEach { $0.cancel() }
        tasks = []
        syncCheck?.cancel()
        arrival = nil
        if let syncSoon {
            syncSoon.cancel()
            self.syncSoon = nil
            Task { await Self.sendUnsent() }
        }
    }

    /// The app is going to the background, where it is soon suspended: the person's place goes
    /// to the KOReader sync server now.
    func wentToBackground() {
        guard let syncSoon else { return }
        syncSoon.cancel()
        self.syncSoon = nil
        let task = UIApplication.shared.beginBackgroundTask(withName: "Send the place")
        Task {
            await Self.sendUnsent()
            UIApplication.shared.endBackgroundTask(task)
        }
    }

    /// The book's files, fetched only when this phone doesn't have these, then the file to show. A downloaded one
    /// opens without asking the server.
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
            sizes = reply.spine.map { doc in
                Double((try? folder.appending(path: doc).resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
            }
            if let place, spine.contains(place.0) {
                show(place.0, at: place.1)
            } else if let first = spine.first {
                show(first, at: .fraction(0))
            }
        } catch where !(error is CancellationError) {
            if self.book == book { (failure, isLoading) = (error.localizedDescription, false) }
        } catch {}
    }

    /// Downloads an ebook to this phone, as a book's Download does: its files, and its contents beside them, and its
    /// read-along times when it has an audiobook, which Helper.call remembers, so Listen
    /// Along works without the server.
    func keep(_ ebook: String, audio: String?, title: String) async {
        guard keeping.insert(ebook).inserted else { return }
        defer { keeping.remove(ebook) }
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
        hideControls()
        show(doc, at: fragment.isEmpty ? .fraction(0) : .fragment(fragment))
    }

    /// The next or previous chapter, from its start, or from its last page when turning back a page. With Slide, the
    /// page turned from slides away as the new chapter's slides in, once it is drawn, keeping the finger's speed.
    func turn(by step: Int, toEnd: Bool = false, animated: Bool = true, speed: CGFloat = 0) {
        guard let shown, let index = spine.firstIndex(of: shown), spine.indices.contains(index + step) else { return }
        movesNext = true
        hideControls()
        let doc = spine[index + step], place = Place.fraction(toEnd ? 1 : 0)
        guard animated, slides else {
            stage.finish()
            return show(doc, at: place)
        }
        stage.cover(direction: step, speed: speed, fades: UIAccessibility.isReduceMotionEnabled) { [weak self] in
            guard let self, self.shown == shown else { return }
            self.show(doc, at: place)
        }
    }

    /// A page, on into the next chapter at the last one; a chapter while scrolling.
    func step(_ step: Int) {
        if scrolls { turn(by: step) } else { run("mm.turn(\(step))") }
    }

    /// A page the page's script asked to slide to, as a tap at an edge, Read Along or the preview turns one: the
    /// page's own scrolling slides it, as a swipe does. Under Reduce Motion, the new page fades in instead.
    private func slide(to target: Int) {
        let scroller = page.scrollView
        let x = CGFloat(target) * scroller.bounds.width
        hideControls()
        guard abs(scroller.contentOffset.x - x) > 0.5 else { return run("mm.settled(\(target))") }
        if UIAccessibility.isReduceMotionEnabled {
            stage.cover(direction: 0, fades: true) { [weak self] in
                self?.run("mm.jump(\(target))")
                self?.revealWhenDrawn()
            }
        } else {
            scroller.setContentOffset(CGPoint(x: x, y: 0), animated: true)
        }
    }

    /// The page stopped where a swipe or a slide left it: the page on show is the one in view.
    fileprivate func settled(_ scroller: UIScrollView) {
        guard !scrolls, scroller.bounds.width > 0 else { return }
        let target = Int((scroller.contentOffset.x / scroller.bounds.width).rounded())
        run("mm.settled(\(max(0, target)))")
    }

    /// A swipe let go past the chapter's first or last page, far enough or fast enough: the next or previous chapter.
    /// Short of that the page springs back, as the system's scrolling has it.
    fileprivate func released(_ scroller: UIScrollView, velocity: CGPoint) {
        guard slides, scroller.bounds.width > 0 else { return }
        let width = scroller.bounds.width, end = max(0, scroller.contentSize.width - width), x = scroller.contentOffset.x
        let pull = x > end + 0.5 ? x - end : x < -0.5 ? x : 0
        let speed = velocity.x * 1000     // Points a second.
        guard pull != 0, abs(pull) > width * 0.12 || abs(pull) > 8 && abs(speed) > 300 && (speed > 0) == (pull > 0) else { return }
        let step = pull > 0 ? 1 : -1
        guard step > 0 ? canTurnOn : canTurnBack else { return }
        turn(by: step, toEnd: step < 0, speed: abs(speed))
    }

    /// Once the page asked for is drawn, the picture over it goes, and the book's first page, the spinner over it.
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

    func toggleControls() { showsControls.toggle() }

    func hideControls() { if showsControls { showsControls = false } }

    /// The room the screen leaves the text, in points: its edges, and the room above and below for the controls and
    /// for the audiobook's while it plays under the text. The page settles to it with the same words at its start.
    func make(room: UIEdgeInsets) {
        guard room != self.room else { return }
        self.room = room
        restyle()
    }

    /// For tests/phone-screens.py: "scrolls:1" turns Scrolling View on and "page:3" turns on to the third page. For
    /// tests/reader-turns.py's recordings, "end:1" goes to the chapter's last page first, and "turns:4" then turns four
    /// more, slowly, so each slide can be seen whole (into the next chapter, after "end:1").
    func turnForPreview() async {
        choose(scrolls: Preview.word("scrolls") != nil)     // Each shot sets it, so none carries over to the next.
        let number = Preview.number("page") ?? 1, turns = Preview.number("turns") ?? 0
        guard number > 1 || turns > 0 || Preview.word("end") != nil else { return }
        // Once the chapter is on show: a turn sent before goes nowhere.
        for _ in 0..<100 where isLoading || shown == nil || page.isLoading { try? await Task.sleep(for: .milliseconds(100)) }
        try? await Task.sleep(for: .milliseconds(500))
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

    fileprivate func swiped(_ step: Int) {
        if !scrolls, pageTurn == .none { run("mm.turn(\(step), false)") }
    }

    /// How far through the book the place on show is, by the size of its files: 0 at its start, 1 at its end.
    var location: Double {
        guard let shown, let index = spine.firstIndex(of: shown), sizes.count == spine.count else { return 0 }
        let total = sizes.reduce(0, +)
        guard total > 0 else { return 0 }
        let within = scrolls ? placeInChapter : pageCount > 1 ? Double(pageIndex) / Double(pageCount - 1) : 0
        return min(max((sizes[..<index].reduce(0, +) + within * sizes[index]) / total, 0), 1)
    }

    /// The file and the fraction through it at a place in the book, as `location` counts.
    private func spot(at location: Double) -> (index: Int, fraction: Double)? {
        guard sizes.count == spine.count, !spine.isEmpty else { return nil }
        let total = sizes.reduce(0, +), target = min(max(location, 0), 1) * total
        var before = 0.0
        for (index, size) in sizes.enumerated() {
            if target <= before + size || index == sizes.count - 1 {
                return (index, size > 0 ? min(max((target - before) / size, 0), 1) : 0)
            }
            before += size
        }
        return nil
    }

    /// The scrubber let go: the place there.
    func go(toLocation location: Double) {
        guard let place = spot(at: location) else { return }
        movesNext = true
        show(spine[place.index], at: .fraction(place.fraction))
    }

    /// The contents entry at a place in the book, as the scrubber names it while it moves.
    func chapterTitle(atLocation location: Double) -> String? {
        guard let place = spot(at: location) else { return nil }
        return chapter(at: place.index).map { toc[$0].title }
    }

    /// Pages left in the chapter after the one on show.
    var pagesLeft: Int { max(0, pageCount - pageIndex - 1) }

    var canTurnBack: Bool { shown.flatMap(spine.firstIndex) ?? 0 > 0 || !scrolls && pageIndex > 0 }
    var canTurnOn: Bool { shown.flatMap(spine.firstIndex).map { $0 < spine.count - 1 } ?? false || !scrolls && pageIndex < pageCount - 1 }

    /// The contents entry the person is in: the last one at or before the file on show.
    var chapter: Int? {
        guard let shown, let at = spine.firstIndex(of: shown) else { return nil }
        return chapter(at: at)
    }

    private func chapter(at index: Int) -> Int? {
        toc.indices.last { spine.firstIndex(of: Self.split(toc[$0].href).0).map { $0 <= index } ?? false }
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

    /// From the page: where the person is, or a sentence tapped.
    fileprivate func heard(_ message: Any) {
        guard let message = message as? [String: Any] else { return }
        if let step = message["edge"] as? Int {
            turn(by: step, toEnd: step < 0, animated: message["animated"] as? Bool ?? true)
        } else if let target = message["slide"] as? Int {
            slide(to: target)
        } else if message["tap"] != nil {
            toggleControls()
        } else if let numbers = message["pages"] as? [NSNumber], numbers.count == 2 {
            // Turned again while a chapter still slides in: that slide ends where it was going, so this turn shows.
            if stage.isSliding, numbers[0].intValue != pageIndex { stage.finish() }
            (pageIndex, pageCount) = (numbers[0].intValue, max(1, numbers[1].intValue))
        } else if let place = message["place"] as? Double {
            placeInChapter = place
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

    /// Plays the audiobook from where the person left it, under the text rather than behind Now Playing.
    func listen() {
        guard let book, let audio = book.audio else { return }
        Task { await Player.shared.play(.book(audio, picture: book.picture), fromStart: false, inReader: true) }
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
        let player = Player.shared
        let playing = book?.audio != nil && player.playback?.id == book?.audio
        if playing != isListening {
            isListening = playing
            run("mm.listening(\(playing))")
        }
        guard playing, !sentences.isEmpty else { return }
        let time = player.position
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
            // The next chapter slides in, as a page turned by a swipe does.
            if slides, let at = shown.flatMap(spine.firstIndex), spine.firstIndex(of: found.doc) == at + 1 {
                let from = shown
                stage.cover(direction: 1, fades: UIAccessibility.isReduceMotionEnabled) { [weak self] in
                    guard let self, self.shown == from else { return }
                    self.show(found.doc, at: .sentence)
                }
            } else {
                show(found.doc, at: .sentence)
            }
        }
    }

    // MARK: How the text looks

    /// The page's colours, as Apple's Books offers them. Automatic follows the phone's appearance.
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

    /// How pages turn, as Apple's Books' Page Turning offers: sliding with the finger, or at once.
    enum PageTurn: String, CaseIterable, Identifiable {
        case slide, none
        var id: Self { self }
        var name: String { rawValue.capitalized }
    }
    var pageTurn: PageTurn { PageTurn(rawValue: Preferences.shared.values.readerPageTurn) ?? .slide }
    /// Whether pages slide: with the finger, and when a tap or Read Along turns one.
    var slides: Bool { !scrolls && pageTurn == .slide }

    /// Light or dark for the whole reader, as Apple's Books darkens it at night; Automatic leaves it to the phone.
    var colorScheme: ColorScheme? {
        switch theme {
        case .automatic: nil
        case .night: .dark
        case .white, .sepia: .light
        }
    }

    func resize(by step: Double) {
        let zoom = min(max(((zoom + step) * 10).rounded() / 10, Self.smallest), Self.largest)
        Preferences.shared.change { $0.readerZoom = zoom }
        page.pageZoom = zoom
        restyle()     // The room, in the page's pixels at the new size; it settles.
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
        lookChanged()
    }

    /// The look as the server has it now: changed in Themes & Settings, in Settings or on another device while a book
    /// is open.
    func lookChanged() {
        if page.pageZoom != zoom {
            page.pageZoom = zoom
            run("mm.settle()")
        }
        if scrolls { (pageIndex, pageCount) = (0, 1) }
        stage.finish()
        scrolling()
        restyle()
    }

    /// The page's own scrolling: down a chapter in Scrolling View; across, a page at a time, with Slide; off with None,
    /// where swipes and taps turn pages at once. The page fills the screen and keeps its own room around the text.
    private func scrolling() {
        let scroller = page.scrollView
        scroller.isScrollEnabled = scrolls || slides
        scroller.isPagingEnabled = slides
        scroller.bounces = true
        scroller.alwaysBounceHorizontal = slides
        scroller.alwaysBounceVertical = false
        scroller.isDirectionalLockEnabled = true
        scroller.showsHorizontalScrollIndicator = false
        scroller.showsVerticalScrollIndicator = scrolls
        scroller.decelerationRate = slides ? .fast : .normal
        scroller.contentInsetAdjustmentBehavior = .never
        swipes.forEach { $0.isEnabled = !scrolls && pageTurn == .none }
    }

    /// The theme and typeface, on the page on show and, with the reader's script, on every page loaded after, so a
    /// new chapter never shows in the old look first.
    private func restyle() {
        page.underPageBackgroundColor = theme == .sepia ? UIColor(Swatch.sepia) : .systemBackground
        let css = Self.typefaces.first { $0.name == typeface }?.css ?? ""
        // The room in the page's own pixels, which the text size scales.
        let scale = max(page.pageZoom, 0.1), edges = [room.top, room.bottom, room.left, room.right].map { Int(($0 / scale).rounded()) }
        let look = "mm.room(\(edges.map(String.init).joined(separator: ", "))); mm.slides(\(slides)); "
            + "mm.look(\(theme == .sepia), \(Self.json(css))); mm.mode(\(!scrolls))"
        let scripts = page.configuration.userContentController
        scripts.removeAllUserScripts()
        scripts.addUserScript(WKUserScript(source: Self.script + "\n" + look, injectionTime: .atDocumentEnd, forMainFrameOnly: true,
                                           in: .defaultClient))
        run(look)
    }

    /// The person's place in a book, kept on this phone as "file|fraction|offset|time": how far through the file, the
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

    /// Kept on this phone: Audiobookshelf's own reader keeps a place in a form of its own.
    private func savedPlace(_ book: Book) -> (String, Place)? {
        guard let spot = Spot(UserDefaults.standard.string(forKey: "readerPlace." + book.ebook)) else { return nil }
        return (spot.doc, spot.offset.map { .offset($0) } ?? .fraction(spot.fraction))
    }

    /// Keeps the person's place on this phone, and when they moved there themselves, sends it to the KOReader sync
    /// server 10 s later. `stamps` dates the place as the person's without sending it: Go Back.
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
    /// another device read on after this phone's place and it is off the page, with the banner and Go Back. Not once
    /// the person has moved themselves.
    private func checkSyncPlace(_ book: Book) async {
        let local = Spot(UserDefaults.standard.string(forKey: "readerPlace." + book.ebook))
        guard ServerParts.shared.has("koreaderSync"),
              let reply: SyncPlace = try? await Helper.call("bookSyncPlace", ["id": book.ebook, "device": Helper.deviceName], timeout: 15),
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

    /// Back to where this phone was, from the KOReader sync server's place. It is the person's place again here, but
    /// the server keeps the other device's until they move on.
    func goBack() {
        guard let (doc, place) = goesBackTo else { return }
        (arrival, goesBackTo, goesBack) = (nil, nil, true)
        show(doc, at: place)
    }

    /// The KOReader sync server's place in an ebook, for its book's page: nil without the part, or when it has none.
    static func syncPlace(_ ebook: String?) async -> SyncPlace? {
        guard let ebook, ServerParts.shared.has("koreaderSync"),
              let reply: SyncPlace = try? await Helper.call("bookSyncPlace", ["id": ebook, "device": Helper.deviceName], timeout: 15),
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
                                                                                  "device": Helper.deviceName, "audio": parts[3]], timeout: 20)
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
    /// the sentence being read marked, and messages back. As the Mac's, with a phone's margins, taps at the edges to
    /// turn and in the middle for the controls, and pages that slide under the finger with the page's own scrolling.
    private static let script = #"""
    (() => {
      const MARGIN = {side: 22, top: 14, bottom: 26}, FOLLOW_BELOW = 140, EDGE_TAPS = true;
      // The room the screen leaves, set by the app: its edges, and the controls' above and below.
      let room = {top: 0, bottom: 0, left: 0, right: 0}, slides = false;
      // Whether the app is sliding the page itself, to a page already counted, so the count doesn't flicker on the way.
      // A touch takes over.
      let gliding = false;
      addEventListener('touchstart', () => { gliding = false; }, {passive: true, capture: true});
      const meta = document.createElement('meta');
      meta.name = 'viewport';
      meta.content = 'width=device-width, initial-scale=1, maximum-scale=1';
      (document.head || document.documentElement).appendChild(meta);
      const style = document.createElement('style');
      style.textContent = `
        :root { color-scheme: light dark; -webkit-text-size-adjust: 100%; }
        html { background: Canvas; }
        body { max-width: 36em; margin: 0 auto !important; line-height: 1.6;
               padding: calc(var(--mm-room-top, 0px) + 24px) max(22px, calc(var(--mm-room-side, 0px) + 16px))
                        calc(var(--mm-room-bottom, 0px) + 120px) !important; }
        img, svg, video { max-width: 100%; max-height: 90vh; height: auto; object-fit: contain; }
        @media (prefers-color-scheme: dark) {
          html, body { background: #000 !important; color: #e4e4e4 !important; }
          body *:not(img):not(svg):not(image) { color: inherit !important; background-color: transparent !important; }
          a, a * { color: #6cb4ff !important; }
        }
        html.mm-sepia, html.mm-sepia body { background: #f8f1e3 !important; color: #4f321c !important; }
        html.mm-sepia body *:not(img):not(svg):not(image) { color: inherit !important; background-color: transparent !important; }
        html.mm-sepia a, html.mm-sepia a * { color: #8c5a2b !important; }
        html.mm-typeface body, html.mm-typeface body *:not(code):not(pre):not(kbd):not(samp):not(tt) {
          font-family: var(--mm-typeface) !important; }
        html.mm-paged { overflow-x: auto !important; overflow-y: hidden !important; height: 100% !important;
                        min-width: calc(var(--mm-pages, 1) * 100vw) !important; scrollbar-width: none; }
        html.mm-paged body {
          box-sizing: border-box !important; width: 100vw !important; max-width: none !important; height: 100vh !important;
          min-height: 0 !important; margin: 0 !important; padding: var(--mm-top) var(--mm-side) var(--mm-bottom) !important;
          column-count: var(--mm-columns, 1) !important; column-gap: calc(2 * var(--mm-side)) !important;
          column-fill: auto !important; overflow: visible !important; background: transparent !important; }
        html.mm-paged img, html.mm-paged svg, html.mm-paged video {
          max-height: calc(100vh - var(--mm-top) - var(--mm-bottom)) !important; break-inside: avoid; }
        html.mm-paged table, html.mm-paged pre, html.mm-paged figure { max-width: 100% !important; }
        html.mm-paged pre { white-space: pre-wrap !important; }
        html { -webkit-tap-highlight-color: transparent; }
        html.mm-paged body, html.mm-listening .mm-said { cursor: pointer; }
        #mm-end { display: block !important; height: 0 !important; margin: 0 !important; padding: 0 !important; overflow: hidden; }
        html .mm-now { background-color: rgba(255, 204, 0, 0.32) !important; border-radius: 3px;
                       -webkit-box-decoration-break: clone; box-decoration-break: clone; }
      `;
      (document.head || document.documentElement).appendChild(style);
      let said = new Set(), now = null, timer = null;
      // Pages: the chapter laid out in columns one window wide, two side by side in a wide window, and turned by
      // scrolling across. `page` is the window's worth on show, `anchor` the text at its start, so a new size, text
      // size or typeface opens on the same words.
      let paged = false, page = 0, pages = 1, side = MARGIN.side, anchor = null, wheelLock = null;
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
        anchor = wordsAt(side + 2, room.top + MARGIN.top + 2) || anchor;
      }
      // A page at once, its first words read with it in place. `keep` keeps the words it was asked to find instead, so
      // turning a phone back and forth comes back to the same words. With Slide, a smooth turn is the app's: the
      // page's own scrolling slides it, as a swipe does, and its words are read once it stops (settled).
      function show(n, smooth, keep) {
        page = clamp(n);
        if (smooth && slides) {
          gliding = true;
          post({slide: page});
          report();
          return;
        }
        gliding = false;
        scrollTo(page * width(), 0);
        if (!keep) capture();
        report();
      }
      // The columns for the window's size: two side by side when it is wider than tall and each still holds a good
      // line, each no wider than a comfortable one, with margins that grow with the window.
      function settle() {
        if (!paged || !document.body) return;
        const em = parseFloat(getComputedStyle(document.body).fontSize) || 16;
        const least = Math.max(MARGIN.side, Math.max(room.left, room.right) + 16);
        const margin = columns => Math.max(least, Math.round(width() * 0.04), Math.round((width() / columns - 36 * em) / 2));
        const columns = width() > innerHeight && width() / 2 - 2 * margin(2) >= 22 * em ? 2 : 1;
        side = margin(columns);
        root.style.setProperty('--mm-columns', columns);
        root.style.setProperty('--mm-side', side + 'px');
        root.style.setProperty('--mm-top', room.top + MARGIN.top + 'px');
        root.style.setProperty('--mm-bottom', room.bottom + MARGIN.bottom + 'px');
        let end = document.getElementById('mm-end');
        if (!end) {
          end = document.createElement('div');
          end.id = 'mm-end';
          document.body.appendChild(end);
        }
        pages = Math.max(1, Math.floor((end.getBoundingClientRect().left + scrollX) / width()) + 1);
        root.style.setProperty('--mm-pages', pages);     // Room to scroll the last page fully into place.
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
        room(top, bottom, left, right) {
          room = {top, bottom, left, right};
          root.style.setProperty('--mm-room-top', top + 'px');
          root.style.setProperty('--mm-room-bottom', bottom + 'px');
          root.style.setProperty('--mm-room-side', Math.max(left, right) + 'px');
        },
        slides(on) { slides = on; },
        // A page at once, under a picture of the one before as it fades.
        jump(n) { show(n, false); },
        // The page's scrolling stopped on page n, after a swipe or a slide: its first words, once drawn there.
        settled(n) {
          if (!paged) return;
          gliding = false;
          page = clamp(n);
          report();
          requestAnimationFrame(() => { capture(); post({place: mm.place(), moved: Date.now() - movedAt < 2000}); });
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
      let resting = null;
      addEventListener('scroll', () => {
        // Under the finger, the page in view is the one counted, and once the page is still, counted again and told,
        // so the count never stays on a place the page only passed through.
        if (paged) {
          const n = clamp(Math.round(scrollX / width()));
          if (!gliding && n !== page) { page = n; report(); }
          clearTimeout(resting);
          resting = setTimeout(() => {
            if (!paged) return;
            gliding = false;
            page = clamp(Math.round(scrollX / width()));
            report();
          }, 150);
        }
        clearTimeout(timer);
        timer = setTimeout(() => post({place: mm.place(), moved: Date.now() - movedAt < 2000}), 300);
      }, {passive: true});
      addEventListener('resize', resettle);
      addEventListener('load', settle);     // At once: the place asked for at didFinish needs the styled page count.
      document.fonts?.ready.then(resettle);
      // The keyboard turns pages: the arrows, Page Up and Down, and Space. At once: a key pressed hundreds of times a
      // book never waits for an animation.
      addEventListener('keydown', event => {
        if (!paged || event.metaKey || event.ctrlKey || event.altKey) return;
        const step = {ArrowRight: 1, ArrowDown: 1, PageDown: 1, ArrowLeft: -1, ArrowUp: -1, PageUp: -1}[event.key]
          ?? (event.key === ' ' ? (event.shiftKey ? -1 : 1) : 0);
        if (!step) return;
        event.preventDefault();
        mm.turn(step, false);
      });
      // A turn of the wheel turns one page, however long it runs on. A trackpad's swipe sideways slides the page under
      // the fingers instead, as a touch does.
      addEventListener('wheel', event => {
        if (!paged) return;
        if (slides && Math.abs(event.deltaX) >= Math.abs(event.deltaY)) return;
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
        if (!getSelection().isCollapsed) return;     // A tap that only ends a selection.
        // A tap near either edge turns the page, as in Apple's Books.
        if (paged && EDGE_TAPS && (event.clientX < innerWidth * 0.2 || event.clientX > innerWidth * 0.8)) {
          mm.turn(event.clientX < innerWidth / 2 ? -1 : 1);
          return;
        }
        // While the audiobook plays under the text, a tap on a sentence moves it there.
        if (root.classList.contains('mm-listening')) {
          for (let node = event.target; node && node !== root; node = node.parentElement) {
            if (node.id && said.has(node.id)) { post({sentence: node.id}); return; }
          }
        }
        // Anywhere else, the controls show, or go.
        post({tap: true});
      });
    })();
    """#
}

/// Loads only the book's own files, opens web links in Safari, passes the page's messages on, follows the page's own
/// scrolling as it turns pages, and with None, turns a page on a swipe.
private final class Pages: NSObject, WKNavigationDelegate, WKScriptMessageHandler, UIGestureRecognizerDelegate, UIScrollViewDelegate {
    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard let url = action.request.url else { return .cancel }
        if Reader.shared.inBook(url) != nil || url.absoluteString == "about:blank" { return .allow }
        if action.navigationType == .linkActivated, ["http", "https", "mailto"].contains(url.scheme ?? "") {
            await UIApplication.shared.open(url)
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

    @objc func swiped(_ swipe: UISwipeGestureRecognizer) {
        Reader.shared.swiped(swipe.direction == .left ? 1 : -1)
    }

    /// Alongside the page's own taps and presses, so links, sentences and selecting text still work.
    func gestureRecognizer(_ gesture: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }

    // The page under the finger: the controls go as it moves, and a chapter turn still sliding ends where it was going,
    // so the page is never waited for.
    func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
        Reader.shared.hideControls()
        Reader.shared.stage.finish()
    }

    func scrollViewWillEndDragging(_ scrollView: UIScrollView, withVelocity velocity: CGPoint,
                                   targetContentOffset: UnsafeMutablePointer<CGPoint>) {
        Reader.shared.released(scrollView, velocity: velocity)
    }

    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        if !decelerate { Reader.shared.settled(scrollView) }
    }

    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
        Reader.shared.settled(scrollView)
    }

    func scrollViewDidEndScrollingAnimation(_ scrollView: UIScrollView) {
        Reader.shared.settled(scrollView)
    }

    /// In pages, only across.
    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        if scrollView.isPagingEnabled, scrollView.contentOffset.y != 0 { scrollView.contentOffset.y = 0 }
    }
}

/// The page, and for a turn into another chapter, pictures of the pages either side of it: one of the page turned from,
/// held over it while the new chapter loads and draws under it, then one of the new page, which slides in at the old
/// one's edge as it slides away, as pages slide within a chapter. Pictures both, so the slide never waits on when the
/// page shows what it drew: a spring with no bounce that starts at the finger's speed (Apple's fluid-interface springs,
/// as Emil Kowalski's apple-design and gestures skills put them). Under Reduce Motion the old picture fades instead.
/// Nothing waits for it: a new turn or a touch ends it where it was going.
final class Stage: UIView {
    let page: WKWebView
    private var picture: UIImageView?
    private var incoming: UIImageView?
    private var direction = 1
    private var speed: CGFloat = 0
    /// How far past its edge a swipe had pulled the page as its picture was taken.
    private var pull: CGFloat = 0
    private var fades = false
    private var isRevealing = false
    private var animator: UIViewPropertyAnimator?
    private var deadline: DispatchWorkItem?
    /// What goes on once the picture is up: the new chapter's load.
    private var afterPicture: (() -> Void)?

    init(page: WKWebView) {
        self.page = page
        super.init(frame: .zero)
        clipsToBounds = true
        addSubview(page)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layoutSubviews() {
        super.layoutSubviews()
        page.frame = bounds
        if animator == nil {
            picture?.frame = bounds
            incoming?.frame = bounds
        }
    }

    /// A picture of the page is up, waiting for the new page to be drawn.
    var isWaiting: Bool { picture != nil && animator == nil && !isRevealing }
    /// The pictures are sliding.
    var isSliding: Bool { animator != nil }

    /// Takes a picture of the page as it is now and holds it over it, then goes on: `then` loads the new page under it.
    /// `direction` is 1 on, -1 back, or 0 to fade in place; `speed` is the finger's, in points a second, when a swipe
    /// turned it. A picture that takes too long isn't waited for.
    func cover(direction: Int, speed: CGFloat = 0, fades: Bool, then go: @escaping () -> Void) {
        finish()
        guard window != nil, bounds.width > 0 else { return go() }
        afterPicture = go
        let late = DispatchWorkItem { [weak self] in self?.goOn() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: late)
        let configuration = WKSnapshotConfiguration()
        configuration.afterScreenUpdates = false
        let scroller = page.scrollView, end = max(0, scroller.contentSize.width - scroller.bounds.width)
        let pull = direction > 0 ? max(0, scroller.contentOffset.x - end) : direction < 0 ? max(0, -scroller.contentOffset.x) : 0
        page.takeSnapshot(with: configuration) { [weak self] image, _ in
            late.cancel()
            guard let self, self.afterPicture != nil else { return }
            if let image {
                let shot = self.sheet(image)
                self.addSubview(shot)
                (self.picture, self.direction, self.speed, self.fades) = (shot, direction, speed, fades || direction == 0)
                self.pull = min(pull, self.bounds.width)
                // Never stuck: a page that doesn't draw in time shows as it is.
                let deadline = DispatchWorkItem { [weak self] in self?.slide(to: nil) }
                self.deadline = deadline
                DispatchQueue.main.asyncAfter(deadline: .now() + 4, execute: deadline)
            }
            self.goOn()
        }
    }

    /// A picture of a page, on paper: past the edge of a page pulled from it the picture is clear, and the new page
    /// already stands under it.
    private func sheet(_ image: UIImage) -> UIImageView {
        let view = UIImageView(image: image)
        view.frame = bounds
        view.backgroundColor = page.underPageBackgroundColor
        view.isUserInteractionEnabled = false
        return view
    }

    /// The new page loads, once, with or without a picture over the page.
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

    /// The picture of the old page slides away as the new one's slides in at its edge, wherever a swipe had pulled that,
    /// or, under Reduce Motion or without a picture of the new page, fades over it.
    private func slide(to image: UIImage?) {
        deadline?.cancel()
        deadline = nil
        isRevealing = false
        guard let cover = picture, animator == nil else { return }
        let way = max(bounds.width - pull, 1), step = CGFloat(direction)
        let arriving = image.map { image in
            let view = sheet(image)
            // Over the old page, whose paper it slides across; under it while that fades.
            if fades { insertSubview(view, belowSubview: cover) } else { addSubview(view) }
            return view
        }
        incoming = arriving
        let animator: UIViewPropertyAnimator
        if fades || arriving == nil {
            animator = UIViewPropertyAnimator(duration: 0.2, curve: .easeOut) { cover.alpha = 0 }
        } else {
            arriving?.transform = CGAffineTransform(translationX: step * way, y: 0)
            // The finger's speed as a fraction of the way to go each second, as a spring's start wants it.
            let start = min(speed / way, 12)
            animator = UIViewPropertyAnimator(duration: 0.4, timingParameters: UISpringTimingParameters(dampingRatio: 1,
                                                                                                        initialVelocity: CGVector(dx: start, dy: 0)))
            animator.addAnimations {
                cover.transform = CGAffineTransform(translationX: -step * way, y: 0)
                arriving?.transform = .identity
            }
        }
        animator.addCompletion { [weak self] _ in
            cover.removeFromSuperview()
            arriving?.removeFromSuperview()
            guard let self, self.picture === cover else { return }
            (self.picture, self.incoming, self.animator) = (nil, nil, nil)
        }
        self.animator = animator
        animator.startAnimation()
    }

    /// Ends a turn at once where it was going: the new page loads now, or with `dropping`, as another book opens or the
    /// reader closes, never.
    func finish(dropping: Bool = false) {
        deadline?.cancel()
        deadline = nil
        isRevealing = false
        if dropping { afterPicture = nil } else { goOn() }
        if let animator {
            animator.stopAnimation(false)
            animator.finishAnimation(at: .end)
        }
        picture?.removeFromSuperview()
        incoming?.removeFromSuperview()
        (picture, incoming, animator) = (nil, nil, nil)
    }
}

/// What the reader's menu opens over the page.
private enum ReaderSheet: String, Identifiable {
    case contents, look
    var id: Self { self }
}

/// The reader, full screen as Apple's Books opens a book: the text alone, with a small page count under it. A tap in
/// its middle brings the controls over it, as Books' do: Close and the book's name above; how far through the book
/// with a scrubber, and the menu (Contents, Themes & Settings, Listen Along) below. A turn or another tap hides them.
/// While the audiobook plays under the text, a tap on a sentence moves the audiobook there instead, so its own small
/// controls stay below the text with the menu beside them, and Close stays above it: the way out, always on show.
struct ReaderScreen: View {
    private var reader: Reader { .shared }
    private var player: Player { .shared }
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var sheet: ReaderSheet? = Preview.word("appearance") != nil ? .look : Preview.word("contents") != nil ? .contents : nil
    @State private var insets = EdgeInsets()
    /// The most room the screen's edges have taken, by which way the screen is held, so an iPad's status bar coming and
    /// going with the controls never moves the text. It starts from the window's, read as the reader opens, while the
    /// status bar is still there.
    @State private var floors: [Bool: EdgeInsets] = [:]
    @State private var opened = ScreenEdges.window
    /// The top edge's room now: an iPad's drops to nothing as its status bar goes with the controls.
    @State private var liveTop = CGFloat(0)

    var body: some View {
        ZStack {
            paper.ignoresSafeArea()
            if let failure = reader.failure {
                ContentUnavailableView {
                    Label("Didn’t Open", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(failure)
                } actions: {
                    Button("Try Again") { Task { await reader.retry() } }
                }
            } else {
                // The whole screen: the text keeps its own room around it, so the controls coming and going never move it.
                BookPage()
                    .ignoresSafeArea()
                    .overlay { if reader.isLoading { ProgressView().controlSize(.large) } }
            }
        }
        // Where the status bar would end, so Close, on show while the audiobook plays, keeps its place as it goes.
        .overlay(alignment: .top) { topControls.padding(.top, max(0, insets.top - liveTop)) }
        .overlay(alignment: .bottom) { bottom }
        .onGeometryChange(for: ScreenEdges.self) { ScreenEdges(insets: $0.safeAreaInsets, wide: $0.size.width > $0.size.height) } action: { edges in
            let start = opened?.wide == edges.wide ? opened?.insets : nil
            var floor = floors[edges.wide] ?? EdgeInsets(top: start?.top ?? 0, leading: 0, bottom: start?.bottom ?? 0, trailing: 0)
            floor.top = max(floor.top, edges.insets.top)
            floor.bottom = max(floor.bottom, edges.insets.bottom)
            (floor.leading, floor.trailing) = (edges.insets.leading, edges.insets.trailing)
            floors[edges.wide] = floor
            insets = floor
            liveTop = edges.insets.top
        }
        .onChange(of: room, initial: true) { reader.make(room: room) }
        .onChange(of: look) { reader.lookChanged() }
        .animation(Motion.appear, value: reader.showsControls)
        .animation(reduceMotion ? Motion.appear : .spring(duration: 0.35, bounce: 0), value: isListening)
        .animation(Motion.appear, value: reader.arrival?.at)
        .statusBarHidden(!reader.showsControls)
        .persistentSystemOverlays(reader.showsControls ? .automatic : .hidden)
        .preferredColorScheme(reader.colorScheme)
        .sheet(item: $sheet) { sheet in
            switch sheet {
            case .contents: ContentsSheet()
            case .look: ThemesSheet()
            }
        }
        .onDisappear { reader.close() }
    }

    private var paper: Color { reader.theme == .sepia ? Swatch.sepia : Color(.systemBackground) }
    /// The text's own colour, for the controls over it, as Apple's Books tints them.
    private var ink: Color { reader.theme == .sepia ? Swatch.sepiaText : .primary }

    /// The look as the server keeps it, so a change in Themes & Settings, Settings or another device shows at once.
    private var look: [String] {
        let values = Preferences.shared.values
        return [values.readerTheme, values.readerTypeface, "\(values.readerZoom)", "\(values.readerScrolls)", values.readerPageTurn]
    }

    /// The audiobook plays (or waits, paused) under the text.
    private var isListening: Bool {
        guard let audio = reader.book?.audio else { return false }
        return reader.readAlong == .ready && player.book?.id == audio
    }

    /// The room the text keeps clear: the screen's edges, and above, the controls' row (and the banner when the book
    /// opened at another device's place); below, the page count (and the audiobook's controls while it plays). A floor
    /// under the top keeps an iPad's page still as its status bar comes and goes with the controls.
    private var room: UIEdgeInsets {
        UIEdgeInsets(top: max(insets.top, 24) + 44 + (reader.arrival != nil ? 72 : 0), left: insets.leading,
                     bottom: max(insets.bottom, 16) + 24 + (isListening ? 64 : 0), right: insets.trailing)
    }

    private var topControls: some View {
        VStack(spacing: 8) {
            ZStack {
                // In the row the text always keeps clear, so it covers none of it while the audiobook plays.
                if reader.showsControls || isListening {
                    HStack {
                        Button("Close", systemImage: "xmark") { dismiss() }
                            .labelStyle(.iconOnly)
                            .buttonStyle(.glass)
                            .buttonBorderShape(.circle)
                            .controlSize(.large)
                        Spacer()
                    }
                }
                if reader.showsControls {
                    VStack(spacing: 1) {
                        Text(reader.book?.title ?? "").font(.subheadline.weight(.semibold))
                        if let chapter = reader.chapter.map({ reader.toc[$0].title }), chapter != reader.book?.title {
                            Text(chapter).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .lineLimit(1)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 6)
                    .glassEffect(in: .capsule)
                    .padding(.horizontal, 64)
                    .accessibilityElement(children: .combine)
                }
            }
            .frame(height: 48)
            if let arrival = reader.arrival { ArrivalBanner(arrival: arrival) }
        }
        .tint(ink)
        .padding(.horizontal, 16)
    }

    private var bottom: some View {
        VStack(spacing: 10) {
            if isListening {
                // Centred under the text, with the menu at its right, where the controls have it.
                HStack(spacing: 8) {
                    ReaderMenu(sheet: $sheet).hidden()
                    Spacer(minLength: 0)
                    ListenCapsule()
                    Spacer(minLength: 0)
                    ReaderMenu(sheet: $sheet)
                }
                .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
            }
            ZStack {
                if reader.showsControls {
                    ProgressControls(sheet: $sheet, hasMenu: !isListening).transition(.opacity)
                } else if !reader.scrolls, reader.pageCount > 1, !reader.isLoading, reader.failure == nil {
                    // As small and quiet as Apple's Books' page number: there, never in the way.
                    Text("\(reader.pageIndex + 1) of \(reader.pageCount)")
                        .font(.caption2)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .accessibilityLabel("Page \(reader.pageIndex + 1) of \(reader.pageCount) in this chapter")
                        .transition(.opacity)
                }
            }
            .frame(minHeight: 20)
        }
        .tint(ink)
        .padding(.horizontal, 16)
        .padding(.bottom, 4)
    }
}

/// The room the screen's edges take, and whether it is held wider than tall.
nonisolated private struct ScreenEdges: Equatable, Sendable {
    var insets: EdgeInsets
    var wide: Bool

    /// The app's window's, now.
    @MainActor static var window: ScreenEdges? {
        guard let window = UIApplication.shared.connectedScenes.compactMap({ ($0 as? UIWindowScene)?.keyWindow }).first else { return nil }
        let edges = window.safeAreaInsets
        return ScreenEdges(insets: EdgeInsets(top: edges.top, leading: edges.left, bottom: edges.bottom, trailing: edges.right),
                           wide: window.bounds.width > window.bounds.height)
    }
}

/// How far through the book: a scrubber over all of it, with the chapter's pages left, or while it moves, the chapter
/// it is at; and beside it the menu, as in Apple's Books (beside the audiobook's controls instead while it plays).
private struct ProgressControls: View {
    @Binding var sheet: ReaderSheet?
    /// False while the audiobook plays under the text, whose controls have the menu beside them.
    let hasMenu: Bool
    @State private var scrub: Double?
    private var reader: Reader { .shared }

    var body: some View {
        HStack(spacing: 10) {
            VStack(spacing: 2) {
                Slider(value: Binding(get: { scrub ?? reader.location }, set: { scrub = $0 }), in: 0...1) { editing in
                    if !editing, let scrub { reader.go(toLocation: scrub) }
                }
                .accessibilityLabel("Place in Book")
                HStack {
                    Text(caption).lineLimit(1)
                    Spacer(minLength: 8)
                    Text((scrub ?? reader.location).formatted(.percent.precision(.fractionLength(0)))).monospacedDigit()
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 8)
            .glassEffect(in: .rect(cornerRadius: 24))
            if hasMenu { ReaderMenu(sheet: $sheet) }
        }
        // Once the scrubber's place is on show, it follows the book again.
        .onChange(of: reader.location) { scrub = nil }
    }

    private var caption: String {
        if let scrub { return reader.chapterTitle(atLocation: scrub) ?? "" }
        if reader.scrolls || reader.pageCount <= 1 { return reader.chapter.map { reader.toc[$0].title } ?? "" }
        return switch reader.pagesLeft {
        case 0: "Last page in chapter"
        case 1: "1 page left in chapter"
        case let left: "\(left) pages left in chapter"
        }
    }
}

/// The reader's menu, as Apple's Books has it at the foot of the page: Contents, Themes & Settings, and Listen Along.
private struct ReaderMenu: View {
    @Binding var sheet: ReaderSheet?
    private var reader: Reader { .shared }
    private var player: Player { .shared }

    var body: some View {
        Menu {
            Button("Contents", systemImage: "list.bullet.indent") { sheet = .contents }
                .disabled(reader.toc.isEmpty)
            Button("Themes & Settings", systemImage: "textformat.size") { sheet = .look }
            listening
        } label: {
            Label("Menu", systemImage: "list.bullet")
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.glass)
        .buttonBorderShape(.circle)
        .controlSize(.large)
        .menuOrder(.fixed)
    }

    /// Listen Along, once the audiobook is matched to the text; while it's matched, or when it couldn't be, why not.
    @ViewBuilder private var listening: some View {
        if let audio = reader.book?.audio, let state = reader.readAlong {
            Section {
                switch state {
                case .ready where player.book?.id == audio:
                    Button("Stop Listening", systemImage: "stop.fill") { player.stop() }
                case .ready:
                    Button("Listen Along", systemImage: "headphones") { reader.listen() }
                case .aligning:
                    Button("Matching the Audiobook…", systemImage: "waveform") {}.disabled(true)
                case .failed:
                    Button("Match the Audiobook Again", systemImage: "arrow.clockwise") {
                        Task { await reader.checkReadAlong(start: "again") }
                    }
                default:
                    EmptyView()
                }
            }
        }
    }
}

/// The audiobook's controls while it plays under the text: back, play or pause, and on. Small, below the text, and
/// only while Read Along is on.
private struct ListenCapsule: View {
    private var player: Player { .shared }

    var body: some View {
        HStack(spacing: 4) {
            if let failure = player.failure {
                Text(failure).font(.footnote).foregroundStyle(.secondary).lineLimit(2).padding(.leading, 10)
                Button("Try Again") { Task { await player.retry(inReader: true) } }
                    .font(.footnote.weight(.semibold))
                    .padding(.horizontal, 10)
                    .frame(minHeight: 48)
            } else if player.playback == nil {
                ProgressView().frame(width: 56, height: 48)
            } else {
                control("Back \(player.skipBack) Seconds", "gobackward.\(player.skipBack)") { player.skip(by: -Double(player.skipBack)) }
                control(player.isPaused ? "Play" : "Pause", player.isPaused ? "play.fill" : "pause.fill", large: true) { player.togglePlay() }
                control("Forward \(player.skipForward) Seconds", "goforward.\(player.skipForward)") { player.skip(by: Double(player.skipForward)) }
            }
        }
        .buttonStyle(.borderless)
        .padding(.horizontal, 8)
        .glassEffect(in: .capsule)
    }

    /// A control a finger finds easily: the whole 56 by 48 points answers, not only the symbol.
    private func control(_ name: String, _ symbol: String, large: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(large ? .title2 : .title3)
                .keepsToItsRoom()
                .contentTransition(.symbolEffect(.replace))
                .frame(width: 56, height: 48)
                .contentShape(.rect)
        }
        .accessibilityLabel(name)
    }
}

/// The book's contents, the chapter the person is in marked and in view; a chapter opens at its start.
private struct ContentsSheet: View {
    private var reader: Reader { .shared }
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
                List {
                    ForEach(Array(reader.toc.enumerated()), id: \.offset) { index, entry in
                        Button {
                            reader.go(to: entry.href)
                            dismiss()
                        } label: {
                            HStack {
                                Text(entry.title)
                                    .fontWeight(index == reader.chapter ? .semibold : .regular)
                                    .padding(.leading, CGFloat(min(entry.level, 4)) * 16)
                                Spacer(minLength: 8)
                                if index == reader.chapter { Image(systemName: "checkmark").fontWeight(.semibold).foregroundStyle(.tint) }
                            }
                            .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(index == reader.chapter ? .isSelected : [])
                        .id(index)
                    }
                }
                .listStyle(.plain)
                .onAppear { if let chapter = reader.chapter { proxy.scrollTo(chapter, anchor: .center) } }
            }
            .navigationTitle("Contents")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) { Button(role: .close) { dismiss() } }
            }
        }
        .presentationDetents([.medium, .large])
    }
}

/// Apple's Books' Themes & Settings: the text's size, the page's colours, the typeface and how pages turn. Half the
/// screen high, over the page, which changes behind it as each is picked.
private struct ThemesSheet: View {
    private var reader: Reader { .shared }
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let prefs = Preferences.shared.values
        NavigationStack {
            Form {
                // Size and Page Turning first, as Apple's Books puts them, so both show at half height.
                Section {
                    HStack(spacing: 0) {
                        size("Smaller", points: 17, by: -0.1).disabled(reader.zoom <= Reader.smallest)
                        Divider().frame(height: 26)
                        size("Larger", points: 27, by: 0.1).disabled(reader.zoom >= Reader.largest)
                    }
                    .buttonStyle(.borderless)
                    Picker("Page Turning", selection: Preferences.pageTurning) {
                        Text("Slide").tag("slide")
                        Text("None").tag("none")
                        Text("Scroll").tag("scroll")
                    }
                }
                Section {
                    HStack(spacing: 10) {
                        ForEach(Reader.Theme.allCases) { theme in
                            Button { Preferences.shared.change { $0.readerTheme = theme.rawValue } } label: {
                                ThemeTile(theme: theme, isChosen: prefs.readerTheme == theme.rawValue)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(theme.name)
                            .accessibilityAddTraits(prefs.readerTheme == theme.rawValue ? .isSelected : [])
                        }
                    }
                    .padding(.vertical, 6)
                }
                Section {
                    NavigationLink { TypefaceList() } label: { LabeledContent("Typeface", value: prefs.readerTypeface) }
                }
            }
            .listSectionSpacing(.compact)
            .navigationTitle("Themes & Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) { Button(role: .close) { dismiss() } }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationBackgroundInteraction(.enabled(upThrough: .medium))
    }

    private func size(_ name: String, points: CGFloat, by step: Double) -> some View {
        Button { reader.resize(by: step) } label: {
            Text("A").font(.system(size: points)).frame(maxWidth: .infinity, minHeight: 44).contentShape(.rect)
        }
        .accessibilityLabel(name)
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
        .padding(.horizontal, 4)
        .transition(.move(edge: .top).combined(with: .opacity))
    }
}

/// A theme's colours, in a circle, ringed when chosen. Automatic is half each.
struct Swatch: View {
    let theme: Reader.Theme
    let isChosen: Bool
    static let white = Color.white, sepia = Color(red: 248 / 255, green: 241 / 255, blue: 227 / 255)
    /// The sepia page's text, as the page's own style has it.
    static let sepiaText = Color(red: 79 / 255, green: 50 / 255, blue: 28 / 255)
    static let night = Color(white: 0.08)

    var body: some View {
        Circle()
            .fill(fill)
            .overlay { Circle().strokeBorder(.separator) }
            .frame(width: 36, height: 36)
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

private struct BookPage: UIViewRepresentable {
    func makeUIView(context: Context) -> Stage { Reader.shared.stage }
    func updateUIView(_ view: Stage, context: Context) {}
}
