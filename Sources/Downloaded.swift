import AVFoundation
import os
import SwiftUI
import VideoToolbox

/// The helper's `download` reply: what the player shows of a movie or an episode, where Jellyfin had the person, and
/// about how large the file will be.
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

/// Movies, episodes and audiobooks downloaded to this Mac, to watch and listen to while the server can't be reached, as
/// the TV app keeps its downloads. One downloads at a time. Each is a folder with the file, its poster and its text subtitles, in
/// Application Support; under the stand-in for the server, beside the stand-in's state. The subtitles are packed into
/// the file once they have come (`Packer`), so Apple's menu lists them, and the overlay still draws them from their
/// files. The file has the original picture, HDR and Dolby Vision kept, wherever this Mac plays it (`plays`), or is a
/// smaller copy the server makes at the height the person picks, HDR kept (`DownloadChoice`). An audiobook is one file
/// of AAC sound with its chapters. Through the front door, a download cut off part way (the network dropped, the Mac
/// slept or the app quit) goes on from where it got to: the part that came is kept in its own folder (`partial`), with
/// the tag the front door gave it, and the front door, which keeps what it makes, sends only the rest. The list of
/// what waits is kept too (waiting.json), so a download carries on when the app opens again.
@Observable final class Downloaded {
    static let shared = Downloaded()

    /// What this Mac plays as it is, sent with each download: HEVC and AV1 where its hardware decodes them, and every
    /// kind of HDR, which Apple's player maps to an SDR screen. As the phone's.
    nonisolated static let plays = ["hdr10", "hlg", "dolbyVision"]
        + (VTIsHardwareDecodeSupported(kCMVideoCodecType_HEVC) ? ["hevc"] : [])
        + (VTIsHardwareDecodeSupported(kCMVideoCodecType_AV1) ? ["av1"] : [])

    nonisolated struct Title: Codable, Identifiable, Sendable {
        /// What the library's buttons play: "movie:<TMDB number>", "episode:<Jellyfin ID>" or "book:<Audiobookshelf ID>".
        let id: String
        var kept: Kept
        let picture: String?
        var bytes: Int
        let added: Date
        /// Where the person is, as this Mac last knew it, and when they watched it here
        /// while Jellyfin hasn't been told.
        var place: Double
        var unsent: Date?
        /// The subtitles packed into the file, by index; nil before they are. As the phone's.
        var packed: [Int]? = nil
        /// How many times packing started, kept before each try: one that brought the app down isn't tried for ever.
        var packTries: Int? = nil

        /// Every subtitle file is in the file too, so Apple's menu lists them.
        var isPacked: Bool { packed == kept.subtitles.map(\.index).sorted() }
        /// The picture's height as asked for (0 for the original); nil for one downloaded before Dec 8, 2026.
        var height: Int? = nil
        /// When it was played to the end, here or per Jellyfin, for Remove Watched.
        var watched: Date? = nil
        /// Played to the end, here or elsewhere, and not begun again. Past nine tenths of it is the end, as in Jellyfin.
        var isWatched: Bool { place > 0 ? place >= kept.duration * 0.9 : watched != nil || kept.played }

        var card: String { "kept:" + id }

        var playable: Playable {
            let parts = id.split(separator: ":", maxSplits: 1).map(String.init)
            return Playable(kind: Playable.Kind(rawValue: parts[0]) ?? .movie, id: parts.last ?? "", picture: picture)
        }
    }

    struct Waiting: Identifiable, Equatable {
        let playable: Playable
        let title, subtitle, language: String
        /// The picture's height in a smaller copy, 0 for the original.
        let height: Int
        var id: String { Downloaded.key(playable) }
        var card: String { "waiting:" + id }

        /// As waiting.json keeps it.
        nonisolated struct Kept: Codable {
            let id: String
            let picture: String?
            let title, subtitle, language: String
            let height: Int
        }

        var kept: Kept { Kept(id: id, picture: playable.picture, title: title, subtitle: subtitle, language: language, height: height) }

        init(playable: Playable, title: String, subtitle: String, language: String, height: Int) {
            (self.playable, self.title, self.subtitle, self.language, self.height) = (playable, title, subtitle, language, height)
        }

        init(_ kept: Kept) {
            let parts = kept.id.split(separator: ":", maxSplits: 1).map(String.init)
            self.init(playable: Playable(kind: Playable.Kind(rawValue: parts[0]) ?? .movie, id: parts.last ?? "", picture: kept.picture),
                      title: kept.title, subtitle: kept.subtitle, language: kept.language, height: kept.height)
        }
    }

    /// What of the first one waiting has come, kept beside its part of the file (about.json): the front door's tag for
    /// it, and about how large it will be.
    nonisolated struct Partial: Codable {
        var tag: String?
        var size: Int
    }

    enum State: Equatable {
        case none, waiting, downloading(Double), kept
    }

