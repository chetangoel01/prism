import AVFoundation
import Network
import SwiftUI
import VideoToolbox

/// The helper's `save` reply: what the player shows of a movie or an episode, where Jellyfin had the person, and about
/// how large the file will be. As the Mac's.
nonisolated struct Kept: Codable, Sendable {
    let what, id, source, title, subtitle: String
    let duration: Double
    let chapters: [Playback.Chapter]
    /// Text subtitles only, each kept as a file beside the movie.
    var subtitles: [Playback.Subtitles]
    let show: String?
    let next: Playback.Next?
    let segments: [Playback.Segment]
    let position: Double
    var played: Bool
    let size: Int
    /// The download's audio language ("hin"), which picks its subtitles, and the title's original language. Nil from
    /// a helper older than Dec 7: the language is then read from the file once.
    var language: String?
    let original: String?
    /// What the server sends: the picture as it is or re-encoded, and the sound. nil from a helper before Dec 7, 2026.
    let making: Making?
}

/// Movies and episodes downloaded to this phone, to watch where the server can't be reached, as the TV app keeps its
/// downloads. One downloads at a time, through the front door's /save. iOS carries a download on while the app is away
/// and wakes the app when its file has come; its subtitles, its check and its poster wait until the app is open. Each
/// is a folder in Application Support, left out of iCloud's and a computer's backups (`leaveOutOfBackups`), with the
/// file, its poster and its text subtitles, which are packed into the file once they have all come (`Packer`), so
/// Apple's player lists them itself. The file has the original picture, HDR and Dolby Vision kept, wherever this phone
/// plays it (`plays`), or is a smaller copy the server makes at the height the person picks, HDR kept
/// (`DownloadChoice`). It waits for Wi-Fi unless the person lets it use cellular data (`overCellular`), as the TV app's
/// downloads do. Cut off part way (the network dropped, the app was closed, the front door restarted), it goes on from
/// where it got to: the front door keeps what it makes and answers a range, and iOS keeps what came, carrying on by
/// itself where it can, else handing back resume data, kept beside the downloads (`resume-<id>`) until the next try.
/// Connected to a Mac by cable, the downloads show in Finder under their names (`Files`). As the Mac's Downloaded.
@MainActor @Observable final class Downloaded: NSObject, URLSessionDownloadDelegate {
    static let shared = Downloaded()

    /// What this phone plays as it is, sent with each download: HEVC and AV1 where its hardware decodes them, and every
    /// kind of HDR, which Apple's player shows on any screen. As the Mac's.
    nonisolated static let plays = ["hdr10", "hlg", "dolbyVision"]
        + (VTIsHardwareDecodeSupported(kCMVideoCodecType_HEVC) ? ["hevc"] : [])
        + (VTIsHardwareDecodeSupported(kCMVideoCodecType_AV1) ? ["av1"] : [])

    nonisolated struct Title: Codable, Identifiable, Sendable {
        /// What the library's buttons play: "movie:<TMDB number>", "episode:<Jellyfin ID>" or "book:<Audiobookshelf ID>".
        let id: String
        /// Its subtitles are the ones on this phone.
        var kept: Kept
        let picture: String?
        var bytes: Int
        let added: Date
        /// Where the person is, as this phone last knew it, and when they watched it here
        /// while Jellyfin hasn't been told.
        var place: Double
        var unsent: Date?
        /// Text subtitles the server hasn't sent yet: the file can come while it doesn't answer.
        var unfetched: [Playback.Subtitles]
        /// The subtitles packed into the file, by index; nil before they are.
        var packed: [Int]? = nil
        /// How many times packing started, kept before each try: one that brought the app down isn't tried for ever.
        var packTries: Int? = nil
        /// The picture's height as asked for (0 for the original); nil for one downloaded before Dec 8, 2026.
        var height: Int? = nil
        /// When it was played to the end, here or per Jellyfin, for Remove Watched.
        var watched: Date? = nil
        /// Played to the end, here or elsewhere, and not begun again. Past nine tenths of it is the end, as in Jellyfin.
        var isWatched: Bool { place > 0 ? place >= kept.duration * 0.9 : watched != nil || kept.played }

        /// Every subtitle file is in the file too, so Apple's player lists them and the overlay draws none.
        var isPacked: Bool { packed == kept.subtitles.map(\.index).sorted() }

        var playable: Playable { Downloaded.playable(id, picture: picture) }
    }

    /// Asked for and not yet downloaded, in order: the first is downloading.
    nonisolated struct Waiting: Codable, Identifiable, Equatable, Sendable {
        let id: String
        let picture: String?
        let title, subtitle, language: String
        /// The picture's height in a smaller copy; 0 or nil (asked for before there was a choice) for the original.
        let height: Int?

        var playable: Playable { Downloaded.playable(id, picture: picture) }
    }

    /// A download that didn't come: stopped, or failed, and why. The last 30, for Downloads' history.
    nonisolated struct Missed: Codable, Identifiable, Sendable {
        let waiting: Waiting
        let words: String
        let date: Date

        var id: String { waiting.id + "@\(date.timeIntervalSince1970)" }
    }

    /// A download whose file has come, waiting for the app to fetch its subtitles, check it and keep its poster.
    nonisolated struct Arrival: Codable, Sendable {
        let waiting: Waiting
        let kept: Kept
    }

    enum State: Equatable {
        case none, waiting, downloading(Double), kept
    }

    private(set) var titles: [Title] = []
    private(set) var waiting: [Waiting] = []
    private(set) var arrivals: [Arrival] = []
    private(set) var missed: [Missed] = []
    /// How the first one waiting is coming: how far, how fast, and how far the server has re-encoded it.
    private(set) var pace = Pace()
    /// How far the first one waiting has got.
    var progress: Double { pace.fraction }
    /// Why the last download didn't finish, for an alert.
    var failure: String?
    /// Downloads use cellular data only when the person turns that on in Server, as the TV app's do; otherwise they
    /// wait for Wi-Fi, and in Low Data Mode too.
    var overCellular = UserDefaults.standard.bool(forKey: "downloadOverCellular") {
        didSet {
            UserDefaults.standard.set(overCellular, forKey: "downloadOverCellular")
            follow()
        }
    }
    /// On a network downloads may use without `overCellular`.
    private(set) var onWiFi = true
    var waitsForWiFi: Bool { !overCellular && !onWiFi }

    @ObservationIgnored private var task: URLSessionDownloadTask?
    /// Why the first one waiting isn't coming just now, when it was cut off and is tried again: "Reconnecting".
    private(set) var pause: String?
    /// How far each download cut off part way had come, while it waits to go on.
    private(set) var soFar: [String: Double] = [:]
    /// Tries again of the first one waiting since it last made progress.
    @ObservationIgnored private var tries = 0
    /// Where the task now downloading went on from, for its progress.
    @ObservationIgnored private var resumedAt: Int64 = 0
    /// The save reply of what is downloading, once its headers have come.
    @ObservationIgnored private var coming: Kept?
    /// `pace` as it is measured, given to `pace` twice a second at most.
    @ObservationIgnored private var measuring = Pace()
    /// Asks the server how far it has re-encoded what is downloading, while it re-encodes it and the app is open.
    @ObservationIgnored private var watching: Task<Void, Never>?
    @ObservationIgnored private var finishing: Task<Void, Never>?
    @ObservationIgnored private var isFetching = false
    @ObservationIgnored private var packing: Task<Void, Never>?
    @ObservationIgnored private var packingTime = UIBackgroundTaskIdentifier.invalid
    /// Downloads whose subtitles didn't pack this time the app is open: they are tried again the next.
    @ObservationIgnored private var unpackable: Set<String> = []
    /// iOS woke the app for the session: called once its events are handled, so iOS can suspend the app again.
    @ObservationIgnored private var woken: (() -> Void)?
    @ObservationIgnored private let paths = NWPathMonitor()
    @ObservationIgnored private lazy var session: URLSession = {
        let configuration = URLSessionConfiguration.background(withIdentifier: AppID.name + ".downloads")
        configuration.sessionSendsLaunchEvents = true
        configuration.isDiscretionary = false
        configuration.httpCookieStorage = nil
        configuration.urlCache = nil
        return URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
    }()