    private(set) var titles: [Title] = []
    /// Asked for and not yet downloaded, in order: the first is downloading.
    private(set) var waiting: [Waiting] = [] {
        didSet { if waiting != oldValue { saveWaiting() } }
    }
    /// Why the first one waiting isn't coming just now, when it was cut off and is tried again: "Reconnecting".
    private(set) var pause: String?
    /// How the first one waiting is coming: how far, how fast, and how far the server has re-encoded it.
    private(set) var pace = Pace()
    /// How far the first one waiting has got.
    var progress: Double { pace.fraction }
    /// Why the last download didn't finish, for the window's alert.
    var failure: String?
    /// The one Remove Download was chosen for, which the main window asks about.
    var removing: Removal?
    @ObservationIgnored private var task: Task<Void, Never>?
    /// `pace` as it is measured, given to `pace` twice a second at most.
    @ObservationIgnored private var measuring = Pace()
    /// Asks the server how far it has re-encoded what is downloading, while it re-encodes it.
    @ObservationIgnored private var watching: Task<Void, Never>?
    @ObservationIgnored private var packing: Task<Void, Never>?
    /// Downloads whose subtitles didn't pack this time the app is open: they are tried again the next.
    @ObservationIgnored private var unpackable: Set<String> = []

    static let root: URL = {
        let environment = ProcessInfo.processInfo.environment
        guard environment["MEDIA_MANAGER_SSH"] != nil else {
            return .applicationSupportDirectory.appending(path: "\(AppID.name)/Downloaded")
        }
        let beside = environment["MEDIA_MANAGER_FIXTURE_STATE"].map { URL(filePath: $0).deletingLastPathComponent() }
        return (beside ?? .temporaryDirectory).appending(path: "media-manager-downloaded")
    }()
    private static let index = root.appending(path: "index.json")
    private static let waitingIndex = root.appending(path: "waiting.json")
    /// Downloads removed with a place the server hasn't had: kept (owed.json) until it answers for each.
    private static let owedIndex = root.appending(path: "owed.json")
    @ObservationIgnored private var owed: [Title] = [] {
        didSet { try? JSONEncoder().encode(owed).write(to: Self.owedIndex, options: .atomic) }
    }
    /// The list of downloads (index.json) was there and couldn't be read, as one a later build kept can be. It is left
    /// as it is, with every download, for a build that reads it: nothing is kept over it, and nothing downloads.
    private(set) var isUnreadable = false
    /// Says so: in the first window to open each time the app runs, and when a download is asked for.
    var isSayingUnreadable = false
    static let unreadable = "Prism can’t read its list of downloads on this Mac. They are still here, and nothing new downloads until it can."

    /// A list as it was kept: nil when its file isn't there yet. Throws when the file is there and can't be read.
    private static func read<Value: Decodable>(_ file: URL) throws -> Value? {
        guard FileManager.default.fileExists(atPath: file.path) else { return nil }
        return try JSONDecoder().decode(Value.self, from: Data(contentsOf: file))
    }

    private init() {
        do { titles = try Self.read(Self.index) ?? [] } catch { (isUnreadable, isSayingUnreadable) = (true, true) }
        titles.removeAll { !FileManager.default.fileExists(atPath: Self.file($0).path) }
        let owing: [Title]? = try? Self.read(Self.owedIndex) ?? []
        owed = owing ?? []
        let kept: [Waiting.Kept]? = try? Self.read(Self.waitingIndex) ?? []
        waiting = (kept ?? []).map(Waiting.init).filter { wanted in !titles.contains { $0.id == wanted.id } }
        // A part of a download that isn't waiting to go on never finished: the app quit, or crashed, while it came.
        // Nothing else in the folder goes: a folder neither list names may be a download one of them lost. And nothing
        // goes while either list couldn't be read.
        if !isUnreadable, kept != nil {
            let wanted = Set(waiting.map { Self.partial($0).lastPathComponent })
            for name in (try? FileManager.default.contentsOfDirectory(atPath: Self.root.path)) ?? []
            where name.hasPrefix("partial-") && !wanted.contains(name) {
                try? FileManager.default.removeItem(at: Self.root.appending(path: name))
            }
        }
        for title in titles {
            for suffix in ["mp4", "m4v", "mov"] {     // A packing the app quit during.
                try? FileManager.default.removeItem(at: Self.folder(title).appending(path: "packing.\(suffix)"))
            }
            if let picture = title.picture, let image = NSImage(contentsOf: Self.folder(title).appending(path: "poster.png")) {
                Pictures.shared.keep(image, as: picture)
            }
        }
        packNext()     // Downloads from before packing, in place.
        // What was coming when the app quit goes on from where it got to.
        if !waiting.isEmpty { Task { startNext() } }
    }

    static func key(_ playable: Playable) -> String { playable.kind.rawValue + ":" + playable.id }
    private static func folder(_ title: Title) -> URL { root.appending(path: title.kept.id) }
    private static func file(_ title: Title) -> URL { folder(title).appending(path: "video.mp4") }
    /// Where a download waiting keeps what has come of it, until it is whole.
    private static func partial(_ wanted: Waiting) -> URL {
        root.appending(path: "partial-" + wanted.id.replacing(":", with: "-"))
    }