    nonisolated static let root: URL = {
        let folder = URL.applicationSupportDirectory.appending(path: "Downloaded")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        Files.leaveOutOfBackups(folder)     // Many gigabytes, and it can be downloaded again.
        return folder
    }()
    private static let index = root.appending(path: "index.json")
    /// What `Files` put in the Documents folder that Finder shows.
    private static let shownFiles = root.appending(path: "files.json")

    private struct Index: Codable {
        var titles: [Title]
        var waiting: [Waiting]
        /// Optional, as an index that can't be read loses every download: builds before Dec 6, 2026 didn't keep it.
        var missed: [Missed]?
        /// Downloads removed with a place the server hasn't had, kept until it answers for each. Optional, as `missed`.
        var owed: [Title]?
    }
    @ObservationIgnored private var owed: [Title] = []

    private override init() {
        super.init()
        paths.pathUpdateHandler = { @Sendable path in
            let free = path.status == .satisfied && !path.isExpensive && !path.isConstrained
            Task { @MainActor in Downloaded.shared.network(free) }
        }
        paths.start(queue: .main)
        load()
        pickUp()
    }

    /// The list of downloads (index.json) was there and couldn't be read, as one a later build kept can be, or any
    /// file while the phone hasn't been unlocked since it started. It is left as it is, with every download: nothing is
    /// kept over it, nothing downloads or finishes, and it is read again each time the app opens (`appeared`).
    private(set) var isUnreadable = false
    /// Says so: once each time the app runs, and when a download is asked for.
    var isSayingUnreadable = false
    @ObservationIgnored private var hasSaidUnreadable = false
    static var unreadable: String {
        "Prism can’t read its list of downloads on this \(UIDevice.current.model). They are still here, and nothing new downloads until it can."
    }

    /// The list of downloads, and what is in the folder beside it.
    private func load() {
        var index: Index?
        do {
            // Nil when it isn't there yet.
            if FileManager.default.fileExists(atPath: Self.index.path) {
                index = try JSONDecoder().decode(Index.self, from: Data(contentsOf: Self.index))
            }
            isUnreadable = false
        } catch {
            isUnreadable = true
        }
        titles = (index?.titles ?? []).filter { FileManager.default.fileExists(atPath: Self.file($0).path) }
        let names = (try? FileManager.default.contentsOfDirectory(atPath: Self.root.path)) ?? []
        arrivals = names.filter { $0.hasPrefix("arrived-") }.compactMap {
            try? JSONDecoder().decode(Arrival.self, from: Data(contentsOf: Self.root.appending(path: "\($0)/arrival.json")))
        }
        waiting = (index?.waiting ?? []).filter { wanted in !arrivals.contains { $0.waiting.id == wanted.id } }
        missed = index?.missed ?? []
        owed = index?.owed ?? []
        // What iOS handed back for a download that isn't waiting to go on, and one that arrived without its note, never
        // finished: the app was closed for good, or crashed, while it came. Nothing else in the folder goes: a folder
        // the list doesn't name may be a download it lost, and one that arrived with a note this build can't read is
        // whole. And nothing goes while the list couldn't be read.
        if !isUnreadable {
            let known = Set(arrivals.map { "arrived-" + $0.kept.id } + waiting.map { Self.resumeFile($0.id).lastPathComponent })
            for name in names where (name.hasPrefix("arrived-") || name.hasPrefix("resume-")) && !known.contains(name) {
                let folder = Self.root.appending(path: name)
                if name.hasPrefix("arrived-"), FileManager.default.fileExists(atPath: folder.appending(path: "arrival.json").path) { continue }
                try? FileManager.default.removeItem(at: folder)
            }
        }
        for title in titles {
            for suffix in ["mp4", "m4v", "mov"] {     // A packing the app was closed during.
                try? FileManager.default.removeItem(at: Self.folder(title).appending(path: "packing.\(suffix)"))
            }
            if let picture = title.picture, let image = UIImage(contentsOfFile: Self.folder(title).appending(path: "poster.png").path) {
                Pictures.shared.keep(image, as: picture)
            }
        }
    }

    /// A download iOS carried on while the app was closed is picked up again; otherwise the first starts.
    private func pickUp() {
        session.getAllTasks { tasks in
            let running = tasks.compactMap { $0 as? URLSessionDownloadTask }.first { $0.state == .running }
            Task { @MainActor in Downloaded.shared.resume(running) }
        }
    }

    nonisolated static func playable(_ key: String, picture: String?) -> Playable {
        let parts = key.split(separator: ":", maxSplits: 1).map(String.init)
        return Playable(kind: Playable.Kind(rawValue: parts[0]) ?? .movie, id: parts.last ?? "", picture: picture)
    }

    static func key(_ playable: Playable) -> String { playable.kind.rawValue + ":" + playable.id }
    private static func folder(_ title: Title) -> URL { root.appending(path: title.kept.id) }
    private static func file(_ title: Title) -> URL { folder(title).appending(path: "video.mp4") }
    nonisolated private static func arrived(_ id: String) -> URL { root.appending(path: "arrived-" + id) }
    /// What iOS handed back to go on from, for a download cut off part way.
    nonisolated private static func resumeFile(_ id: String) -> URL { root.appending(path: "resume-" + id.replacing(":", with: "-")) }

    /// How many bytes the resume data kept for a download goes on from, when iOS's property list says.
    private static func resumeOffset(_ id: String) -> Int64? {
        guard let data = try? Data(contentsOf: resumeFile(id)),
              let list = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else { return nil }
        return (list["NSURLSessionResumeBytesReceived"] as? NSNumber)?.int64Value
    }

    /// The request for a download, the same each time it is asked for, so the front door finds what it kept of it.
    private static func fields(_ wanted: Waiting) -> [String: Any] {
        let playable = wanted.playable
        return ["what": playable.kind.rawValue, "device": Helper.deviceName, "language": wanted.language,
                "id": playable.kind == .movie ? Int(playable.id) ?? 0 : playable.id, "plays": plays, "height": wanted.height ?? 0]
    }

    func title(for playable: Playable) -> Title? { titles.first { $0.id == Self.key(playable) } }
    /// While it is still to come, or coming.
    func wanted(_ playable: Playable) -> Waiting? {
        let key = Self.key(playable)
        return arrivals.lazy.map(\.waiting).first { $0.id == key } ?? waiting.first { $0.id == key }
    }

    /// "35%" while it comes, "Waiting" until it does, for an episode in its row.
    func comingWords(for playable: Playable) -> String? {
        switch state(of: playable) {
        case .downloading(let progress): percentDone(progress)
        case .waiting: "Waiting"
        case .none, .kept: nil
        }
    }

    func state(of playable: Playable) -> State {
        let key = Self.key(playable)
        if titles.contains(where: { $0.id == key }) { return .kept }
        if arrivals.contains(where: { $0.waiting.id == key }) { return .downloading(1) }
        if waiting.first?.id == key, task != nil { return .downloading(progress) }
        return waiting.contains { $0.id == key } ? .waiting : .none
    }

    /// What a download to this phone is doing: for Home, short, as "35% · 7.0 MB/s"; for Downloads, as "35% of
    /// 3.1 GB · 7.0 MB/s · 9 min left". Out of reach, that it waits for the server, even while iOS still holds its
    /// connection, which keeps the last pace.
    func status(of wanted: Waiting, short: Bool = true) -> String {
        let state = state(of: wanted.playable)
        if case .downloading(let progress) = state, progress >= 1 { return "Finishing" }
        let words: String
        switch state {
        case _ where !Reach.shared.isOnline: words = "Waiting for \(Helper.serverName)"
        case _ where waitsForWiFi: words = "Waiting for Wi-Fi"
        case .downloading where pause == nil: return pace.words(short: short)
        default: words = waiting.first?.id == wanted.id ? pause ?? "Waiting" : "Waiting"
        }
        // Cut off part way: how far it had come, which it goes on from.
        let had = state == .downloading(pace.fraction) && pace.bytes > 0 ? pace.fraction : soFar[wanted.id]
        return [had.map(percentDone), words].compactMap { $0 }.joined(separator: " · ")
    }

    /// What the server is doing to the one downloading, for Downloads: "Encoding at 4.0×, 96 fps · 1440p HEVC HDR10,
    /// 14 Mbps", or "As it is · 4K HEVC Dolby Vision". Nil for the others, and from a helper before Dec 7, 2026.
    func making(of wanted: Waiting) -> String? {
        guard case .downloading(let progress) = state(of: wanted.playable), progress < 1, !waitsForWiFi, Reach.shared.isOnline else { return nil }
        return pace.makingWords
    }

    /// `language` picks the audio, as the show's remembered language does when it streams; "" takes Settings' audio
    /// language, and Original there the original language. `height` is one of its `DownloadChoice`s.
    func download(_ playable: Playable, title: String, subtitle: String, language: String = "", height: Int) {
        guard state(of: playable) == .none else { return }
        guard !isUnreadable else { return isSayingUnreadable = true }
        let preferred = Preferences.shared.values.audioLanguage
        let language = language.isEmpty && preferred != "original" && playable.kind != .book ? preferred : language
        waiting.append(Waiting(id: Self.key(playable), picture: playable.picture, title: title, subtitle: subtitle, language: language,
                               height: height))
        save()
        startNext()
    }

    func cancel(_ playable: Playable) {
        let key = Self.key(playable)
        if waiting.first?.id == key, let task {
            task.cancel()
            self.task = nil
            pause = nil
        }
        if let wanted = waiting.first(where: { $0.id == key }) {
            miss(wanted, "Stopped", alert: false)
            forget(wanted)
        }
        waiting.removeAll { $0.id == key }
        save()
        startNext()
    }

    /// A download no longer wanted: what iOS kept to go on from goes, and so does the server's copy.
    private func forget(_ wanted: Waiting) {
        try? FileManager.default.removeItem(at: Self.resumeFile(wanted.id))
        soFar[wanted.id] = nil
        Helper.forgetSave(Self.fields(wanted))
    }

    /// Takes a download that didn't come off the list, as Remove and Retry do under On This iPad.
    func forget(_ gone: Missed) {
        missed.removeAll { $0.id == gone.id }
        save()
    }

    func remove(_ title: Title) {
        // Its place still goes to Jellyfin: now, or when the server next answers.
        if title.unsent != nil {
            owed = owed.filter { $0.id != title.id } + [title]
            Task { _ = await exchange(title) }
        }
        // A book's ebook goes with its audiobook.
        if title.playable.kind == .book,
           let ebook = Store.shared.books?.books.first(where: { $0.audiobook?.item == title.playable.id })?.ebook {
            Reader.shared.forget(ebook.item)
        }
        titles.removeAll { $0.id == title.id }
        save()
        try? FileManager.default.removeItem(at: Self.folder(title))
        showFiles()     // Its file in Finder goes too, so its room comes back.
    }

    /// The downloads as files Finder shows, over a cable to a Mac (`Files`). Where the person deleted one there, with
    /// `removingDeleted`, the download comes off this phone too, as Remove does: not one playing, which goes the next
    /// time the app opens.
    private func showFiles(removingDeleted: Bool = false) {
        Self.leaveOutOfBackups()
        let shown = titles.map { title in
            Files.Shown(id: title.id, file: Self.file(title),
                        name: Files.name(kind: title.playable.kind.rawValue, title: title.kept.title, subtitle: title.kept.subtitle))
        }
        let deleted = Set(Files.show(shown, in: .documentsDirectory, record: Self.shownFiles))
        guard removingDeleted else { return }
        for title in titles where deleted.contains(title.id) && !isPlaying(title) { remove(title) }
    }

    /// Every download is left out of the device's backups, iCloud's and a computer's: the folder is marked, and so is
    /// each download, each of its files and each kept ebook, as Apple asks, since a file written anew (packing writes a
    /// new one) can come without the mark. Each time the app opens and as downloads come; a file shown in Finder is
    /// the download's own, mark and all.
    nonisolated static func leaveOutOfBackups() {
        let manager = FileManager.default
        Files.leaveOutOfBackups(root)
        for item in (try? manager.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? [] {
            Files.leaveOutOfBackups(item)
            // A download's own files; in Books, each kept ebook's folder, marked as a whole.
            for inside in (try? manager.contentsOfDirectory(at: item, includingPropertiesForKeys: nil)) ?? [] {
                Files.leaveOutOfBackups(inside)
            }
        }
    }

    /// The app is open again: what came while it was away is finished, and what the server owes is asked for.
    func appeared() {
        if isUnreadable {
            load()
            guard !isUnreadable else {
                if !hasSaidUnreadable { isSayingUnreadable = true }
                hasSaidUnreadable = true
                return
            }
            pickUp()
        }
        showFiles(removingDeleted: true)
        finishNext()
        sweep()
        Task {
            await sendPlaces()
            await fetchMissing()
            packNext()
        }
    }

    /// The server answers again: a download it cut off starts again.
    func reachable() { startNext() }

    /// iOS launched or woke the app for the session's events.
    func wake(_ done: @escaping () -> Void) {
        woken = done
        _ = session
    }

    // MARK: Downloading

    private func resume(_ running: URLSessionDownloadTask?) {
        guard !isUnreadable else { return }     // What is waiting isn't known: a download on its way is left to come.
        let carried = running?.taskDescription.flatMap { try? JSONDecoder().decode(Waiting.self, from: Data($0.utf8)) }
        if task == nil, let running, carried?.id == waiting.first?.id {
            task = running
        } else {
            if running !== task { running?.cancel() }     // For one no longer wanted.
            startNext()
        }
        finishNext()
    }

    private func startNext() {
        guard task == nil, pause == nil, Reach.shared.isOnline, let first = waiting.first else { return }
        (pace, measuring, coming, resumedAt) = (Pace(), Pace(), nil, 0)
        guard var request = try? Helper.saveRequest(Self.fields(first)) else {
            miss(first, "Connect this \(UIDevice.current.model) to \(Helper.serverName) again.")
            forget(first)
            waiting.removeFirst()
            save()
            return
        }
        request.allowsExpensiveNetworkAccess = overCellular
        request.allowsConstrainedNetworkAccess = overCellular
        // Where it was cut off before, it goes on from there: iOS asks the front door for the rest. Only under the
        // cellular setting it was asked for with, which the resumed request keeps.
        let resume = try? Data(contentsOf: Self.resumeFile(first.id))
        try? FileManager.default.removeItem(at: Self.resumeFile(first.id))
        let task = resume.map(session.downloadTask(withResumeData:)) ?? session.downloadTask(with: request)
        if task.originalRequest?.allowsExpensiveNetworkAccess != overCellular {
            task.cancel()     // Resume data from before the setting changed: it starts again under the new one.
            startNext()
            return
        }
        task.taskDescription = Self.description(first)
        self.task = task
        task.resume()
    }

    private func network(_ free: Bool) {
        onWiFi = free
        follow()
    }

    /// What is downloading starts again when it was asked for under the other cellular setting and that matters now:
    /// so it waits for Wi-Fi, or goes on over cellular. A request keeps its setting when it goes on from where it was
    /// cut off, so this one starts from the beginning.
    private func follow() {
        guard let task, !onWiFi, task.originalRequest?.allowsExpensiveNetworkAccess != overCellular else { return }
        task.cancel()
        self.task = nil
        startNext()
    }

    /// What a task carries, so the app knows it again after iOS has closed and reopened it.
    nonisolated private static func description(_ waiting: Waiting) -> String {
        String(decoding: (try? JSONEncoder().encode(waiting)) ?? Data(), as: UTF8.self)
    }

    /// The save reply, which comes in a header ahead of the file.
    nonisolated private static func kept(from response: URLResponse?) -> Kept? {
        guard let header = (response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Media-Manager-Reply") else { return nil }
        var encoded = header.replacing("-", with: "+").replacing("_", with: "/")
        encoded += String(repeating: "=", count: (4 - encoded.count % 4) % 4)
        struct Reply: Decodable { let data: Kept? }
        return Data(base64Encoded: encoded).flatMap { try? JSONDecoder().decode(Reply.self, from: $0) }?.data
    }

    nonisolated func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                                totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        let id = downloadTask.taskIdentifier
        let kept = Self.kept(from: downloadTask.response)
        Task { @MainActor in Downloaded.shared.wrote(totalBytesWritten, of: kept, task: id) }
    }

    /// It goes on from where it was cut off: iOS kept `fileOffset` bytes, which count towards its progress.
    nonisolated func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didResumeAtOffset fileOffset: Int64,
                                expectedTotalBytes: Int64) {
        let id = downloadTask.taskIdentifier
        Task { @MainActor in
            guard let task = Downloaded.shared.task, task.taskIdentifier == id else { return }
            Downloaded.shared.resumedAt = fileOffset
        }
    }