    func title(for playable: Playable) -> Title? { titles.first { $0.id == Self.key(playable) } }
    /// While it is still to come, or coming.
    func wanted(_ playable: Playable) -> Waiting? { waiting.first { $0.id == Self.key(playable) } }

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
        if waiting.first?.id == key, task != nil, pause == nil { return .downloading(progress) }
        return waiting.contains { $0.id == key } ? .waiting : .none
    }

    /// How far a download that was cut off part way had come, while it waits to go on: nil for one that hasn't started.
    func soFar(of playable: Playable) -> Double? {
        guard let wanted = waiting.first(where: { $0.id == Self.key(playable) }), state(of: playable) == .waiting,
              let about = Self.partialAbout(wanted), about.size > 0 else { return nil }
        let have = Self.had(wanted)
        return have > 0 ? min(Double(have) / Double(about.size), 0.99) : nil
    }

    /// What a waiting download's row says while it doesn't come: out of reach, that it waits for the server; cut off
    /// and tried again, "Reconnecting"; else "Waiting".
    func waitingWords(for wanted: Waiting) -> String {
        !Reach.shared.isOnline ? "Waiting for \(Helper.serverName)" : waiting.first?.id == wanted.id ? pause ?? "Waiting" : "Waiting"
    }

    /// `language` picks the audio, as the show's remembered language does when it streams; "" takes Settings' audio
    /// language, and Original there the original language. `height` is one of its `DownloadChoice`s.
    func download(_ playable: Playable, title: String, subtitle: String, language: String = "", height: Int) {
        guard state(of: playable) == .none else { return }
        guard !isUnreadable else { return isSayingUnreadable = true }
        let preferred = Preferences.shared.values.audioLanguage
        let language = language.isEmpty && preferred != "original" && playable.kind != .book ? preferred : language
        waiting.append(Waiting(playable: playable, title: title, subtitle: subtitle, language: language, height: height))
        startNext()
    }

    func cancel(_ playable: Playable) {
        let key = Self.key(playable)
        if waiting.first?.id == key, let task {
            task.cancel()
        } else if let wanted = waiting.first(where: { $0.id == key }) {
            waiting.removeAll { $0.id == key }
            forget(wanted)
        }
    }

    /// A download no longer wanted: what came of it goes, and so does the server's copy.
    private func forget(_ wanted: Waiting) {
        try? FileManager.default.removeItem(at: Self.partial(wanted))
        Helper.forgetSave(Self.fields(wanted))
    }

    private func saveWaiting() {
        try? FileManager.default.createDirectory(at: Self.root, withIntermediateDirectories: true)
        try? JSONEncoder().encode(waiting.map(\.kept)).write(to: Self.waitingIndex, options: .atomic)
    }

    func remove(_ title: Title) {
        // Its place still goes to Jellyfin: now, or when the server next answers.
        if title.unsent != nil {
            owed = owed.filter { $0.id != title.id } + [title]
            Task { _ = await exchange(title) }
        }
        // A book's ebook goes with its audiobook.
        if title.playable.kind == .book,
           let ebook = BookShelf.shared.books?.first(where: { $0.audiobook?.item == title.playable.id })?.ebook {
            Reader.shared.forget(ebook.item)
        }
        titles.removeAll { $0.id == title.id }
        save()
        try? FileManager.default.removeItem(at: Self.folder(title))
    }

    // MARK: Downloading

    /// The server answers again: a download it cut off starts again.
    func reachable() { startNext() }

    private func startNext() {
        guard task == nil, !isUnreadable, Reach.shared.isOnline, let first = waiting.first else { return }
        (pace, measuring, pause) = (Pace(), Pace(), nil)
        task = Task {
            let waits = await fetch(first)
            watching?.cancel()
            task = nil
            pause = nil
            if waits { return }
            waiting.removeAll { $0.id == first.id }
            startNext()
        }
    }

    /// The request for a download, the same each time it is asked for, so the front door finds what it kept of it.
    private static func fields(_ wanted: Waiting) -> sending [String: Any] {
        ["what": wanted.playable.kind.rawValue, "device": Player.device, "language": wanted.language,
         "id": wanted.playable.kind == .movie ? Int(wanted.playable.id) ?? 0 : wanted.playable.id,
         "plays": plays, "height": wanted.height]
    }

    /// How many bytes of a download waiting have come.
    private static func had(_ wanted: Waiting) -> Int {
        (try? partial(wanted).appending(path: "video.mp4").resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
    }

    private static func partialAbout(_ wanted: Waiting) -> Partial? {
        (try? Data(contentsOf: partial(wanted).appending(path: "about.json"))).flatMap { try? JSONDecoder().decode(Partial.self, from: $0) }
    }

    /// Seconds before each try again of a download cut off while the server still answers.
    private static let tries: [Double] = [3, 10, 30, 60, 120]

    /// Returns whether it waits for the server, which went away part way. Cut off while the server still answers, it
    /// is tried again, going on from where it got to, until five tries in a row bring nothing; a refusal, a file that
    /// isn't whole, or no room end it.
    private func fetch(_ wanted: Waiting) async -> Bool {
        var again = 0
        while true {
            let had = Self.had(wanted)
            do {
                try await fetchOnce(wanted)
                return false
            } catch is CancellationError {
                forget(wanted)
                return false
            } catch let error as Helper.Failure where error.isNoAnswer {
                // Cut off: by the server going away, it waits and goes on by itself once the server answers.
                if await !Reach.shared.isThere() { return true }
                if Self.had(wanted) > had { again = 0 }     // It got further: the tries start over.
                guard again < Self.tries.count else {
                    failure = "\(wanted.title) didn’t download. " + error.localizedDescription
                    break
                }
                pause = "Reconnecting"
                do { try await Task.sleep(for: .seconds(Self.tries[again])) } catch {
                    forget(wanted)
                    return false
                }
                again += 1
                pause = nil
                (pace, measuring) = (Pace(), Pace())
            } catch {
                failure = "\(wanted.title) didn’t download. " + error.localizedDescription
                break
            }
        }
        forget(wanted)
        return false
    }

    /// One try: the file from where it got to, its subtitles and poster, then it is kept. Throws `Helper.Failure.noAnswer`
    /// when cut off, keeping what came.
    private func fetchOnce(_ wanted: Waiting) async throws {
        let partial = Self.partial(wanted)
        // Not while it downloads: a Mac asleep drops the link.
        let activity = ProcessInfo.processInfo.beginActivity(options: [.idleSystemSleepDisabled, .userInitiated],
                                                             reason: "Downloading \(wanted.title)")
        defer { ProcessInfo.processInfo.endActivity(activity) }
        let id = wanted.id, root = Self.root, video = partial.appending(path: "video.mp4")
        try FileManager.default.createDirectory(at: partial, withIntermediateDirectories: true)
        let about = partial.appending(path: "about.json")
        let noted = Self.partialAbout(wanted)
        let have = noted?.tag == nil ? 0 : (try? video.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
        let tag = OSAllocatedUnfairLock<String?>(initialState: nil)
        var kept: Kept = try await Helper.save(Self.fields(wanted), into: video, tag: noted?.tag) { given in
            tag.withLock { $0 = given }
        } start: { kept in
            let free = (try? root.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?
                .volumeAvailableCapacityForImportantUsage ?? .max
            guard Int64(max(kept.size - have, 0)) + 2_000_000_000 <= free else {
                let size = Int64(kept.size).formatted(.byteCount(style: .file))
                throw Helper.Failure.refused("There isn’t room on this Mac: it needs about \(size).")
            }
            // Kept before any of the file comes, so it can go on after a quit: the tag it comes under, and its size.
            try? JSONEncoder().encode(Partial(tag: tag.withLock { $0 }, size: kept.size)).write(to: about, options: .atomic)
            Task { @MainActor in
                if Downloaded.shared.waiting.first?.id == id { Downloaded.shared.started(kept) }
            }
        } progress: { bytes in
            Task { @MainActor in
                if Downloaded.shared.waiting.first?.id == id { Downloaded.shared.wrote(bytes) }
            }
        }
        // Text subtitles, as files.
        var subtitles: [Playback.Subtitles] = []
        for track in kept.subtitles {
            let text = try? await Helper.subtitles(id: kept.id, source: kept.source, index: track.index)
            if let text, (try? Data(text.utf8).write(to: partial.appending(path: "\(track.index).vtt"))) != nil {
                subtitles.append(track)
            }
        }
        kept.subtitles = subtitles
        try Task.checkCancellation()
        // Ended early but cleanly, between two of the front door's pieces: it goes on from where it got to.
        guard Self.isWhole(video) else { throw Helper.Failure.noAnswer }
        // Jellyfin's file ends cleanly even when its encoding died part way: its length tells.
        let length = try await AVURLAsset(url: video).load(.duration).seconds
        guard abs(length - kept.duration) <= 15 else { throw Helper.Failure.refused("\(Helper.serverName) stopped sending it part way.") }
        if let picture = wanted.playable.picture {
            await Pictures.shared.load(picture)
            if let tiff = Pictures.shared[picture]?.tiffRepresentation,
               let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
                try? png.write(to: partial.appending(path: "poster.png"))
            }
        }
        try Task.checkCancellation()
        try? FileManager.default.removeItem(at: about)
        let folder = root.appending(path: kept.id)
        try? FileManager.default.removeItem(at: folder)
        try FileManager.default.moveItem(at: partial, to: folder)
        let bytes = (try? folder.appending(path: "video.mp4").resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? kept.size
        titles.removeAll { $0.id == id }
        titles.append(Title(id: id, kept: kept, picture: wanted.playable.picture, bytes: bytes, added: .now,
                            place: kept.played ? 0 : kept.position, unsent: nil, height: wanted.height))
        save()
        Notifier.shared.downloaded(wanted.title, wanted.playable)
        Helper.forgetSave(Self.fields(wanted))     // It's here: the server's copy can go.
        packNext()
    }

    /// An MP4 is a run of boxes, each giving its own size, and in a file cut short the last runs past its end. As the
    /// phone's.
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

    private func started(_ kept: Kept) {
        measuring = Pace(making: kept.making, size: kept.size)
        pace = measuring
        watching?.cancel()
        guard kept.making?.encoded == true else { return }
        // Every three seconds, while it re-encodes. A helper that doesn't know the question (before Dec 7, 2026) isn't
        // asked again.
        watching = Task {
            while !Task.isCancelled {
                do {
                    let reply: EncodingReply = try await Helper.call("making", ["id": kept.id], timeout: 10)
                    guard !Task.isCancelled else { return }
                    measuring.encoding = reply.encoding
                    pace = measuring
                } catch Helper.Failure.refused {
                    return
                } catch {}
                try? await Task.sleep(for: .seconds(3))
            }
        }
    }

    private func wrote(_ bytes: Int) {
        if measuring.wrote(bytes) { pace = measuring }
    }

    // MARK: Packing

    /// Packs each download's subtitles into its file, one at a time, as the phone does: a new download once its
    /// subtitles have come, and downloads from before packing, in place, without downloading them again. One that is
    /// playing waits until it stops (`Player.stop`).
    func packNext() {
        guard packing == nil,
              let title = titles.first(where: { !$0.isPacked && !$0.kept.subtitles.isEmpty && ($0.packTries ?? 0) < 3
                                                && !unpackable.contains($0.id) && !isPlaying($0) }) else { return }
        packing = Task {
            await pack(title)
            packing = nil
            packNext()
        }
    }

    /// Its file playing, or starting to.
    private func isPlaying(_ title: Title) -> Bool {
        Player.shared.playback.map { $0.isKept && $0.id == title.kept.id } ?? false || Player.shared.playing.map(Self.key) == title.id
    }

    /// A new file with the picture, sound and subtitles takes the old one's place. The subtitle files stay, for the
    /// overlay, which draws them in the person's caption style. It needs room for a second copy while it is written;
    /// without that, or if it fails, Apple's menu offers only what macOS makes from the sound, as before.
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
        // Not asleep part way: the copy would stop until the Mac wakes.
        let activity = ProcessInfo.processInfo.beginActivity(options: [.idleSystemSleepDisabled, .userInitiated],
                                                             reason: "Packing subtitles into \(title.kept.title)")
        defer { ProcessInfo.processInfo.endActivity(activity) }
        do {
            try await Packer.pack(file, with: tracks, into: destination)
            guard let index = titles.firstIndex(where: { $0.id == title.id }) else { throw Packer.Failure(description: "It was removed.") }
            // Started playing meanwhile: it waits until it stops, and this try doesn't count.
            guard !isPlaying(title) else {
                try? FileManager.default.removeItem(at: destination)
                titles[index].packTries = max((titles[index].packTries ?? 1) - 1, 0)
                save()
                return
            }
            _ = try FileManager.default.replaceItemAt(file, withItemAt: destination)
            titles[index].packed = indexes
            titles[index].bytes = (try? file.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? titles[index].bytes
            save()
        } catch {
            try? FileManager.default.removeItem(at: destination)
            unpackable.insert(title.id)
        }
    }

    private func save() {
        guard !isUnreadable else { return }
        try? FileManager.default.createDirectory(at: Self.root, withIntermediateDirectories: true)
        try? JSONEncoder().encode(titles).write(to: Self.index, options: .atomic)
    }

    // MARK: Playing

    /// A downloaded title as the player plays it. Where the server answered lately, it is told where the person got to
    /// here and says where Jellyfin has them; otherwise it plays at once from where this Mac last knew.
    func playback(of title: Title, fromStart: Bool) async -> Playback {
        var place = title.place
        if Helper.isAnswering, let seen = await exchange(title, timeout: 3) {     // Play waits no longer for it.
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
                        url: Self.file(title), mime: nil, bitrate: nil, sourceBitrate: nil, position: fromStart ? 0 : place,
                        duration: kept.duration, chapters: kept.chapters, subtitles: kept.subtitles, picture: title.picture,
                        next: next, segments: kept.segments,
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
    /// here that the server hasn't had yet.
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
    /// the server, it waits with the other downloads until the server answers. As the phone's.
    func watched(_ id: String) {
        guard let index = titles.firstIndex(where: { $0.kept.id == id }) else { return }
        if titles[index].watched == nil {
            titles[index].watched = .now
            save()
        }
        let title = titles[index]
        guard UserDefaults.standard.bool(forKey: "downloadNextEpisode"), let next = title.kept.next,
              state(of: .episode(next.id)) == .none else { return }
        let show = OnThisMac.names(title.kept.title, title.kept.subtitle, .episode).0
        Task {
            // The show's episodes say what the next can be: its show is found in the library by name. Unread, the server
            // picks the nearest to the height asked for.
            struct Rows: Decodable {
                struct Row: Decodable { let id: String; let choices: [DownloadChoice] }
                let episodes: [Row]
            }
            var choices: [DownloadChoice] = []
            if Reach.shared.isOnline, let tvdb = LibraryStore.shared.library?.shows?.first(where: { $0.title == show })?.tvdbId,
               let rows: Rows = try? await Helper.call("episodes", ["tvdb": tvdb], timeout: 40) {
                choices = rows.episodes.first { $0.id == next.id }?.choices ?? []
            }
            download(.episode(next.id, picture: title.picture), title: next.title,
                     subtitle: show.isEmpty ? next.subtitle : "\(show) · \(next.subtitle)", language: title.kept.language ?? "",
                     height: DownloadChoice.nearest(title.height ?? 0, in: choices)?.height ?? title.height ?? 0)
        }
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

    /// Removes the downloads watched long enough ago, as Settings' Remove watched has it.
    func sweep() {
        for title in watched(removedBy: UserDefaults.standard.string(forKey: "removeWatched") ?? "never") { remove(title) }
    }

    /// The downloads a Remove watched rule ("never", "now" or days) takes now: never one playing.
    func watched(removedBy rule: String) -> [Title] {
        guard let wait = rule == "now" ? 0 : Double(rule).map({ $0 * 86_400 }) else { return [] }
        return titles.filter { $0.watched.map { Date.now.timeIntervalSince($0) >= wait } == true && !isPlaying($0) }
    }

    /// Every download on this Mac, and its downloaded ebooks, but not one playing.
    func removeAll() {
        for title in titles where !isPlaying(title) { remove(title) }
        Reader.shared.kept.forEach(Reader.shared.forget)
    }

    /// Bytes on this Mac: movies, episodes, and audiobooks with the ebooks in `Books`.
    func space() -> (movies: Int, shows: Int, books: Int) {
        func total(_ kind: Playable.Kind) -> Int { titles.filter { $0.playable.kind == kind }.reduce(0) { $0 + $1.bytes } }
        let ebooks = FileManager.default.enumerator(at: Reader.keptRoot, includingPropertiesForKeys: [.fileSizeKey])?
            .compactMap { ($0 as? URL).flatMap { try? $0.resourceValues(forKeys: [.fileSizeKey]).fileSize } }.reduce(0, +) ?? 0
        return (total(.movie), total(.episode), total(.book) + ebooks)
    }

    /// Room left on this Mac's drive, as macOS counts it for what the person asks for.
    static var free: Int64 {
        (try? URL.homeDirectory.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?
            .volumeAvailableCapacityForImportantUsage ?? 0
    }

    /// Sends the place watched here, if Jellyfin hasn't had it, and returns where Jellyfin has the person after: nil
    /// when the server didn't answer. Jellyfin keeps it only if nothing played the title since. A book's goes to
    /// Audiobookshelf (`bookPlace`), by the same rule.
    private func exchange(_ title: Title, timeout: TimeInterval = 10) async -> Viewing? {
        let isBook = title.kept.what == "book"
        var fields: [String: Any] = ["id": title.kept.id, "position": title.unsent == nil ? NSNull() : title.place,
                                     "at": (title.unsent ?? .now).timeIntervalSince1970]
        if !isBook { fields.merge(["what": title.kept.what, "device": Player.device]) { $1 } }
        let seen: Viewing?
        do {
            seen = try await Helper.call(isBook ? "bookPlace" : "place", fields, timeout: timeout)
        } catch Helper.Failure.refused {
            // A helper older than `bookPlace` refuses it: a book's place waits here for one that knows it.
            if isBook { return nil }
            seen = nil     // No longer in Jellyfin: there is nobody to tell.
        } catch {
            return nil
        }
        // Unless the person watched more here meanwhile.
        if title.unsent != nil, let index = titles.firstIndex(where: { $0.id == title.id }), titles[index].unsent == title.unsent {
            titles[index].unsent = nil
            save()
        }
        if title.unsent != nil { owed.removeAll { $0.id == title.id && $0.unsent == title.unsent } }
        return seen
    }
}

/// One way a movie or an episode can download, from the helper's `choices`: the original (height 0), or a smaller
/// copy the server makes, HDR kept. As the phone's.
nonisolated struct DownloadChoice: Codable, Hashable, Identifiable, Sendable {
    let height: Int
    /// What it is, as "Original · 4K · Dolby Vision" or "1440p · HDR10".
    let label: String
    /// About how large it comes to, in bytes.
    let size: Int
    /// The height the original's picture comes under, as 1080, or 2160 for 4K. Not from a helper before Dec 23, 2026.
    var own: Int?
    var id: Int { height }

    /// The height that suits this Mac's main display: the standard one nearest its panel's own width in pixels, as a
    /// 14-inch MacBook Pro's 3024 comes to 1440. A scaled mode can draw more pixels than the panel has, so only the
    /// modes macOS marks native count. A 4K display, or one that can't be read, takes the original (0).
    static var suited: Int {
        let modes = CGDisplayCopyAllDisplayModes(CGMainDisplayID(), [kCGDisplayShowDuplicateLowResolutionModes: true] as CFDictionary)
        let native: UInt32 = 0x0200_0000     // kDisplayModeNativeFlag, from IOKit's IOGraphicsTypes.h.
        guard let wide = (modes as? [CGDisplayMode])?.filter({ $0.ioFlags & native != 0 }).map(\.pixelWidth).max() else { return 0 }
        return [(3840, 0), (2560, 1440), (1920, 1080), (1280, 720)].min { abs($0.0 - wide) < abs($1.0 - wide) }!.1
    }

    /// The one to take unless the person picks another: the copy that suits this display, else the
    /// original, which is no larger than that.
    static func best(of choices: [DownloadChoice]) -> DownloadChoice? {
        choices.first { $0.height == suited } ?? choices.first { $0.height == 0 }
    }

    /// The one Download takes at once, as Settings' download Quality has it; nil for Ask each time.
    static func picked(of choices: [DownloadChoice]) -> DownloadChoice? {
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

/// What a menu offers for a movie's or an episode's download to this Mac: what it can be and about how large each is,
/// the one that suits this Mac first; then Stop while it comes, or Remove once it is here. Nothing to download while
/// Jellyfin hasn't added it. A book's is BookDownloadItems.
struct DownloadItems: View {
    let playable: Playable
    let title, subtitle: String
    var language = ""
    let choices: [DownloadChoice]

    var body: some View {
        let downloads = Downloaded.shared
        switch downloads.state(of: playable) {
        case .none:
            if let picked = DownloadChoice.picked(of: choices) {
                Button("Download to This Mac", systemImage: "arrow.down.circle") {
                    downloads.download(playable, title: title, subtitle: subtitle, language: language, height: picked.height)
                }
            } else if let best = DownloadChoice.best(of: choices) {
                Menu("Download to This Mac", systemImage: "arrow.down.circle") {
                    Section("Best for This Mac") { item(best) }
                    Section { ForEach(choices.filter { $0 != best }) { item($0) } }
                }
            }
        case .waiting, .downloading:
            Button("Stop Download", systemImage: "stop.circle") { downloads.cancel(playable) }
        case .kept:
            if let title = downloads.title(for: playable) {
                Button("Remove Download…", systemImage: "minus.circle") { downloads.removing = Removal(title) }
            }
        }
    }

    private func item(_ choice: DownloadChoice) -> some View {
        let size = choice.size > 0 ? [(choice.height > 0 ? "about " : "") + Int64(choice.size).formatted(.byteCount(style: .file))] : []
        return Button(([choice.label] + size).joined(separator: " · ")) {
            Downloaded.shared.download(playable, title: title, subtitle: subtitle, language: language, height: choice.height)
        }
    }
}

/// On a movie's page while it comes to this Mac: a ring for how far it has come, whose menu says how it is going, with
/// Stop Download.
struct ComingButton: View {
    let playable: Playable

    var body: some View {
        let downloads = Downloaded.shared
        if let wanted = downloads.wanted(playable) {
            let isComing = downloads.state(of: playable) != .waiting
            let soFar = isComing ? nil : downloads.soFar(of: playable)     // Cut off part way, waiting to go on.
            let words = isComing ? downloads.pace.words()
                : [soFar.map(percentDone), downloads.waitingWords(for: wanted)].compactMap(\.self).joined(separator: " · ")
            Menu {
                Section("To This Mac") {
                    Text(words)
                    Button("Stop Download", systemImage: "stop.circle") { downloads.cancel(playable) }
                }
            } label: {
                DownloadRing(fraction: isComing ? downloads.progress : soFar ?? 0)
            }
            .menuStyle(.button)
            .buttonStyle(GlassButton(round: true))
            .menuIndicator(.hidden)
            .fixedSize()
            .help("To this Mac · " + words)
            .accessibilityLabel("Downloading to This Mac")
            .accessibilityValue(words)
        }
    }
}

/// The On This Mac section of Downloads: what is on this Mac, and what is on its way, as wide cards with how much room
/// is left on its right. A card plays. Nothing shows while there is nothing on this Mac. Out of reach, the offline page
/// lists the same (OfflineShelves).
struct OnThisMac: View {
    @Environment(\.openWindow) private var openWindow

    static var isEmpty: Bool {
        Downloaded.shared.waiting.isEmpty && Downloaded.shared.titles.isEmpty && Downloaded.shared.ebooksAlone.isEmpty
    }

    var body: some View {
        let downloads = Downloaded.shared
        let titles = downloads.titles.sorted { $0.added > $1.added }
        let ebooks = downloads.ebooksAlone
        if !downloads.waiting.isEmpty || !titles.isEmpty || !ebooks.isEmpty {
            Shelf {
                HStack(alignment: .firstTextBaseline) {
                    SectionHeader("On This Mac")
                    Spacer()
                    if let free {
                        Text(fileSize(free) + " free").font(.system(size: 13)).foregroundStyle(.secondary).monospacedDigit()
                    }
                }
            } content: {
                // Apart from the kept ones: a title moving from one list to the other kept the old card's words.
                ForEach(downloads.waiting, id: \.card) { wanted in
                    let state = downloads.state(of: wanted.playable)
                    let (name, episode) = Self.names(wanted.title, wanted.subtitle, wanted.playable.kind)
                    let isComing = state != .waiting
                    // Cut off part way, it shows how far it had come while it waits to go on.
                    let soFar = isComing ? nil : downloads.soFar(of: wanted.playable)
                    WideCard(backdrop: Self.backdrop(wanted.playable, show: name), poster: wanted.playable.picture,
                             symbol: Self.symbol(wanted.playable.kind), title: name,
                             note: [episode, isComing ? downloads.pace.words() : [soFar.map(percentDone) ?? "", downloads.waitingWords(for: wanted)].filter { !$0.isEmpty }.joined(separator: " · ")].filter { !$0.isEmpty }.joined(separator: " · "),
                             detail: isComing ? downloads.pace.makingWords ?? "" : "",
                             progress: { if case .downloading(let progress) = state { progress } else { soFar } }()) {
                        EmptyView()
                    } actions: {
                        EmptyView()
                    }
                    .contextMenu { Button("Stop Download", systemImage: "stop.circle") { downloads.cancel(wanted.playable) } }
                }
                ForEach(titles, id: \.card) { title in
                    let (name, episode) = Self.names(title.kept.title, title.kept.subtitle, title.playable.kind)
                    Button { play(title) } label: {
                        WideCard(backdrop: Self.backdrop(title.playable, show: name), poster: title.picture,
                                 symbol: Self.symbol(title.playable.kind), title: name,
                                 note: [episode, fileSize(title.bytes)].filter { !$0.isEmpty }.joined(separator: " · ")) {
                            EmptyView()
                        } actions: {
                            HoverCircle(title: "Play", symbol: "play.fill", playable: title.playable) { play(title) }
                        }
                    }
                    .buttonStyle(Pressable())
                    .help(title.kept.title)
                    .contextMenu {
                        Button("Play", systemImage: "play.fill") { play(title) }
                        Button("Remove Download…", systemImage: "minus.circle") { downloads.removing = Removal(title) }
                    }
                }
                ForEach(ebooks) { book in
                    Button { read(book) } label: {
                        WideCard(backdrop: nil, poster: book.picture, symbol: "book.closed", title: book.title, note: book.author) {
                            EmptyView()
                        } actions: {
                            HoverCircle(title: "Read", symbol: "book.fill") { read(book) }
                        }
                    }
                    .buttonStyle(Pressable())
                    .help(book.title)
                    .contextMenu {
                        Button("Read", systemImage: "book") { read(book) }
                        // No dialog: an ebook downloads again in moments.
                        Button("Remove Download", systemImage: "minus.circle") { book.ebook.map { Reader.shared.forget($0.item) } }
                    }
                }
            }
        }
    }

    /// The room left on this Mac's drive.
    private var free: Int? {
        (try? URL.homeDirectory.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?
            .volumeAvailableCapacityForImportantUsage.map(Int.init)
    }

    private func play(_ title: Downloaded.Title) {
        Task { await Player.shared.play(title.playable, opening: openWindow) }
    }

    private func read(_ book: BookLibrary.Book) {
        guard let ebook = book.ebook else { return }
        openWindow(id: "reader")
        Task { await Reader.shared.open(Reader.Book(ebook: ebook.item, audio: book.audiobook?.item, title: book.title)) }
    }

    static func symbol(_ kind: Playable.Kind) -> String {
        switch kind {
        case .movie: "film"
        case .episode: "tv"
        case .video: "video"
        case .book: "headphones"
        }
    }

    /// A movie's name; a book's, with its author for the note; an episode's show, with "S1 E3" for the note, from the
    /// "Slow Horses · S1 E3" it was kept with.
    static func names(_ title: String, _ subtitle: String, _ kind: Playable.Kind) -> (String, String) {
        if kind == .book { return (title, subtitle) }
        guard kind == .episode, let split = subtitle.range(of: " · ", options: .backwards) else { return (title, "") }
        return (String(subtitle[..<split.lowerBound]), String(subtitle[split.upperBound...]))
    }

    /// The library's backdrop for the movie or the show, while the library has been read. A book has none.
    static func backdrop(_ playable: Playable, show: String) -> String? {
        let library = LibraryStore.shared.library
        return switch playable.kind {
        case .movie: library?.movies?.first { String($0.tmdbId) == playable.id }?.backdrop
        case .episode: library?.shows?.first { $0.title == show }?.backdrop
        case .video, .book: nil
        }
    }
}