    private func wrote(_ written: Int64, of kept: Kept?, task id: Int) {
        guard let task, task.taskIdentifier == id, let kept else { return }
        // Bytes keep coming: tries again start counting afresh. iOS counts from where it went on, or from the start.
        tries = 0
        pause = nil
        let written = written < resumedAt ? written + resumedAt : written
        if coming == nil {
            coming = kept
            measuring = Pace(making: kept.making, size: kept.size)
            watch(kept, task: id)
            let free = (try? Self.root.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?
                .volumeAvailableCapacityForImportantUsage ?? .max
            if Int64(kept.size) + 2_000_000_000 > free {
                let size = Int64(kept.size).formatted(.byteCount(style: .file))
                stop(task, because: "There isn’t room on this \(UIDevice.current.model): it needs about \(size).")
                return
            }
        }
        if measuring.wrote(Int(written)) { pace = measuring }
    }

    /// While the server re-encodes what is downloading, asks it every three seconds how far it has got, as long as the
    /// app is open. A helper that doesn't know the question (before Dec 7, 2026) isn't asked again.
    private func watch(_ kept: Kept, task id: Int) {
        watching?.cancel()
        guard kept.making?.encoded == true else { return }
        watching = Task {
            while !Task.isCancelled, task?.taskIdentifier == id {
                if UIApplication.shared.applicationState != .background {
                    do {
                        let reply: EncodingReply = try await Helper.call("making", ["id": kept.id], timeout: 10)
                        guard !Task.isCancelled, task?.taskIdentifier == id else { return }
                        measuring.encoding = reply.encoding
                        pace = measuring
                    } catch Helper.Failure.refused {
                        return
                    } catch {}
                }
                try? await Task.sleep(for: .seconds(3))
            }
        }
    }

    /// The file has come. It is moved and noted here and now: iOS takes it away when this returns, and may suspend
    /// the app before anything else runs.
    nonisolated func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        let id = downloadTask.taskIdentifier
        guard let description = downloadTask.taskDescription,
              let waiting = try? JSONDecoder().decode(Waiting.self, from: Data(description.utf8)) else { return }
        let status = (downloadTask.response as? HTTPURLResponse)?.statusCode ?? 0
        // 206: it went on from where it was cut off, and iOS joined what came before to it.
        guard status == 200 || status == 206, let kept = Self.kept(from: downloadTask.response) else {
            // A refusal's body is the helper's or the front door's reply, with words for the person.
            struct Refusal: Decodable { let message: String? }
            let message = (try? Data(contentsOf: location)).flatMap { try? JSONDecoder().decode(Refusal.self, from: $0) }?.message
            Task { @MainActor in Downloaded.shared.failed(waiting, task: id, message ?? "\(Helper.serverName) didn’t send it.", refused: message != nil) }
            return
        }
        guard Self.isWhole(location) else {
            Task { @MainActor in Downloaded.shared.failed(waiting, task: id, "\(Helper.serverName) stopped sending it part way.") }
            return
        }
        let folder = Self.arrived(kept.id)
        do {
            try? FileManager.default.removeItem(at: folder)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try FileManager.default.moveItem(at: location, to: folder.appending(path: "video.mp4"))
            try JSONEncoder().encode(Arrival(waiting: waiting, kept: kept)).write(to: folder.appending(path: "arrival.json"), options: .atomic)
        } catch {
            try? FileManager.default.removeItem(at: folder)
            Task { @MainActor in Downloaded.shared.failed(waiting, task: id, "There isn’t room on this \(UIDevice.current.model) for it.", refused: true) }
            return
        }
        Task { @MainActor in Downloaded.shared.arrived(Arrival(waiting: waiting, kept: kept), task: id) }
    }

    /// iOS hands over a transfer cut between two of the front door's chunks as if it had finished. An MP4 is a run of
    /// boxes, each giving its own size, and in a file cut short the last runs past its end.
    nonisolated private static func isWhole(_ file: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: file), let end = try? handle.seekToEnd() else { return false }
        defer { try? handle.close() }
        var at: UInt64 = 0
        while at < end {
            guard (try? handle.seek(toOffset: at)) != nil, let head = try? handle.read(upToCount: 16), head.count >= 8 else {
                return false
            }
            let number = { (bytes: Data) in bytes.reduce(UInt64(0)) { $0 << 8 | UInt64($1) } }
            var size = number(head.prefix(4))
            if size == 1 {     // A size too large for 32 bits follows the box's type.
                guard head.count == 16 else { return false }
                size = number(head.suffix(8))
            } else if size == 0 {
                return true     // The last box, to the end of the file.
            }
            guard size >= 8, size <= end - at else { return false }
            at += size
        }
        return end > 0
    }

    nonisolated func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        guard let error, let waiting = task.taskDescription.flatMap({ try? JSONDecoder().decode(Waiting.self, from: Data($0.utf8)) })
        else { return }
        let failure = error as NSError
        // Cancelled by the app itself: nothing to say. Closed for good by the person (swiped away), iOS cancels it too,
        // and hands back where it got to, to go on from at the next launch.
        let reason = failure.userInfo[NSURLErrorBackgroundTaskCancelledReasonKey] as? Int
        if (error as? URLError)?.code == .cancelled, reason != NSURLErrorCancelledReasonUserForceQuitApplication { return }
        let resume = failure.userInfo[NSURLSessionDownloadTaskResumeData] as? Data
        let words = (error as? URLError)?.code == .notConnectedToInternet || (error as? URLError)?.code == .networkConnectionLost
            ? "The connection to \(Helper.serverName) was lost." : "\(Helper.serverName) stopped sending it."
        // Kept at once: iOS may suspend the app before the main actor runs.
        if let resume { try? resume.write(to: Self.resumeFile(waiting.id), options: .atomic) }
        let id = task.taskIdentifier
        Task { @MainActor in Downloaded.shared.failed(waiting, task: id, words, canGoOn: resume != nil) }
    }

    /// At the server's door on the home network, its own certificate, checked as the calls check it (Helper.Pins).
    nonisolated func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge) async
        -> (URLSession.AuthChallengeDisposition, URLCredential?) {
        await Helper.Pins.shared.urlSession(session, didReceive: challenge)
    }

    nonisolated func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        Task { @MainActor in
            Downloaded.shared.woken?()
            Downloaded.shared.woken = nil
        }
    }

    private func arrived(_ arrival: Arrival, task id: Int) {
        if task?.taskIdentifier == id { task = nil }
        waiting.removeAll { $0.id == arrival.waiting.id }
        arrivals.append(arrival)
        save()
        Notifier.shared.downloaded(arrival.waiting.title, arrival.waiting.playable)
        // It's here: the server's copy can go.
        try? FileManager.default.removeItem(at: Self.resumeFile(arrival.waiting.id))
        soFar[arrival.waiting.id] = nil
        Helper.forgetSave(Self.fields(arrival.waiting))
        tries = 0
        startNext()
        finishNext()
    }

    /// Seconds before each try again of a download cut off while the server still answers.
    private static let again: [Double] = [3, 10, 30, 60, 120]

    /// Cut off part way, or refused. Out of reach, it waits and goes on by itself once the server answers. Cut off while
    /// the server answers, it is tried again five times, going on from where it got to (`canGoOn`) or from the start;
    /// a refusal (`refused`) isn't. Then it goes into the history with why.
    private func failed(_ wanted: Waiting, task id: Int, _ words: String, canGoOn: Bool = false, refused: Bool = false) {
        if let task, task.taskIdentifier != id, id != -1 {
            // An earlier task's. After the app was closed for good, iOS may hand back where that one got to only once
            // this launch has started it again from nothing: it goes on from there instead, when that is further.
            guard canGoOn, waiting.first?.id == wanted.id, resumedAt == 0,
                  task.countOfBytesReceived < Self.resumeOffset(wanted.id) ?? .max else { return }
            task.cancel()
            self.task = nil
            startNext()
            return
        }
        task = nil
        if canGoOn, pace.fraction > 0 { soFar[wanted.id] = pace.fraction }
        Task {
            let isThere = await Reach.shared.isThere()
            guard isThere, waiting.first?.id == wanted.id else { return }
            if !refused, tries < Self.again.count {
                pause = "Reconnecting"
                try? await Task.sleep(for: .seconds(Self.again[tries]))
                tries += 1
                pause = nil
                guard waiting.first?.id == wanted.id, task == nil else { return }
                startNext()
                return
            }
            tries = 0
            waiting.removeAll { $0.id == wanted.id }
            miss(wanted, words)
            forget(wanted)
            save()
            startNext()
        }
    }

    /// Kept for Downloads' history; with an alert, unless the person stopped it themselves.
    private func miss(_ wanted: Waiting, _ words: String, alert: Bool = true) {
        if alert { failure = "\(wanted.title) didn’t download. " + words }
        missed = Array(([Missed(waiting: wanted, words: words, date: .now)] + missed).prefix(30))
    }

    private func stop(_ task: URLSessionDownloadTask, because words: String) {
        task.cancel()
        self.task = nil
        if let first = waiting.first { failed(first, task: -1, words, refused: true) }
    }

    // MARK: Finishing

    /// One at a time, while the app is open.
    private func finishNext() {
        guard finishing == nil, !isUnreadable, UIApplication.shared.applicationState != .background, let first = arrivals.first else { return }
        finishing = Task {
            await finish(first)
            arrivals.removeAll { $0.kept.id == first.kept.id }
            finishing = nil
            finishNext()
            if arrivals.isEmpty {
                await fetchMissing()
                packNext()
            }
        }
    }

    /// Checks the file and keeps it, without the server, so it plays at once; its subtitles and poster come after.
    private func finish(_ arrival: Arrival) async {
        let folder = Self.arrived(arrival.kept.id)
        var kept = arrival.kept
        let tracks = kept.subtitles
        kept.subtitles = []
        // Jellyfin's file ends cleanly even when its encoding died part way: its length tells.
        let length = (try? await AVURLAsset(url: folder.appending(path: "video.mp4")).load(.duration).seconds) ?? 0
        guard abs(length - kept.duration) <= 15 else {
            try? FileManager.default.removeItem(at: folder)
            if await Reach.shared.isThere() {
                miss(arrival.waiting, "\(Helper.serverName) stopped sending it part way.")
            } else {
                waiting.insert(arrival.waiting, at: 0)     // The server went away: it comes again once it is back.
            }
            save()
            return
        }
        let home = Self.root.appending(path: kept.id)
        try? FileManager.default.removeItem(at: home)
        guard (try? FileManager.default.moveItem(at: folder, to: home)) != nil else { return }
        try? FileManager.default.removeItem(at: home.appending(path: "arrival.json"))
        let bytes = (try? home.appending(path: "video.mp4").resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? kept.size
        titles.removeAll { $0.id == arrival.waiting.id }
        titles.append(Title(id: arrival.waiting.id, kept: kept, picture: arrival.waiting.picture, bytes: bytes, added: .now,
                            place: kept.played ? 0 : kept.position, unsent: nil, unfetched: tracks, height: arrival.waiting.height ?? 0))
        save()
        showFiles()
    }

    /// Each download's text subtitles and poster that the server hasn't sent yet. A track it refuses is given up on;
    /// when it doesn't answer, they are asked for again the next time the app opens.
    private func fetchMissing() async {
        guard !isFetching else { return }
        isFetching = true
        defer { isFetching = false }
        for title in titles {
            let home = Self.folder(title)
            for track in title.unfetched {
                let text: String?
                do {
                    text = try await Helper.subtitles(id: title.kept.id, source: title.kept.source, index: track.index)
                } catch Helper.Failure.noAnswer {
                    return
                } catch {
                    text = nil
                }
                guard let index = titles.firstIndex(where: { $0.id == title.id }) else { break }     // Removed meanwhile.
                if let text, (try? Data(text.utf8).write(to: home.appending(path: "\(track.index).vtt"))) != nil {
                    titles[index].kept.subtitles.append(track)
                }
                titles[index].unfetched.removeAll { $0.index == track.index }
                save()
            }
            let poster = home.appending(path: "poster.png")
            if let picture = title.picture, !FileManager.default.fileExists(atPath: poster.path) {
                await Pictures.shared.load(picture)
                if let png = Pictures.shared[picture]?.pngData() { try? png.write(to: poster) }
            }
        }
    }

    // MARK: Packing

    /// Packs each download's subtitles into its file, one at a time while the app is open: new downloads once their
    /// subtitles have all come, and downloads from before packing, in place, without downloading them again. One
    /// that is playing waits until it stops.
    func packNext() {
        guard packing == nil, UIApplication.shared.applicationState != .background,
              let title = titles.first(where: { !$0.isPacked && $0.unfetched.isEmpty && !$0.kept.subtitles.isEmpty
                                                && ($0.packTries ?? 0) < 3 && !unpackable.contains($0.id) && !isPlaying($0) })
        else { return }
        packing = Task {
            await pack(title)
            packing = nil
            packNext()
        }
    }

    private func isPlaying(_ title: Title) -> Bool {
        Player.shared.playback.map { $0.isKept && $0.id == title.kept.id } ?? false
    }

    /// A new file with the picture, sound and subtitles takes the old one's place. It needs room for a second copy
    /// while it is written; without that, or if it fails, the overlay goes on drawing the subtitles.
    private func pack(_ title: Title) async {
        let indexes = title.kept.subtitles.map(\.index).sorted()
        let tracks = indexes.compactMap { index -> Packer.Track? in
            guard let track = title.kept.subtitles.first(where: { $0.index == index }),
                  let text = subtitles(of: title.kept.id, index: index) else { return nil }
            return Packer.Track(language: track.language, title: track.title, cues: Cue.all(text))
        }
        let free = (try? Self.root.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?
            .volumeAvailableCapacityForImportantUsage ?? 0
        guard tracks.count == indexes.count, Int64(title.bytes) + 1_000_000_000 < free else {
            unpackable.insert(title.id)
            return
        }
        guard let index = titles.firstIndex(where: { $0.id == title.id }) else { return }
        titles[index].packTries = (titles[index].packTries ?? 0) + 1
        save()
        let file = Self.file(title), destination = Self.folder(title).appending(path: "packing.mp4")
        // A few seconds more if the person leaves the app meanwhile; past them the copy
        // stops, and is made again next time.
        packingTime = UIApplication.shared.beginBackgroundTask(withName: "Packing subtitles") {
            MainActor.assumeIsolated { Downloaded.shared.endPackingTime() }
        }
        defer { endPackingTime() }
        do {
            try await Packer.pack(file, with: tracks, into: destination)
            guard let index = titles.firstIndex(where: { $0.id == title.id }), !isPlaying(title) else {
                throw Packer.Failure(description: "It was removed, or started playing, meanwhile.")
            }
            _ = try FileManager.default.replaceItemAt(file, withItemAt: destination)
            titles[index].packed = indexes
            titles[index].bytes = (try? file.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? titles[index].bytes
            save()
            showFiles()     // The new file, in the old one's place in Finder.
        } catch {
            try? FileManager.default.removeItem(at: destination)
            unpackable.insert(title.id)
        }
    }

    private func endPackingTime() {
        guard packingTime != .invalid else { return }
        UIApplication.shared.endBackgroundTask(packingTime)
        packingTime = .invalid
    }

    private func save() {
        guard !isUnreadable else { return }
        try? JSONEncoder().encode(Index(titles: titles, waiting: waiting, missed: missed, owed: owed)).write(to: Self.index, options: .atomic)
    }

    // MARK: Playing

    /// A downloaded title as the player plays it. Where the server answered lately, it is told where the person got to
    /// here and says where Jellyfin has them; otherwise it plays at once from where this phone last knew.
    func playback(of title: Title, fromStart: Bool) async -> Playback {
        var place = title.place
        if Helper.isAnswering, let seen = await exchange(title) {
            place = seen.played ? 0 : seen.position
            if let index = titles.firstIndex(where: { $0.id == title.id }), titles[index].unsent == nil {
                titles[index].place = place
                save()
            }
        }
        if place >= title.kept.duration * 0.9 { place = 0 }     // Watched to the end: from the start, as Jellyfin does.
        let kept = title.kept
        // The next episode where it is downloaded too, or where the server can stream it.
        let next = kept.next.flatMap { Helper.isAnswering || self.title(for: .episode($0.id)) != nil ? $0 : nil }
        // Its one audio, nothing to switch to: its language picks the subtitles.
        let language = await language(of: title)
        return Playback(what: kept.what, id: kept.id, session: "", source: kept.source, title: kept.title, subtitle: kept.subtitle,
                        url: Self.file(title), master: nil, mime: nil, bitrate: nil, sourceBitrate: nil,
                        position: fromStart ? 0 : place, duration: kept.duration, chapters: kept.chapters,
                        subtitles: title.isPacked ? [] : kept.subtitles, picture: title.picture, next: next, segments: kept.segments,
                        audio: language.isEmpty ? [] : [Playback.Audio(title: language, index: 0, language: language)],
                        audioIndex: language.isEmpty ? nil : 0, show: kept.show, original: kept.original, thumbnails: nil)
    }

    /// A download's audio language, as the helper said, else as its file has it ("" for none), which is then kept.
    private func language(of title: Title) async -> String {
        if let language = title.kept.language { return language }
        var code: String?
        if let track = try? await AVURLAsset(url: Self.file(title)).loadTracks(withMediaType: .audio).first {
            code = try? await track.load(.languageCode)
        }
        let language = code == "und" ? "" : code ?? ""
        if let index = titles.firstIndex(where: { $0.id == title.id }) {
            titles[index].kept.language = language
            save()
        }
        return language
    }

    /// The text of downloaded subtitles.
    func subtitles(of id: String, index: Int) -> String? {
        try? String(contentsOf: Self.root.appending(path: id).appending(path: "\(index).vtt"), encoding: .utf8)
    }

    /// Where the person is in a downloaded title (by Jellyfin's ID), watched here now.
    func note(_ position: Double, for id: String) {
        guard let index = titles.firstIndex(where: { $0.kept.id == id }) else { return }
        (titles[index].place, titles[index].unsent) = (position, .now)
        save()
    }

    /// Tells Jellyfin where the person got to in each title watched here since it last heard.
    func sendPlaces() async {
        for title in titles + owed where title.unsent != nil { _ = await exchange(title) }
    }

    /// Where the server has the person in what is downloaded, from a read of the library, the books or a show's
    /// episodes, kept as each title's place here, so offline the newest place shows and plays. Not over a place watched
    /// here that the server hasn't had yet. As the Mac's.
    func follow(_ action: String, _ reply: Data) {
        var places: [String: Double] = [:]
        var played: Set<String> = [], unplayed: Set<String> = []
        switch action {
        case "library":
            let library: Library? = try? Helper.decode(reply)
            for movie in library?.movies ?? [] { places["movie:\(movie.tmdbId)"] = movie.viewing.map { $0.played ? 0 : $0.position } ?? 0 }
            played = Set((library?.movies ?? []).filter { $0.viewing?.played == true }.map { "movie:\($0.tmdbId)" })
            unplayed = Set((library?.movies ?? []).filter { $0.viewing?.played == false }.map { "movie:\($0.tmdbId)" })
        case "episodes":
            let list: Episodes? = try? Helper.decode(reply)
            for episode in list?.episodes ?? [] { places["episode:" + episode.id] = episode.played ? 0 : episode.position }
            played = Set((list?.episodes ?? []).filter(\.played).map { "episode:" + $0.id })
            unplayed = Set((list?.episodes ?? []).filter { !$0.played }.map { "episode:" + $0.id })
        case "bookLibrary":
            let books: BookLibrary? = try? Helper.decode(reply)
            for audio in books?.books.compactMap(\.audiobook) ?? [] { places["book:" + audio.item] = audio.resumeAt ?? 0 }
        default:
            return
        }
        var changed = false
        for index in titles.indices where titles[index].unsent == nil {
            if let place = places[titles[index].id], place != titles[index].place { (titles[index].place, changed) = (place, true) }
        }
        for index in titles.indices where titles[index].unsent == nil {
            let title = titles[index]
            // Watched elsewhere since it came: not one that was already watched when it was downloaded, to watch again, nor
            // one marked as unwatched here just now, as this reply may have been asked for before that.
            if played.contains(title.id), title.watched == nil, !title.kept.played,
               unmarked[title.id].map({ $0.timeIntervalSinceNow < -120 }) ?? true {
                (titles[index].watched, changed) = (.now, true)
            }
            // Marked as unwatched elsewhere, or being watched again: Remove Watched leaves it here.
            if unplayed.contains(title.id), title.watched != nil || title.kept.played {
                (titles[index].watched, titles[index].kept.played, changed) = (nil, false, true)
            }
        }
        if changed {
            save()
            sweep()
        }
    }

    // MARK: Watched, and room

    /// A download played to its end here: kept as watched, for Remove Watched, and with Download Next Episode on, the
    /// episode after it downloads too, at the same height where it comes in that, else the nearest below. Out of reach of
    /// the server, it waits with the other downloads until the server answers.
    func watched(_ id: String) {
        guard let index = titles.firstIndex(where: { $0.kept.id == id }) else { return }
        if titles[index].watched == nil {
            titles[index].watched = .now
            save()
        }
        let title = titles[index]
        guard UserDefaults.standard.bool(forKey: "downloadNextEpisode"), let next = title.kept.next,
              state(of: .episode(next.id)) == .none else { return }
        // The show's episodes as the app last read them say what the next can be. Unread, the server picks the nearest to
        // the height asked for.
        let choices = Store.shared.episodes.values.lazy.flatMap(\.episodes).first { $0.id == next.id }?.choices ?? []
        let show = title.kept.subtitle.components(separatedBy: " · ").first ?? ""
        download(.episode(next.id, picture: title.picture), title: next.title, subtitle: show.isEmpty ? next.subtitle : "\(show) · \(next.subtitle)",
                 language: title.kept.language ?? "", height: DownloadChoice.nearest(title.height ?? 0, in: choices)?.height ?? title.height ?? 0)
    }

    /// Marked as unwatched: its tick goes, it starts from the beginning next, and Remove Watched leaves it here.
    func unwatched(_ playable: Playable) {
        guard let index = titles.firstIndex(where: { $0.id == Self.key(playable) }) else { return }
        unmarked[titles[index].id] = .now
        titles[index].watched = nil
        titles[index].kept.played = false
        (titles[index].place, titles[index].unsent) = (0, nil)
        save()
    }

    /// When a title was last marked as unwatched here, since the app opened.
    @ObservationIgnored private var unmarked: [Title.ID: Date] = [:]

    /// Removes the downloads watched long enough ago, as Settings' Remove Watched has it.
    func sweep() {
        for title in watched(removedBy: UserDefaults.standard.string(forKey: "removeWatched") ?? "never") { remove(title) }
    }

    /// The downloads a Remove Watched rule ("never", "now" or days) takes now: never one playing.
    func watched(removedBy rule: String) -> [Title] {
        guard let wait = rule == "now" ? 0 : Double(rule).map({ $0 * 86_400 }) else { return [] }
        return titles.filter { title in
            title.watched.map { Date.now.timeIntervalSince($0) >= wait } == true && !isPlaying(title)
                && Player.shared.playing.map(Self.key) != title.id
        }
    }

    /// Every download on this phone, and its downloaded ebooks, but not one playing.
    func removeAll() {
        for title in titles where !isPlaying(title) { remove(title) }
        Reader.shared.kept.forEach(Reader.shared.forget)
    }

    /// Bytes on this phone: movies, episodes, and audiobooks with the ebooks in `Books`.
    func space() -> (movies: Int, shows: Int, books: Int) {
        func total(_ kind: Playable.Kind) -> Int { titles.filter { $0.playable.kind == kind }.reduce(0) { $0 + $1.bytes } }
        let ebooks = FileManager.default.enumerator(at: Self.root.appending(path: "Books"), includingPropertiesForKeys: [.fileSizeKey])?
            .compactMap { ($0 as? URL).flatMap { try? $0.resourceValues(forKeys: [.fileSizeKey]).fileSize } }.reduce(0, +) ?? 0
        return (total(.movie), total(.episode), total(.book) + ebooks)
    }

    /// Room left on this phone, as iOS counts it for what the person asks for.
    static var free: Int64 {
        (try? root.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?.volumeAvailableCapacityForImportantUsage ?? 0
    }

    /// Sends the place watched here, if Jellyfin hasn't had it, and returns where Jellyfin has the person after: nil
    /// when the server didn't answer. Jellyfin keeps it only if nothing played the title since.
    private func exchange(_ title: Title) async -> Viewing? {
        let isBook = title.kept.what == "book"
        var fields: [String: Any] = ["id": title.kept.id, "position": title.unsent == nil ? NSNull() : title.place,
                                     "at": (title.unsent ?? .now).timeIntervalSince1970]
        if !isBook { fields.merge(["what": title.kept.what, "device": Helper.deviceName]) { $1 } }
        let seen: Viewing?
        do {
            seen = try await Helper.call(isBook ? "bookPlace" : "place", fields, timeout: 5)
        } catch Helper.Failure.refused {
            // A helper older than `bookPlace` refuses it: a book's place waits here for one that knows it.
            if isBook { return nil }
            seen = nil     // No longer in Jellyfin: there is nobody to tell.
        } catch {
            return nil
        }
        // Unless the person watched more here meanwhile.
        if title.unsent != nil {
            if let index = titles.firstIndex(where: { $0.id == title.id }), titles[index].unsent == title.unsent { titles[index].unsent = nil }
            owed.removeAll { $0.id == title.id && $0.unsent == title.unsent }
            save()
        }
        return seen
    }
}

/// One way a movie or an episode can download, from the helper's `choices`: the original (height 0), or a smaller
/// copy the server makes, HDR kept. As the Mac's.
nonisolated struct DownloadChoice: Codable, Hashable, Identifiable, Sendable {
    let height: Int
    /// What it is, as "Original · 4K · Dolby Vision" or "1440p · HDR10".
    let label: String
    /// About how large it comes to, in bytes.
    let size: Int
    /// The height the original's picture comes under, as 1080, or 2160 for 4K. Not from a helper before Dec 23, 2026.
    var own: Int?
    var id: Int { height }

    /// The height that suits this phone's screen: the standard one nearest its long side in pixels, as an iPhone 17
    /// Pro's 2622 comes to 1440. A 4K screen takes the original (0).
    @MainActor static var suited: Int {
        let screen = UIApplication.shared.connectedScenes.lazy.compactMap { ($0 as? UIWindowScene)?.screen }.first
        let long = screen.map { Int(max($0.nativeBounds.width, $0.nativeBounds.height)) } ?? 0
        return [(3840, 0), (2560, 1440), (1920, 1080), (1280, 720)].min { abs($0.0 - long) < abs($1.0 - long) }!.1
    }

    /// The one to take unless the person picks another: the copy that suits this screen, else the original, which is no
    /// larger than that.
    @MainActor static func best(of choices: [DownloadChoice]) -> DownloadChoice? {
        choices.first { $0.height == suited } ?? choices.first { $0.height == 0 }
    }

    /// The one Download takes at once, as Settings' download Quality has it; nil for Ask Each Time.
    @MainActor static func picked(of choices: [DownloadChoice]) -> DownloadChoice? {
        switch UserDefaults.standard.string(forKey: "downloadQuality") ?? "ask" {
        case "ask": nil
        case "best": best(of: choices)
        case let height: nearest(Int(height) ?? 0, in: choices)
        }
    }

    /// This height, else the nearest below it, else the original: which is what an original no larger than that comes as.
    static func nearest(_ height: Int, in choices: [DownloadChoice]) -> DownloadChoice? {
        let original = choices.first { $0.height == 0 }
        if let own = original?.own, own <= height { return original }
        return choices.filter { $0.height > 0 && $0.height <= height }.max { $0.height < $1.height } ?? original
    }
}

/// Downloads a movie or an episode to this phone from a menu of what it can be and about how large each is, the one
/// that suits this phone first, shows how far it has got with a square that stops it, and once it is here offers to
/// remove it, as the TV app's download button does. With no choices, as for a book, Download is the button itself.
struct DownloadButton: View {
    let playable: Playable
    let title, subtitle: String
    var language = ""
    let choices: [DownloadChoice]
    /// Beside a page's Play button: round glass. Otherwise an icon at the end of a row.
    var round = false
    /// A book's ebook, downloaded with its audiobook (Reader); Downloaded.remove removes it with it.
    var ebook: String?
    @State private var isAsking = false

    var body: some View {
        let downloads = Downloaded.shared
        Group {
            switch downloads.state(of: playable) {
            case .none:
                if let picked = DownloadChoice.picked(of: choices) {
                    Button {
                        downloads.download(playable, title: title, subtitle: subtitle, language: language, height: picked.height)
                    } label: {
                        look(Image(systemName: round ? "arrow.down" : "arrow.down.circle"))
                    }
                    .accessibilityLabel("Download")
                } else if let best = DownloadChoice.best(of: choices) {
                    Menu {
                        Section("Best for This \(UIDevice.current.model)") { item(best) }
                        Section { ForEach(choices.filter { $0 != best }) { item($0) } }
                    } label: {
                        look(Image(systemName: round ? "arrow.down" : "arrow.down.circle"))
                    }
                    .accessibilityLabel("Download")
                } else {
                    Button {
                        downloads.download(playable, title: title, subtitle: subtitle, language: language, height: 0)
                        if let ebook, !Reader.shared.kept.contains(ebook) { Task { await Reader.shared.keep(ebook, audio: playable.id, title: title) } }
                    } label: {
                        look(Image(systemName: round ? "arrow.down" : "arrow.down.circle"))
                    }
                    .accessibilityLabel("Download")
                }
            case .waiting:
                Button { downloads.cancel(playable) } label: { look(Ring(progress: 0)) }
            case .downloading(let progress):
                Button { downloads.cancel(playable) } label: { look(Ring(progress: progress)) }
            case .kept:
                let kept = downloads.title(for: playable)
                Menu {
                    Button("Remove Download…", systemImage: "trash", role: .destructive) { isAsking = true }
                } label: {
                    look(Image(systemName: round ? "checkmark" : "arrow.down.circle.fill"))
                }
                .accessibilityLabel("Downloaded")
                .asksToRemove(kept?.name ?? title, isPresented: $isAsking) { if let kept { downloads.remove(kept) } }
            }
        }
        .buttonStyle(.plain)
    }

    private func item(_ choice: DownloadChoice) -> some View {
        Button {
            Downloaded.shared.download(playable, title: title, subtitle: subtitle, language: language, height: choice.height)
        } label: {
            Text(choice.label)
            if choice.size > 0 { Text((choice.height > 0 ? "About " : "") + Int64(choice.size).formatted(.byteCount(style: .file))) }
        }
    }

    private func look(_ icon: some View) -> some View {
        Group {
            if round {
                Self.look(icon)
            } else {
                icon.font(.title2).keepsToItsRoom().foregroundStyle(.tint).frame(width: 44, height: 44).contentShape(.circle)
            }
        }
    }

    /// Round glass, beside a page's Play button.
    static func look(_ icon: some View) -> some View {
        icon.font(.title3.weight(.semibold)).keepsToItsRoom()
            .frame(width: 50, height: 50).glassEffect(.regular.interactive(), in: .circle).contentShape(.circle)
    }

    /// How far a download has got, with a square to stop it, as Apple's apps draw it.
    private struct Ring: View {
        let progress: Double

        var body: some View {
            ZStack {
                Circle().stroke(.quaternary, lineWidth: 2.5)
                Circle().trim(from: 0, to: progress).stroke(.tint, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                RoundedRectangle(cornerRadius: 2).fill(.tint).frame(width: 7, height: 7)
            }
            .frame(width: 22, height: 22)
            .animation(.linear(duration: 0.3), value: progress)
            .accessibilityElement()
            .accessibilityLabel("Stop Download")
            .accessibilityValue(percentDone(progress))
        }
    }
}

extension Downloaded.Title {
    /// What a question calls it: an episode goes by its show, "Slow Horses · S1 E3".
    var name: String { playable.kind == .episode && !kept.subtitle.isEmpty ? kept.subtitle : kept.title }
}

extension EnvironmentValues {
    /// Asks before a download goes, by its name, on what the menu it was chosen in belongs to (`asksBeforeRemoving`). With
    /// nowhere to ask, it goes at once.
    @Entry var removeDownload: (String, @escaping () -> Void) -> Void = { _, remove in remove() }
}

extension View {
    /// The question before a download goes, on the button, card or row it was chosen on: a movie, an episode or an
    /// audiobook takes as long to come again as it did the first time, and nothing comes again while the server is away.
    /// An ebook alone is back in moments, so with the server there it goes at once.
    func asksToRemove(_ name: String, isPresented: Binding<Bool>, remove: @escaping () -> Void) -> some View {
        confirmationDialog("Remove “\(name)” from this \(Helper.device)?", isPresented: isPresented, titleVisibility: .visible) {
            Button("Remove Download", role: .destructive, action: remove)
        } message: {
            Text(Reach.shared.isOnline ? "Downloading it again takes about as long as it did the first time. It stays on \(Helper.serverName)."
                                       : "It can download again once \(Helper.serverName) is back.")
        }
    }

    /// For what has a menu with `DownloadItems` or `BookDownloadItems` in it: their Remove Download… asks here.
    func asksBeforeRemoving() -> some View { modifier(AskingInMenus()) }
}

private struct AskingInMenus: ViewModifier {
    @State private var name = ""
    @State private var remove: () -> Void = {}
    @State private var isAsking = false

    func body(content: Content) -> some View {
        content
            .environment(\.removeDownload, { name, remove in (self.name, self.remove, isAsking) = (name, remove, true) })
            .asksToRemove(name, isPresented: $isAsking, remove: remove)
    }
}

/// A download's menu: `items`, then Remove Download…, which a row offers as it is swiped too.
struct RemovingMenu<Items: View>: ViewModifier {
    let name: String
    var swipes = false
    let remove: () -> Void
    @ViewBuilder let items: () -> Items
    @State private var isAsking = false

    func body(content: Content) -> some View {
        content
            .swipeActions { if swipes { Button("Remove", systemImage: "trash") { isAsking = true }.tint(.red) } }
            .contextMenu {
                items()
                Button("Remove Download…", systemImage: "trash", role: .destructive) { isAsking = true }
            }
            .asksToRemove(name, isPresented: $isAsking, remove: remove)
    }
}
