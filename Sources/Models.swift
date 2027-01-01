import SwiftUI

nonisolated struct Nothing: Codable {}

/// The bundle id without the iPhone app's ".ios": the start of the names the apps keep things under (the Keychain
/// item, the folders, the background session), so the iPhone app's are the Mac app's, as they always were.
nonisolated enum AppID {
    static let name: String = {
        let bundle = Bundle.main.bundleIdentifier ?? "MediaManager"
        return bundle.hasSuffix(".ios") ? String(bundle.dropLast(4)) : bundle
    }()
}

nonisolated struct Download: Codable, Identifiable, Hashable {
    enum Kind: String, Codable { case movie, tv, book, audiobook, other }
    enum Group: String, Codable { case active, paused, finished, problem }

    let hash, title, name: String
    let kind: Kind
    let group: Group
    let detail: String
    let messages: [String]
    let paused: Bool
    let progress: Double
    let size, downloadSpeed, uploadSpeed, added, seeds, peers: Int
    let ratio: Double
    let downloadLimit, uploadLimit, queuePosition: Int
    /// When qBittorrent finished it, in seconds since 1970: 0 while it hasn't, and none from a helper older than Dec 8.
    var completed: Int?
    /// Why it is a lesser copy, as "Only a small 1080p copy was available", when the server's media selector took it as
    /// nothing better was shared. Nil for any other, and from a helper older than release 10.
    var note: String?

    var id: String { hash }
    var isComplete: Bool { progress >= 1 }
    /// Still downloading, whether it is going, waiting or paused.
    var isUnfinished: Bool { !isComplete && group != .problem }
    var symbol: String {
        switch kind {
        case .movie: "film"
        case .tv: "tv"
        case .book: "book"
        case .audiobook: "headphones"
        case .other: "doc"
        }
    }
}

/// A finished download as the Finished list shows it, on the Mac and the iPad.
extension Download {
    /// When it finished; for one from an older helper, when it was added.
    var finishedAt: Date {
        let done = completed ?? 0
        return Date(timeIntervalSince1970: TimeInterval(done > 0 ? done : added))
    }

    var kindName: String {
        switch kind {
        case .movie: "Movie"
        case .tv: "TV"
        case .book: "Ebook"
        case .audiobook: "Audiobook"
        case .other: "Other"
        }
    }

    /// The Finished list's columns, and the order each sorts in.
    enum Column: String, CaseIterable { case name = "Name", kind = "Kind", size = "Size", finished = "Finished", status = "Status" }

    /// Newest first until a column is chosen; names A to Z, sizes largest first.
    static func sorted(_ finished: [Download], by column: Column, reversed: Bool) -> [Download] {
        let ordered = finished.sorted { a, b in
            switch column {
            case .name: a.title.localizedStandardCompare(b.title) == .orderedAscending
            case .kind: (a.kindName, a.title) < (b.kindName, b.title)
            case .size: (a.size, a.hash) > (b.size, b.hash)
            case .finished: (a.finishedAt, a.hash) > (b.finishedAt, b.hash)
            case .status: (a.detail, a.finishedAt) < (b.detail, b.finishedAt)
            }
        }
        return reversed ? ordered.reversed() : ordered
    }
}

/// How long after it finishes a download leaves the Finished list, as the server's helper keeps it. 0 is never.
enum ClearFinished {
    static let choices = [0, 7, 30, 90]

    static func name(_ days: Int) -> String { days == 0 ? "Never" : "After \(days) Days" }

    /// The finished downloads the helper takes off the list at its next read, if the rule were `days`: stopped ones that
    /// finished more than that long ago. One still sharing stays until it stops, and books and audiobooks always stay.
    static func due(_ downloads: [Download], days: Int, now: Date = .now) -> [Download] {
        guard days > 0 else { return [] }
        let cutoff = now.addingTimeInterval(-Double(days) * 86400)
        return downloads.filter {
            $0.group == .finished && $0.paused && $0.isComplete && $0.kind != .book && $0.kind != .audiobook && $0.finishedAt < cutoff
        }
    }

    /// The question before a rule that clears some at once.
    static func question(_ count: Int) -> String {
        "Clear \(count) finished download\(count == 1 ? "" : "s") now?"
    }

    static let explanation = "Movies and shows that have stopped sharing leave the list; books and audiobooks stay. Their files stay on the drive, and the library keeps every one."
}

/// How a download is going, in words: shared by the Mac's Downloads and the iPad's.
extension Download {
    var isMoving: Bool { !isComplete && !paused && downloadSpeed > 0 }
    var status: String { detail + (uploadSpeed > 0 ? " · ↑ " + speed(uploadSpeed) : "") }
    /// At the speed it has now; nothing while it isn't moving.
    var secondsLeft: Double { isMoving ? Double(size) * (1 - progress) / Double(downloadSpeed) : 0 }

    /// The name without the year the helper gives a movie, or the episode it gives a show: the release says those.
    var shortTitle: String {
        title.replacing(/\s\((19|20)\d\d\)$/, with: "").replacing(/\s·\sS\d+E\d+$/, with: "")
    }

    /// "Season 7, Episodes 5–6 · 4K HDR · 3.9 GB": a show's episodes as the release names them, the picture when it is
    /// worth saying, and the size.
    var facts: String {
        var episodes = ""
        if kind == .tv, let match = name.firstMatch(of: /(?i)\bS(\d{1,2})(?:E(\d{1,3})(?:-?E(\d{1,3}))?)?\b/) {
            let season = "Season \(Int(match.1) ?? 0)"
            if let first = match.2.flatMap({ Int($0) }) {
                episodes = match.3.flatMap({ Int($0) }).map { "\(season), Episodes \(first)–\($0)" } ?? "\(season), Episode \(first)"
            } else {
                episodes = season
            }
        }
        let release = name.uppercased()
        let quality = !(release.contains("2160P") || release.contains("4K") || release.contains("UHD")) ? ""
            : release.firstMatch(of: /\b(DV|DOVI|DOLBY.?VISION)\b/) != nil ? "4K Dolby Vision"
            : release.contains("HDR") ? "4K HDR" : "4K"
        return [episodes, quality, size > 0 ? fileSize(size) : ""].filter { !$0.isEmpty }.joined(separator: " · ")
    }

    /// Under its percentage: what is left at this speed, or where it is: "Paused", "Queued", "Waiting for peers".
    var left: String { paused ? "Paused" : !isMoving ? detail : secondsLeft < 60 ? "Finishing" : timeLeft(secondsLeft) }
}

nonisolated struct DownloadList: Codable {
    let downloads: [Download]
    /// What the selector is finding a copy of, before it is a download in the list. Empty from a helper before Dec 7,
    /// 2026, and when a row can't be read: the list itself still shows.
    let finding: [Finding]
    /// Devices asking to connect, which any connected device can allow. Empty from a helper before Dec 8, 2026.
    let joining: [JoinRequest]
    let warnings: [String]
    let freeSpace, downloadSpeed, uploadSpeed: Int

    init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        downloads = try values.decode([Download].self, forKey: .downloads)
        finding = (try? values.decodeIfPresent([Finding].self, forKey: .finding)) ?? []
        joining = (try? values.decodeIfPresent([JoinRequest].self, forKey: .joining)) ?? []
        warnings = try values.decode([String].self, forKey: .warnings)
        freeSpace = try values.decode(Int.self, forKey: .freeSpace)
        downloadSpeed = try values.decode(Int.self, forKey: .downloadSpeed)
        uploadSpeed = try values.decode(Int.self, forKey: .uploadSpeed)
    }

    /// The rows still looking, and the ones the selector stopped looking for, which need the person.
    var looking: [Finding] { finding.filter { !$0.isStopped } }
    var stoppedLooking: [Finding] { finding.filter(\.isStopped) }
}

/// A device asking to connect to the server, from the helper's `joining`: it shows the same number while it waits.
nonisolated struct JoinRequest: Codable, Identifiable, Hashable {
    let id, number, name, model: String
    /// "iphone", "ipad", "mac", "appletv", "googletv" or "lgtv".
    let kind: String
    /// When it asked, in seconds since 1970. A request lasts five minutes.
    let asked: Double
    /// Asked over the internet, at the server's public door, rather than on the tailnet or the home network.
    var overInternet: Bool? = nil
    /// Asked at the server's door on the home network, where anyone on its Wi-Fi can ask.
    var atHome: Bool? = nil

    private enum CodingKeys: String, CodingKey {
        case id, number, name, model, kind, asked, overInternet = "public", atHome = "home"
    }

    /// A line for an Allow: where it asks from, when that's the internet or the home network.
    var fromWhere: String? { overInternet == true ? "over the internet" : atHome == true ? "on your home network" : nil }

    /// A notification's words.
    var allowLine: String {
        overInternet == true ? "It’s asking over the internet. Allow it only if it’s yours and shows \(number)."
            : atHome == true ? "It’s asking on your home network. Allow it only if it’s yours and shows \(number)."
            : "Allow it if it shows \(number)."
    }

    var symbol: String {
        switch kind {
        case "mac": "laptopcomputer"
        case "ipad", "appletv": kind
        case "googletv", "lgtv": "tv"
        default: "iphone"
        }
    }
    var isCurrent: Bool { Date.now.timeIntervalSince1970 - asked < 300 }
}

/// The helper's `devices` reply: the server itself, then every device with a key, with when each last called.
nonisolated struct Devices: Codable {
    struct Device: Codable, Identifiable {
        let id, name, model: String
        /// "server", "mac", "iphone", "ipad", "appletv", "googletv" or "lgtv".
        let kind: String
        let added, seen: Double?

        var symbol: String {
            switch kind {
            case "server": "server.rack"
            case "mac": model.hasPrefix("MacBook") ? "laptopcomputer" : "desktopcomputer"
            case "ipad": "ipad"
            case "appletv": "appletv"
            case "googletv", "lgtv": "tv"
            default: "iphone"
            }
        }
    }
    let devices: [Device]
}

/// A title the server's selector is finding a copy of, from the helper's `finding`: a movie, or a season's episodes. It
/// searches, tries up to three copies as test downloads to pick the best, and starts the download, one title at a
/// time, which takes minutes; until then qBittorrent's list doesn't have it.
nonisolated struct Finding: Codable, Identifiable, Hashable {
    let id: String
    /// "movie" or "tv".
    let kind: String
    /// waiting, searching, probing (trying copies), moving or grabbing (starting the download), cooldown (none found
    /// yet), or stopped.
    let state: String
    let title: String
    let picture: String?
    let tmdbId, tvdbId: Int?
    let season: Int?
    /// The season's episodes not downloading yet, and the one furthest along.
    let episodes: [Int]
    let episode: Int?
    /// A 4K copy of a movie the library has.
    let upgrade: Bool
    /// A better copy of a title that came as a lesser one (a small encode or 720p). Nil from a helper older than release 10.
    var better: Bool?
    /// The test downloads running, and their bytes a second together.
    let copies, speed: Int
    /// When it looks again, in seconds since 1970; 0 when it doesn't wait for a time.
    let next: Double
    /// Why it waits: "turn", "downloads" (four are downloading), "retry", or "".
    let waits: String
    /// The title the selector is busy with while this one waits, and whether that is a 4K copy.
    let after: String
    let afterUpgrade: Bool
    /// The selector's own words.
    let reason: String
    /// Why it took no copy, for a person: "Only copies below 720p are shared". Empty while there is no such reason, and
    /// nil from a helper older than release 10.
    var why: String?
    /// When the selector last changed it, in seconds since 1970.
    let since: Double

    var symbol: String { kind == "tv" ? "tv" : "film" }
    var isStopped: Bool { state == "stopped" }
    /// Searching, trying copies or starting the download: the selector works on one title at a time.
    var isWorking: Bool { ["searching", "probing", "moving", "grabbing"].contains(state) }

    /// "Season 1, Episodes 1–8", "A 4K copy", "A better copy", or nothing for a movie.
    var facts: String {
        if kind == "tv", let season {
            guard let first = episodes.first, let last = episodes.last else { return "Season \(season)" }
            let run = episodes == Array(first...last)
            return "Season \(season), " + (episodes.count == 1 ? "Episode \(first)"
                : run ? "Episodes \(first)–\(last)" : "Episodes " + episodes.map(String.init).joined(separator: ", "))
        }
        return better == true ? "A better copy" : upgrade ? "A 4K copy" : ""
    }

    /// What the selector is doing, as "Trying 3 copies · 12 MB/s", "Looking for copies", "Starting the download",
    /// "Waiting its turn, after ZNMD’s 4K check", "No copy found yet · looking again at 11:30 PM" or, when the selector
    /// said why, "Only copies below 720p are shared · looking again at 11:30 PM". With more than one episode, which one it
    /// works on first: "Episode 3: trying 3 copies".
    var words: String {
        let file = { (bytes: Int) in bytes.formatted(.byteCount(style: .file, spellsOutZero: false)) }
        var said = Self.words(state, next: next, reason: "", why: why ?? "")
        if state == "probing", copies > 0 {
            said = "Trying \(copies) \(copies == 1 ? "copy" : "copies")" + (speed > 0 ? " · \(file(speed))/s" : "")
        } else if state == "waiting", waits == "downloads" {
            said = "Waiting for other downloads to finish"
        } else if state == "waiting", waits == "turn", !after.isEmpty {
            said += ", after \(after)" + (afterUpgrade ? "’s 4K check" : "")
        }
        if isWorking, episodes.count > 1, let episode {
            said = "Episode \(episode): " + said.prefix(1).lowercased() + said.dropFirst()
        }
        return said
    }

    /// The words for where the selector is with a title, with nothing known of the rest: all that a request's page has
    /// (RequestList.Looking). `why` is why it took no copy, where it said.
    static func words(_ state: String, next: Double, reason: String, why: String = "") -> String {
        switch state {
        case "searching": "Looking for copies"
        case "probing": "Checking the copies"
        case "moving", "grabbing": "Starting the download"
        case "waiting": next > 0 ? (why.isEmpty ? "Looking again " : why + " · looking again ") + at(next) : "Waiting its turn"
        case "cooldown": (why.isEmpty ? "No copy found yet" : why) + (next > 0 ? " · looking again " + at(next) : "")
        case "stopped": reason.isEmpty ? "Stopped looking" : "Stopped looking: " + reason
        default: "Finding a copy"
        }
    }

    /// "at 7:40 PM", "tomorrow at 7:40 PM" or "Mon at 7:40 PM".
    private static func at(_ seconds: Double) -> String {
        let date = Date(timeIntervalSince1970: seconds), time = date.formatted(date: .omitted, time: .shortened)
        if Calendar.current.isDateInToday(date) { return "at " + time }
        if Calendar.current.isDateInTomorrow(date) { return "tomorrow at " + time }
        return date.formatted(.dateTime.weekday(.abbreviated)) + " at " + time
    }
}

nonisolated struct DownloadPictures: Codable { let pictures: [String: String] }

/// What the server sends in a download to a phone or a Mac, from the helper's `download` reply: the picture as it is or
/// re-encoded, and the sound.
nonisolated struct Making: Codable, Hashable, Sendable {
    /// Whether the server re-encodes the picture as it sends it: then the encoding sets how fast it can come.
    let encoded: Bool
    /// As "1440p HEVC HDR10" or "4K HEVC Dolby Vision".
    let picture: String
    /// The picture's bitrate in bits a second: what it is re-encoded at, or the original's; 0 when not known.
    let bitrate: Int
    /// As "E-AC-3 5.1"; and what it was when the server re-encodes it, as "TrueHD 7.1 Atmos", else "".
    let sound: String
    let soundFrom: String

    /// One quiet line: "Encoding at 4.0×, 96 fps · 1440p HEVC HDR10, 14 Mbps", or "As it is · 4K HEVC Dolby Vision";
    /// a sound the server re-encodes adds "TrueHD 7.1 Atmos → E-AC-3 5.1".
    func words(_ encoding: Encoding?) -> String {
        let megabits = (Double(bitrate) / 1_000_000).formatted(.number.precision(.fractionLength(0)))
        var parts: [String]
        if encoded {
            var pace = "Encoding"
            if let encoding, encoding.speed > 0 {
                pace = "Encoding at \(encoding.speed.formatted(.number.precision(.fractionLength(1))))×"
                if encoding.fps > 0 { pace += ", \(encoding.fps.formatted(.number.precision(.fractionLength(0)))) fps" }
            }
            parts = [pace, bitrate > 0 ? "\(picture), \(megabits) Mbps" : picture]
        } else {
            parts = ["As it is", picture]
        }
        if !soundFrom.isEmpty, !sound.isEmpty { parts.append("\(soundFrom) → \(sound)") }
        return parts.joined(separator: " · ")
    }
}

/// How far the server has got re-encoding a download, from the helper's `making`.
nonisolated struct Encoding: Codable, Hashable, Sendable {
    /// Seconds of the movie or episode made so far, when known.
    let at: Double?
    /// Frames made a second, and how many times faster than it plays.
    let fps, speed: Double
}

nonisolated struct EncodingReply: Codable, Sendable { let encoding: Encoding? }

/// How the download coming to this device is going: the bytes so far and how fast they come, and, while the server
/// re-encodes it, how fast that goes. As the phone's and the Mac's. How far it has come and the time left go by the
/// bytes: the server's estimate of the size came within a few percent of what both its own copies and Jellyfin's
/// re-encodes sent (Dec 7, 2026), and the bytes come as fast as the encoding goes.
nonisolated struct Pace: Equatable, Sendable {
    /// From the reply: nil from a helper before Dec 7, 2026, and before the reply has come.
    var making: Making?
    /// About how large it will be, from the reply.
    var size = 0
    private(set) var bytes = 0
    /// Bytes a second over the last few seconds; 0 until there are two seconds to go by.
    private(set) var rate = 0.0
    var encoding: Encoding?
    private var samples: [Sample] = []

    nonisolated private struct Sample: Equatable, Sendable {
        let time: Date
        let bytes: Int
    }

    init(making: Making? = nil, size: Int = 0) {
        (self.making, self.size) = (making, size)
    }

    /// Notes the bytes come so far. Twice a second at most, so the screen isn't redrawn for every piece: true when it
    /// changed.
    mutating func wrote(_ total: Int, at time: Date = .now) -> Bool {
        if let last = samples.last, time.timeIntervalSince(last.time) < 0.5 { return false }
        bytes = total
        samples.append(Sample(time: time, bytes: total))
        samples.removeAll { time.timeIntervalSince($0.time) > 8 }
        if let first = samples.first, time.timeIntervalSince(first.time) >= 2 {
            rate = Double(total - first.bytes) / time.timeIntervalSince(first.time)
        }
        return true
    }

    /// How far it has come: the bytes against about how large it will be.
    var fraction: Double { size > 0 ? min(Double(bytes) / Double(size), 0.99) : 0 }

    /// The seconds left at the rate the bytes come.
    var secondsLeft: Double? {
        guard rate > 0, size > 0 else { return nil }
        return max(Double(size - bytes), 0) / rate
    }

    /// "35% of 3.1 GB · 7.0 MB/s · 9 min left", or with `short`, "35% · 7.0 MB/s". "Starting" until the reply comes.
    func words(short: Bool = false) -> String {
        guard size > 0 || bytes > 0 else { return "Starting" }
        let percent = percentDone(fraction)
        // As each app's fileSize and speed, which aren't reachable from here on the Mac.
        let file = { (bytes: Int) in bytes.formatted(.byteCount(style: .file, spellsOutZero: false)) }
        let perSecond = rate > 0 ? file(Int(rate)) + "/s" : ""
        if short { return [percent, perSecond].filter { !$0.isEmpty }.joined(separator: " · ") }
        var left = ""
        if let seconds = secondsLeft {
            let (hours, rest) = Int((seconds / 60).rounded()).quotientAndRemainder(dividingBy: 60)
            left = seconds < 60 ? "under 1 min left" : hours == 0 ? "\(rest) min left"
                : rest == 0 ? "\(hours) hr left" : "\(hours) hr \(rest) min left"
            left = left.replacing(" ", with: "\u{00A0}")     // Kept on one line when the line wraps.
        }
        let amount = size > 0 ? "\(percent) of \(file(size))" : percent
        return [amount, perSecond, left].filter { !$0.isEmpty }.joined(separator: " · ")
    }

    /// What the server is doing to it, for under that: nil from a helper before Dec 7, 2026.
    var makingWords: String? { making?.words(encoding) }
}

nonisolated struct TorrentFiles: Codable {
    struct File: Codable, Identifiable {
        let index: Int
        let name: String
        let size: Int
        let progress: Double
        let wanted: Bool
        var id: Int { index }

        /// The name without its folders: "12.Angry.Men.1957.2160p.mkv".
        var shortName: String { name.split(separator: "/").last.map(String.init) ?? name }
    }
    let files: [File]
}

/// One download's page, from the helper's `downloadInfo`: qBittorrent's numbers for it, how many of its trackers
/// answer, its files, and what Radarr or Sonarr downloaded it as. None from a helper before Dec 9, 2026: the page then
/// asks for its `files` alone, and shows what the list has.
nonisolated struct DownloadInfo: Codable {
    let files: [TorrentFiles.File]
    /// Bytes, all told, wasted pieces too; seconds since it was added.
    let downloaded, uploaded, elapsed, averageSpeed: Int
    /// The whole swarm, as its trackers count it, and how many it is connected to now.
    let seedsInSwarm, peersInSwarm, connections: Int
    /// How many whole copies the peers it is connected to have between them: under 1, nobody it can reach has every
    /// piece. Nil when qBittorrent doesn't know.
    let availability: Double?
    /// When anyone last had the whole file, in seconds since 1970: 0 for never seen.
    let lastSeenComplete: Int
    let pieces, piecesHave, trackers, trackersWorking: Int
    let isPrivate: Bool
    /// "Radarr" or "Sonarr", the indexer it came from, and Radarr's or Sonarr's name for its quality: "Bluray-2160p".
    let manager, indexer, quality: String?
    let formats, languages: [String]
    /// Radarr or Sonarr still lists it, so either can drop it and look for another copy.
    let canFindAnother: Bool
    /// Whether the server's media selector, rather than Radarr or Sonarr, looks for the other copy. Nil from a helper
    /// before it could.
    let selectorFindsAnother: Bool?
}

extension DownloadInfo {
    /// Under 1: nobody it is connected to has the whole file, so it can't finish until someone who does turns up.
    var isIncomplete: Bool { (availability ?? 1) < 1 }

    var availabilityWords: String? {
        guard let availability else { return nil }
        if availability < 1 { return availability.formatted(.percent.precision(.fractionLength(0))) + " of the file" }
        return availability.formatted(.number.precision(.fractionLength(availability < 10 ? 1 : 0))) + " whole copies"
    }

    /// "5 of 6 answering", or nil without any: DHT and PeX alone.
    var trackerWords: String? {
        guard trackers > 0 else { return nil }
        return (trackersWorking == trackers ? trackers == 1 ? "Answering" : "All \(trackers) answering"
                : "\(trackersWorking) of \(trackers) answering") + (isPrivate ? " · Private" : "")
    }

    /// "Radarr, from Movie Tracker".
    var foundBy: String? {
        guard let manager else { return indexer }
        return [manager, indexer.map { "from " + $0 }].compactMap(\.self).joined(separator: ", ")
    }

    /// "1 hr 20 min", "Under a minute".
    var elapsedWords: String { elapsed < 60 ? "Under a minute" : runtime(elapsed / 60) }
}

/// A download's page, on the Mac, the iPhone and the iPad: its words.
extension Download {
    /// "1957": the year the helper gives a movie, after its name.
    var year: String { title.firstMatch(of: /\(((?:19|20)\d\d)\)$/).map { String($0.1) } ?? "" }

    /// Radarr and Sonarr can drop a movie's or a show's download and look for another copy.
    var isMovieOrShow: Bool { kind == .movie || kind == .tv }

    /// "42%": 100% only once it is complete.
    var percent: String { isComplete ? 1.0.formatted(.percent) : percentDone(progress) }

    /// "42% of 31.2 GB".
    var amount: String { percent + " of " + fileSize(size) }

    /// Why it couldn't import: what Radarr or Sonarr said of it, without the folder they name, which is one inside the
    /// server, and in the app's words when they found nothing to import. Empty when they gave no reason.
    var reasons: [String] {
        var reasons: [String] = []
        for message in messages {
            let reason = if message.hasPrefix("No files found are eligible for import") {
                kind == .tv ? "Sonarr found no episode in what was downloaded" : "Radarr found no movie in what was downloaded"
            } else {
                message.replacing(/(?: in|:)? \/[^\/\s]+\/.*$/, with: "")
            }
            if !reasons.contains(reason) { reasons.append(reason) }
        }
        return reasons
    }

    /// The first of them, for its row.
    var why: String? { reasons.first }

    /// The same as its row says it: "Didn’t import. Radarr found no movie in what was downloaded."
    var problemWords: String { why.map { "Didn’t import. " + $0 + ($0.hasSuffix(".") ? "" : ".") } ?? detail }

    /// "48 seeds, 12 peers", or with the whole swarm, "48 of 230 seeds, 12 of 40 peers".
    func connected(_ info: DownloadInfo?) -> String {
        guard let info, info.seedsInSwarm >= seeds, info.peersInSwarm >= peers, info.seedsInSwarm + info.peersInSwarm > 0 else {
            return "\(seeds) seed\(seeds == 1 ? "" : "s"), \(peers) peer\(peers == 1 ? "" : "s")"
        }
        return "\(seeds) of \(info.seedsInSwarm) seeds, \(peers) of \(info.peersInSwarm) peers"
    }

    /// Remove asks first, but for a finished one: its files are where they belong, and stay there.
    var asksToRemove: Bool { group != .finished }
    var removeTitle: String { asksToRemove ? "Remove from Downloads…" : "Remove from Downloads" }

    /// What Remove from Downloads asks, and what it says under it.
    var removalQuestion: String { "Remove “\(shortTitle)” from Downloads?" }
    var removalMessage: String {
        var lines = ["Downloaded files stay on the drive."]
        if !isComplete, isMovieOrShow {
            lines.append("An unfinished movie or show won’t download again by itself. To get it later, choose Delete instead and request it again.")
        }
        return lines.joined(separator: "\n\n")
    }

    /// Find Another Copy's question, and what it says happens. From a row, before the download's details have said
    /// which program does it, it is the server that does.
    var findAnotherQuestion: String { "Find another copy of “\(shortTitle)”?" }

    func findAnotherMessage(_ info: DownloadInfo?) -> String {
        let manager = info == nil ? Helper.serverName : info?.manager ?? (kind == .tv ? "Sonarr" : "Radarr")
        guard info?.selectorFindsAnother == true else {
            return isComplete
                ? "\(manager) deletes this copy, won’t take it again, and looks for another."
                : "\(manager) stops this download, deletes what it has so far, won’t take this copy again, and looks for another."
        }
        return (isComplete
            ? "\(manager) deletes this copy and won’t take it again."
            : "\(manager) stops this download, deletes what it has so far, and won’t take this copy again.")
            + " Then the media selector tries other copies, as it did for this one."
    }
}

/// Where a download can move in qBittorrent's queue, as the helper's `move` takes it.
enum QueueMove: String, CaseIterable {
    case top, up, down, bottom

    var name: String {
        switch self {
        case .top: "Download Next"
        case .up: "Move Up"
        case .down: "Move Down"
        case .bottom: "Download Last"
        }
    }

    /// Under its symbol, where four sit side by side.
    var shortName: String {
        switch self {
        case .top: "Next"
        case .up: "Up"
        case .down: "Down"
        case .bottom: "Last"
        }
    }

    var symbol: String {
        switch self {
        case .top: "arrow.up.to.line"
        case .up: "arrow.up"
        case .down: "arrow.down"
        case .bottom: "arrow.down.to.line"
        }
    }

    /// Whether it would change anything, at this place of this many.
    func moves(from place: Int, of count: Int) -> Bool {
        switch self {
        case .top, .up: place > 1
        case .down, .bottom: place < count
        }
    }
}

/// A download's own speed limits, in bytes a second: 0 is none. The one in use joins them, if it isn't one.
enum SpeedChoices {
    static func all(with current: Int) -> [Int] { Array(Set([0, 1, 2, 5, 10, 25].map { $0 * 1_000_000 } + [current])).sorted() }
    static func name(_ bytes: Int) -> String { bytes == 0 ? "Unlimited" : speed(bytes) }
}

nonisolated struct Settings: Codable, Equatable {
    let downloadLimit, uploadLimit, activeDownloads: Int
    let sharing: Bool
    let ratio, hours: Double?
    let finishRuleIsSafe, cleanupIsOff: Bool
    /// After how many days a finished download leaves the list (0, never); none from a helper older than Dec 8.
    var clearFinishedDays: Int?
}

/// The quality the server downloads movies and shows at (helper calls quality and setQuality, release 17): the
/// quality profile Radarr and Sonarr use for what Seerr requests. 2160 takes 1080p until a 4K copy turns up. Within it
/// (setQualityOption, release 19): File Size, the size Radarr or Sonarr goes for; HDR, which kind of HDR comes first;
/// and Remux, whether the disc's own untouched copy is allowed.
nonisolated struct DownloadQuality: Codable, Equatable {
    struct Kind: Codable, Equatable {
        /// 2160, 1080 or 720; 0 when the profile takes other qualities too (set up by hand); none when it can't be read.
        let choice: Int?
        /// The profile's name and the app it is in, to say where to look when the choice is 0.
        var profile: String?
        var app: String?
        /// Why it can't be read now.
        var problem: String?
        /// "smaller", "balanced", "largest" or "custom"; "dv", "hdr10", "either" or "custom"; whether remuxes are
        /// allowed. None from a helper older than release 19 (and size or HDR when Radarr or Sonarr didn't say).
        var size: String?
        var hdr: String?
        var remux: Bool?

        /// Under the quality.
        var explanation: String {
            "For new requests and titles still being looked for. 4K takes 1080p until a 4K copy turns up, then swaps it. "
                + "A lower choice never replaces a copy you have."
                + (choice == 0 ? " Custom is “\(profile ?? "")” in \(app ?? ""), which also allows other qualities." : "")
        }

        /// Under File Size: it is Radarr's or Sonarr's own, for every title of the kind.
        var sizeExplanation: String {
            "The size \(app ?? "the server") goes for when there’s a choice. It’s for every "
                + (app == "Sonarr" ? "show" : "movie") + ", whatever its quality."
        }

        var hdrExplanation: String {
            "A copy in HDR comes before one without, either way. Dolby Vision looks best where it plays; HDR10 plays on "
                + "more TVs." + (hdr == "custom" ? " Custom is format scores set by hand in \(app ?? "Radarr")." : "")
        }

        var remuxExplanation: String {
            switch choice {
            case 2160, 1080: "The disc’s own picture and sound, untouched: " + (app == "Sonarr" ? "5 to 25 GB an episode" : "30 to 100 GB a movie")
                + ". Taken first when one is shared."
            case 720: "A remux comes at 1080p or 4K."
            default: "Choose a quality first."
            }
        }

        /// "About 16 GB a movie", for a File Size at this quality; nil for Custom, or under a quality set up by hand.
        func sizeHint(_ size: String) -> String? {
            guard let choice, choice != 0 else { return nil }
            let ofOne = app == "Sonarr" ? "an episode" : "a movie"
            if size == "largest" { return "The biggest copy shared" }
            // MB a minute, as helper.py QUALITY_SIZES, over a two-hour movie or an hour-long episode.
            let perMinute = ["smaller": [2160: 50.0, 1080: 15, 720: 8], "balanced": [2160: 130.0, 1080: 45, 720: 20]]
            guard let rate = perMinute[size]?[choice] else { return nil }
            let gigabytes = rate * (app == "Sonarr" ? 60 : 120) / 1000
            return "About " + (gigabytes < 3 ? gigabytes.formatted(.number.precision(.fractionLength(1))) : "\(Int(gigabytes.rounded()))")
                + " GB " + ofOne
        }
    }
    /// Nil for a kind the server doesn't download, with no Radarr or no Sonarr.
    let movies, shows: Kind?

    static let choices = [2160, 1080, 720]
    static func name(_ choice: Int) -> String { choice == 0 ? "Custom" : choice == 2160 ? "4K" : "\(choice)p" }
    static let sizes = ["smaller", "balanced", "largest"]
    static let hdrs = ["dv", "hdr10", "either"]
    static func name(size: String) -> String { ["smaller": "Smaller", "balanced": "Balanced", "largest": "Largest"][size] ?? "Custom" }
    static func name(hdr: String) -> String { ["dv": "Prefer Dolby Vision", "hdr10": "Prefer HDR10", "either": "Either"][hdr] ?? "Custom" }

    var hasAny: Bool { movies != nil || shows != nil }

    func kind(_ kind: String) -> Kind? { kind == "movies" ? movies : shows }
}

nonisolated struct VPN: Codable {
    struct Change: Codable, Equatable {
        enum State: String, Codable { case running, done, failed }
        let state: State
        let message: String
        let time: Double
    }
    let healthy, protected: Bool
    let country, location: String
    let port: Int
    let portMatches: Bool
    let countries: [String]
    let change: Change?

    /// A change someone asked for is under way. It is down meanwhile on purpose, and comes back by itself.
    var isChanging: Bool { change?.state == .running }
    /// What is wrong with it. Nothing while it changes.
    var trouble: String? { isChanging ? nil : !healthy ? "Not connected" : !protected ? "Needs checking" : nil }
    /// On one line, once nothing is wrong: "Changing to Netherlands" while it does, else where it comes out, or
    /// "Connected" from a VPN that doesn't say where (a server Mac's own WireGuard tunnel).
    var place: String {
        isChanging ? change?.message ?? "" : !location.isEmpty ? location : !country.isEmpty ? country : "Connected"
    }
}

nonisolated struct SearchResults: Codable {
    struct Title: Codable, Identifiable, Hashable {
        let id: Int
        let type, title, year, summary: String
        let status: Int
        let picture: String?
        /// Release or first air date, as 2026-12-16, and the backdrop. Empty from a helper older than Dec 7.
        var date: String? = nil
        var backdrop: String? = nil
        /// Its place on a top list, and on Rotten Tomatoes' its Tomatometer.
        var rank: Int? = nil
        var tomatometer: Int? = nil
        var symbol: String { type == "movie" ? "film" : "tv" }
        /// "In theaters Dec 16" or "Premieres Dec 25" for a date still to come; nothing otherwise.
        var coming: String {
            guard let date, let day = try? Date(date, strategy: .iso8601.year().month().day()), day > .now else { return "" }
            let when = day.formatted(Date.FormatStyle(timeZone: .gmt).month(.abbreviated).day())
            return type == "movie" ? "Out \(when)" : "Premieres \(when)"
        }
        var note: String { Self.note(status) }
        /// Seerr's state for a title in words: "Requested", "In your library" and so on.
        static func note(_ status: Int) -> String {
            switch status {
            case 2, 3: "Requested"
            case 4: "Partly in your library"
            case 5: "In your library"
            case 6: "Blocked"
            default: ""
            }
        }
    }
    let results: [Title]
    /// People in the same search. Empty from a helper older than these fields.
    var people: [PersonSummary]?
    var peopleFirst: Bool?
}

/// The helper's `browse` reply: Discover's rows, each title in the shape of a search result.
nonisolated struct Discovery: Codable {
    /// More like one of the titles the person played last.
    struct MoreLike: Codable, Identifiable {
        let type: String
        let id: Int
        let name: String
        let results: [SearchResults.Title]
    }
    let featured, trending, movies, shows, coming: [SearchResults.Title]
    let because: [MoreLike]
    /// The top lists that have been read, and the streaming services to browse by. Missing from a helper before Dec 7.
    var charts: [ChartSummary]? = nil
    var services: [StreamingService]? = nil
}

/// A top list on Discover's Top Lists row: IMDb's, Letterboxd's or Rotten Tomatoes'.
nonisolated struct ChartSummary: Codable, Hashable, Identifiable {
    let id, name: String
    let count: Int
    let pictures: [String]
    /// The site whose mark it carries.
    var kind: RatingSource.Kind { id == "imdb" ? .imdb : id == "letterboxd" ? .letterboxd : .tomatoes }
}

/// The helper's `chart` reply: one top list in its order.
nonisolated struct Chart: Codable {
    let id, name, url: String
    let updated: Int
    let results: [SearchResults.Title]
}

/// A streaming service to browse by, with TMDB's number for it.
nonisolated struct StreamingService: Codable, Hashable, Identifiable {
    let id: Int
    let name: String
    let picture: String?
}

/// The helper's `explore` reply: one page; the first also names the streaming services to pick from.
nonisolated struct Explored: Codable {
    let results: [SearchResults.Title]
    let page, pages: Int
    var services: [StreamingService]? = nil
}

/// The helper's `about` reply: what a title's page or request sheet shows beside its own facts.
nonisolated struct TitleAbout: Codable {
    struct Ratings: Codable {
        struct IMDb: Codable {
            let score: Double?
            let votes: Int?
            let url, reviews: String
        }
        struct Tomatoes: Codable {
            let critics: Int
            let criticsRating: String
            let audience: Int?
            let audienceRating: String
            let url, reviews: String
        }
        struct Letterboxd: Codable {
            let score: Double?
            let votes, reviewCount: Int?
            let url, reviews: String
        }
        let imdb: IMDb?
        let rottenTomatoes: Tomatoes?
        let letterboxd: Letterboxd?
        /// Whether there is any score to show, not just links.
        var hasScores: Bool { imdb?.score != nil || rottenTomatoes != nil || letterboxd?.score != nil }
    }
    struct Person: Codable, Identifiable, Hashable {
        let id: Int
        let name, character: String
        let picture: String?
    }
    let id: Int
    let type: String
    let imdbId: String?
    let ratings: Ratings
    let trailer: String?
    let backdrop: String?
    let runtime: Int
    let genres: [String]
    let certification, tagline: String
    let networks: [String]
    let seasons: Int?
    /// The US subscription services it streams on, the person's own first (Settings' Discover), and said to be theirs.
    /// Nil from a helper older than Dec 8, 2026.
    let streaming: [String]
    let yours: [String]?
    let cast: [Person]
    let more: [SearchResults.Title]

    var trailerURL: URL? { trailer.flatMap { OutsideLink.url("https://www.youtube.com/watch?v=\($0)") } }
}

/// The helper's `episode` reply: what one episode's own page shows beyond its show's list (`episodes`). All of what
/// happens in it, when it first aired, its US rating, IMDb's score, who directed and wrote it, its guest stars, and its
/// file as the library has it.
nonisolated struct EpisodeAbout: Codable {
    struct Guest: Codable, Hashable {
        /// `character` is empty when Jellyfin doesn't say.
        let name, character: String
    }
    /// As a movie's in the library.
    struct File: Codable, Hashable {
        let size: Int
        /// Sonarr's, "WEBDL-2160p", and what to call it, "4K".
        let quality, label: String
        /// Empty when Sonarr has not read the file's details.
        let video: Library.Movie.Video?
        let audio: Library.Movie.Audio?
        let subtitles: [String]
        let added: Double?
        /// Why it came as a lesser copy (LesserNote), as a movie's `note`.
        var note: String?

        /// "4K Dolby Vision", "4K HDR", "4K", or nothing.
        var qualityNote: String { pictureQuality(label: label, range: video?.range ?? "") }
    }
    let id, title, overview, certification: String
    let season, number: Int
    /// The day it first aired, as that day's midnight in UTC: read it in GMT (airedDay), or a viewer west of UTC sees the
    /// day before. Nil when neither Jellyfin nor Sonarr knows.
    let aired: Double?
    let ratings: TitleAbout.Ratings
    let directors, writers: [String]
    let guests: [Guest]
    /// Nil when Sonarr has no file for it, or didn't answer.
    let file: File?

    /// "Directed by", "Written by", "Guest Stars", "Quality" and the rest, for the page's Information. A row with nothing
    /// to say is empty.
    @MainActor var information: [(String, String)] {
        let joined = { (parts: [String]) in parts.filter { !$0.isEmpty }.joined(separator: " · ") }
        // "4K Blu-ray" from Sonarr's "Bluray-2160p", as a movie's page says it.
        let source = file?.quality.split(separator: "-").first.map(String.init) ?? ""
        let name = ["Bluray": "Blu-ray", "WEBDL": "Web", "WEBRip": "Web", "HDTV": "TV", "Remux": "Remux", "DVD": "DVD"][source] ?? ""
        return [
            (directors.count == 1 ? "Director" : "Directors", directors.joined(separator: ", ")),
            (writers.count == 1 ? "Writer" : "Writers", writers.joined(separator: ", ")),
            ("Guest Stars", guests.map(\.name).joined(separator: ", ")),
            ("Quality", joined([file?.label ?? "", name])),
            ("Video", file?.video.map { joined([$0.resolution, $0.range, $0.codec]) } ?? ""),
            ("Audio", file?.audio.map { joined([$0.codec, $0.channels]) } ?? ""),
            ((file?.audio?.languages.count ?? 0) == 1 ? "Language" : "Languages", languageNames(file?.audio?.languages ?? [])),
            ("Subtitles", subtitleNames(file?.subtitles ?? [])),
            ("Size", (file?.size ?? 0) > 0 ? fileSize(file?.size ?? 0) : ""),
            ("Added", file?.added.map { Date(timeIntervalSince1970: $0).formatted(date: .abbreviated, time: .omitted) } ?? ""),
        ]
    }

    /// "Mar 4, 2024", the day it aired wherever this is read.
    var airedDay: String {
        aired.map { Date(timeIntervalSince1970: $0).formatted(Date.FormatStyle(date: .abbreviated, time: .omitted, timeZone: .gmt)) } ?? ""
    }

    /// "Aired Mar 4, 2024".
    var airedWords: String { aired == nil ? "" : "Aired " + airedDay }
}

/// "Season 2, Episode 5", "Special 3".
nonisolated func episodeName(season: Int, number: Int) -> String {
    season == 0 ? "Special \(number)" : "Season \(season), Episode \(number)"
}

/// The helper's `ratings` in `bookAbout`: Hardcover's score for the book, when it has the book, Goodreads' once
/// the server has read its page (with how many of its reviews the server keeps), and where Goodreads and The StoryGraph
/// have it.
nonisolated struct BookRatings: Codable {
    struct Hardcover: Codable {
        struct Series: Codable {
            let name: String
            let position, count: Int
        }
        let id: Int
        /// Nil while nobody has rated it.
        let score: Double?
        let votes, reviews: Int
        let url: String?
        /// Its place in a series of more than one book.
        let series: Series?
    }
    struct Goodreads: Codable {
        let url: String
        /// Nil until the server has read Goodreads' page for the book, and for a book there without one.
        let score: Double?
        let votes, reviews: Int?
        /// Goodreads' number for the book, "4242", while the server keeps some of its reviews.
        let id: String?
        /// How many of its reviews the server keeps, 1 or more; nil while it keeps none.
        let kept: Int?
    }
    struct Link: Codable { let url: String }
    let hardcover: Hardcover?
    let goodreads: Goodreads?
    let storygraph: Link?
}

/// The helper's `bookReviews` reply, a Hardcover book's most liked reviews, and its page; and its `goodreadsReviews`
/// reply, the reviews the server keeps of a Goodreads book.
nonisolated struct BookReviews: Codable {
    struct Review: Codable {
        let user: String
        let rating: Double?
        /// Plain paragraphs, a blank line between them.
        let text: String
        let spoiler: Bool
        /// How many liked it.
        let likes: Int
        /// "2025-11-02", or nothing.
        let date: String

        /// "Nov 2, 2025", as the day it was written wherever the person is.
        var dateName: String {
            let parts = date.split(separator: "-").compactMap { Int($0) }
            guard parts.count == 3, let day = DateComponents(calendar: .current, year: parts[0], month: parts[1], day: parts[2]).date
            else { return "" }
            return day.formatted(date: .abbreviated, time: .omitted)
        }
    }
    let reviews: [Review]
    let url: String?
}

extension TitleAbout {
    /// Its ratings from the sites the person shows (Settings' Discover, on every device).
    var shownRatings: Ratings {
        let on = Preferences.shared.values.ratings
        return Ratings(imdb: on["imdb"] == false ? nil : ratings.imdb, rottenTomatoes: on["rottenTomatoes"] == false ? nil : ratings.rottenTomatoes,
                       letterboxd: on["letterboxd"] == false ? nil : ratings.letterboxd)
    }
}

extension EpisodeAbout {
    /// IMDb's score for the episode, unless the person hides IMDb's (Settings' Discover, on every device).
    var shownRatings: TitleAbout.Ratings {
        TitleAbout.Ratings(imdb: Preferences.shared.values.ratings["imdb"] == false ? nil : ratings.imdb, rottenTomatoes: nil, letterboxd: nil)
    }
}

/// The only sites a rating, review or trailer link may open, whatever the server sends.
nonisolated enum OutsideLink {
    static let hosts: Set<String> = ["www.imdb.com", "www.rottentomatoes.com", "editorial.rottentomatoes.com", "letterboxd.com",
                                     "www.youtube.com", "hardcover.app", "www.goodreads.com", "app.thestorygraph.com"]

    static func url(_ text: String?) -> URL? {
        guard let text, let url = URL(string: text), url.scheme == "https", let host = url.host(), hosts.contains(host) else { return nil }
        return url
    }
}

/// 141, 546K, 5.2M: a count of ratings or reviews, whole below a thousand.
nonisolated func compactCount(_ count: Int) -> String {
    count < 1000 ? count.formatted() : count.formatted(.number.notation(.compactName).precision(.significantDigits(1 ... 2)))
}

nonisolated struct TitleDetails: Codable {
    struct Season: Codable, Identifiable {
        let number, episodes: Int
        let requestable: Bool
        var id: Int { number }
    }
    let title, year, summary: String
    /// Seerr's state for it now, as a search result's.
    var status: Int?
    let canRequest: Bool
    let message: String
    let seasons: [Season]

    /// The seasons not yet asked for.
    var requestable: Set<Int> { Set(seasons.filter(\.requestable).map(\.number)) }
}

nonisolated struct RequestOutcome: Codable {
    let outcome, message: String
    let detail: String?
    /// Seerr has the request: not when it was turned down, or may never have got there.
    var wasSent: Bool { ["requested", "pending", "duplicate"].contains(outcome) }
    var words: String { [message, detail].compactMap(\.self).joined(separator: " ") }
}

nonisolated struct RequestList: Codable {
    struct Request: Codable, Identifiable {
        let id: Int
        let type, title, year, status: String
        let seasons: [Int]
        let picture: String?
        var tmdbId, tvdbId: Int?
        /// Fulfilled, even when the show it is part of is only partly in the library.
        var done: Bool?
        var isFulfilled: Bool { done == true || status == "In your library" }
    }
    struct Looking: Codable, Identifiable {
        let id, title, reason: String
        let picture: String?
        /// A season's episodes share a row when the reason is the same.
        let season: Int?
        let episodes: [Int]
        /// Whether the library already has a copy. Empty when Radarr could not say.
        let upgrade: Bool?
        /// The title's IDs, when Radarr or Sonarr named it.
        var tmdbId, tvdbId: Int?
        /// The rules let go once for it (CopyList.Rule ids). Missing from a helper older than Dec 19, 2026.
        var allowed: [String]?
        /// Where the selector is with it, as DownloadList.Finding has it, and when it looks again, in seconds since 1970, or
        /// 0. Missing from a helper older than release 8.
        var state: String?
        var next: Double?
        /// Why it took no copy, for a person, as DownloadList.Finding has it. Nil from a helper older than release 10.
        var why: String?
        /// On a server without a selector, what became of the request in a few words ("No copy found yet"), with the
        /// sentence in `reason`. Nil for the selector's own, and from a helper older than release 12.
        var brief: String?
        var symbol: String { id.hasPrefix("tv:") ? "tv" : "film" }
        /// Why it isn't here yet, in Downloads' words: the selector's own where the helper doesn't say where it is.
        var words: String { state.map { Finding.words($0, next: next ?? 0, reason: reason, why: why ?? "") } ?? reason }
        /// "Allowed once: Subtitle Tags and Fewer Seeders", while rules are let go for it.
        var allowedLine: String? {
            guard let allowed, !allowed.isEmpty else { return nil }
            return "Allowed once: " + allowed.map { CopyList.Rule.name(of: $0) }.formatted(.list(type: .and))
        }
    }
    let requests: [Request]
    let looking: [Looking]
}

/// Every copy Radarr or Sonarr found for a title still being looked for, with what turned each down, and the rules
/// Allow Once can let go for it (the helper's `copies`). Allow Once has the selector look again with those let go,
/// this title alone, until a copy starts downloading; Choose a Copy downloads the one picked, whatever turned it down.
nonisolated struct CopyList: Codable {
    struct Copy: Codable, Identifiable, Hashable {
        struct Block: Codable, Hashable {
            /// A Rule's id, or "other" for one Allow Once can't let go.
            let rule, words: String
        }
        let id, title, quality, group, indexer: String
        /// "", "Season pack", "Episode 3".
        let episodes: String
        let resolution, size, seeders, leechers, age: Int
        /// Radarr's or Sonarr's order of preference.
        let order: Int
        let languages: [String]
        let blocks: [Block]

        var sizeText: String { size.formatted(.byteCount(style: .file)) }
        /// What turned it down, in a line: "Tagged ESub, which Radarr reads as burned in. 3 seeders, under the 5 Radarr wants".
        var turnedDown: String { blocks.map(\.words).joined(separator: ". ") }
        /// Whether letting these rules go would let it through.
        func passes(letting allowed: Set<String>) -> Bool { blocks.allSatisfy { allowed.contains($0.rule) } }
        /// "1080p Bluray · 3.6 GB · 27 seeders · 1337x", and a show's episodes first.
        var facts: String {
            [episodes, quality, sizeText, seeders == 1 ? "1 seeder" : "\(seeders) seeders", indexer]
                .filter { !$0.isEmpty }.joined(separator: " · ")
        }
    }
    struct Rule: Codable, Identifiable, Hashable {
        let id, name, detail: String
        /// How many copies it turned down.
        let copies: Int

        /// A rule's name when only its id is known (a request's "Allowed once").
        static func name(of id: String) -> String {
            switch id {
            case "subtitles": "Subtitle Tags"
            case "seeders": "Fewer Seeders"
            case "quality": "720p"
            case "size": "Size Limits"
            case "groups": "Skipped Groups"
            case "language": "Audio Language"
            default: id
            }
        }
    }
    /// "Radarr" or "Sonarr".
    let app: String
    let copies: [Copy]
    let rules: [Rule]
    /// The rules let go for it now.
    let allowed: [String]
    /// Whether the server has a media selector. Without one, Allow Once downloads the best copy those let through.
    let selector: Bool
    let canAllow, canChoose: Bool
    /// Why the list is only to read, when it is.
    let note: String

    /// The fields `copies`, `allowOnce` and `takeCopy` ask with: the title's TMDB id, and a show's season.
    static func fields(type: String, tmdb: Int, season: Int?) -> [String: Any] {
        ["type": type, "id": tmdb, "season": season ?? NSNull()]
    }
}

/// What Allow Once or Choose a Copy did.
nonisolated struct CopyOutcome: Codable {
    let message: String
}

nonisolated struct BookResults: Codable {
    struct Book: Codable, Identifiable, Hashable {
        let provider, id, title: String
        let authors: [String]
        let year: String
        let picture: String?
        var author: String { authors.joined(separator: ", ") }
        var byline: String { [author, year].filter { !$0.isEmpty }.joined(separator: " · ") }
    }
    let books: [Book]
}

nonisolated struct BookReleases: Codable {
    struct Release: Codable, Identifiable {
        let id, title, format, language, size, indexer: String
        let seeders: Int
    }
    let releases: [Release]
}

nonisolated struct BookDownloads: Codable {
    struct Book: Codable, Identifiable, Equatable {
        let id, title, author, status: String
        let picture: String?
        /// Shelfmark's own state (queued, resolving, locating, downloading, complete, error, cancelled), ebook or audiobook,
        /// 0 to 1, and when it was asked for. Missing from a helper older than Dec 2.
        let state, format: String?
        let progress, added: Double?
        /// Why it failed, in Shelfmark's words, or "" when it doesn't say. Missing from a helper older than release 6, which
        /// can't try one again or take it off the list either.
        let reason: String?
        var didntFinish: Bool { state == "error" || state == "cancelled" }
    }
    let books: [Book]
}

/// A Hardcover book on Books' Discover: its score, its place in its series, the library book that is this one and the
/// formats Shelfmark is getting of it. Next in Your Series names the library book it comes after; a top list, the year
/// it won.
nonisolated struct BookCard: Codable, Hashable, Identifiable {
    let hardcover: Int
    let title: String
    /// "" when the book has none; nil when the card doesn't say (from an older helper, or a row kept from before), when
    /// its page keeps room for a line until the details come.
    let subtitle: String?
    let authors: [String]
    let year: Int?
    let score: Double?
    let votes: Int?
    let picture: String?
    let series: String?
    /// 1.5 for a novella between books.
    let position: Double?
    let count: Int?
    var library: String?
    var requested: [String]?
    var after: String?
    var awarded: Int?

    var id: Int { hardcover }
    var author: String { authors.joined(separator: ", ") }
    /// "★ 4.3 · Matt Dinniman", the line under a cover.
    var scoreLine: String { [score.map { "★ \($0.formatted(.number.precision(.fractionLength(1))))" } ?? "", author].filter { !$0.isEmpty }.joined(separator: " · ") }
    /// "2", "1.5": its number in its series.
    var number: String? { position.map { $0.rounded() == $0 ? String(Int($0)) : $0.formatted() } }
    /// "Book 1 of 8".
    var place: String? {
        guard let number, let count, count > 1 else { return nil }
        return "Book \(number) of \(count)"
    }
    func has(_ format: BookFormat) -> Bool { requested?.contains(format.rawValue) == true }
}

nonisolated extension BookCard {
    /// The helper sends `subtitle` null for a book without one, and older cards leave it out.
    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        hardcover = try container.decode(Int.self, forKey: .hardcover)
        title = try container.decode(String.self, forKey: .title)
        subtitle = container.contains(.subtitle) ? try container.decodeIfPresent(String.self, forKey: .subtitle) ?? "" : nil
        authors = try container.decode([String].self, forKey: .authors)
        year = try container.decodeIfPresent(Int.self, forKey: .year)
        score = try container.decodeIfPresent(Double.self, forKey: .score)
        votes = try container.decodeIfPresent(Int.self, forKey: .votes)
        picture = try container.decodeIfPresent(String.self, forKey: .picture)
        series = try container.decodeIfPresent(String.self, forKey: .series)
        position = try container.decodeIfPresent(Double.self, forKey: .position)
        count = try container.decodeIfPresent(Int.self, forKey: .count)
        library = try container.decodeIfPresent(String.self, forKey: .library)
        requested = try container.decodeIfPresent([String].self, forKey: .requested)
        after = try container.decodeIfPresent(String.self, forKey: .after)
        awarded = try container.decodeIfPresent(Int.self, forKey: .awarded)
    }
}

/// The helper's `bookDetails` reply, and Discover's featured books: a card with what a book's page shows. Featured ones
/// carry their place in the month's trending.
nonisolated struct BookDetails: Decodable {
    let card: BookCard
    let rank: Int?
    let pages: Int?
    let description: String?
    let genres: [String]?
    let moods: [String]?
    let isbn: String?
    let ratings: BookRatings?
    let seriesBooks: [BookCard]?

    private enum CodingKeys: String, CodingKey { case rank, pages, description, genres, moods, isbn, ratings, seriesBooks }

    init(from decoder: any Decoder) throws {
        card = try BookCard(from: decoder)
        let container = try decoder.container(keyedBy: CodingKeys.self)
        rank = try container.decodeIfPresent(Int.self, forKey: .rank)
        pages = try container.decodeIfPresent(Int.self, forKey: .pages)
        description = try container.decodeIfPresent(String.self, forKey: .description)
        genres = try container.decodeIfPresent([String].self, forKey: .genres)
        moods = try container.decodeIfPresent([String].self, forKey: .moods)
        isbn = try container.decodeIfPresent(String.self, forKey: .isbn)
        ratings = try container.decodeIfPresent(BookRatings.self, forKey: .ratings)
        seriesBooks = try container.decodeIfPresent([BookCard].self, forKey: .seriesBooks)
    }

    /// "2020 · Fantasy · 450 pages · Book 1 of 8", leaving out what is unknown. Its first genre alone: Hardcover's
    /// tags after it are often written in lower case ("litrpg").
    var facts: String {
        let genre = genres?.first.map { $0.prefix(1).uppercased() + $0.dropFirst() } ?? ""
        return [card.year.map(String.init) ?? "", genre, pages.map { "\($0) pages" } ?? "", card.place ?? ""]
            .filter { !$0.isEmpty }.joined(separator: " · ")
    }
}

/// The helper's `bookBrowse` reply: Books' Discover rows. Without a Hardcover token only the requests.
nonisolated struct BookBrowse: Decodable {
    let requests: [BookDownloads.Book]
    let featured: [BookDetails]
    let trending, next: [BookCard]
    let lists: [BookListSummary]
    let genres: [String]

    /// Nothing to show: no requests, and nothing from Hardcover.
    var isEmpty: Bool { requests.isEmpty && featured.isEmpty && trending.isEmpty && next.isEmpty && lists.isEmpty }
}

/// A top list on Books' Discover: Most Read This Year and the award winners, with the years it spans.
nonisolated struct BookListSummary: Codable, Hashable, Identifiable {
    let id, name, range: String
    let count: Int
    let pictures: [String]
}

/// The helper's `bookChart` reply: one top list in its order, an award's newest first.
nonisolated struct BookChart: Decodable {
    let id, name, range: String
    let updated: Int
    let books: [BookCard]
}

/// The helper's `bookGenre` reply: a page of a genre's books, most read first.
nonisolated struct BookGenre: Decodable {
    let genre: String
    let page: Int
    let more: Bool
    let books: [BookCard]
}

/// Someone in a search's results.
nonisolated struct PersonSummary: Codable, Hashable {
    let id: Int
    let name, knownFor: String
    let picture: String?
}

/// The helper's `person` reply. Each title has the shape of a search result.
nonisolated struct PersonDetails: Codable {
    let id: Int
    let name, department, born, place, biography: String
    let picture: String?
    let cast, directing: [SearchResults.Title]
}

/// The helper's `genres` reply. TMDB numbers movie and show genres apart.
nonisolated struct Genres: Codable {
    struct Genre: Codable { let id: Int; let name: String }
    let movie, tv: [Genre]
}

/// A genre by its name, with the number for movies, shows or both.
nonisolated struct Genre: Hashable {
    let name: String
    let movie, tv: Int?

    /// TMDB's shows join some movie genres in one: a show's Action & Adventure is under Action and Adventure alike,
    /// rather than a tile beside each.
    static let joined = ["Action & Adventure": ["Action", "Adventure"], "Sci-Fi & Fantasy": ["Science Fiction", "Fantasy"],
                         "War & Politics": ["War"]]

    static func all(_ genres: Genres) -> [Genre] {
        let movieNames = Set(genres.movie.map(\.name))
        // A show genre by each name it goes under, unless a movie genre doesn't have that name.
        var shows: [String: Int] = [:]
        for genre in genres.tv {
            let under = (joined[genre.name] ?? []).filter(movieNames.contains)
            for name in under.isEmpty ? [genre.name] : under { shows[name] = shows[name] ?? genre.id }
        }
        return movieNames.union(shows.keys).sorted().map { name in
            Genre(name: name, movie: genres.movie.first { $0.name == name }?.id, tv: shows[name])
        }
    }
}

/// A title someone asked for that is not fully in the library yet: its Seerr requests and the selector's jobs, as one.
nonisolated struct ActiveRequest: Identifiable {
    let id, type: String
    var title, year: String
    var picture: String?
    var tmdbId, tvdbId: Int?
    /// Newest first.
    var requests: [RequestList.Request] = []
    var looking: [RequestList.Looking] = []

    var symbol: String { type == "movie" ? "film" : "tv" }
    var seasons: [Int] { Set(requests.flatMap(\.seasons) + looking.compactMap(\.season)).sorted() }
    /// What the selector is doing when it has a job, otherwise where the newest request stands.
    var note: String { looking.first?.words ?? requests.first?.status ?? "" }
    var status: String? { requests.first?.status }
    /// What became of it on a server without a selector, in a few words, as Radarr or Sonarr has it.
    var brief: String? { looking.lazy.compactMap(\.brief).first }
    /// A row's one line: what became of it, "Looking for a copy" while the selector looks, else where the request stands.
    var line: String { looking.isEmpty ? status ?? "" : brief ?? "Looking for a copy" }

    /// Every title asked for and not yet fully in the library, each once. Titles are matched by their IDs; by name only
    /// when Radarr or Sonarr could not name a selector job. A job whose state is unknown is shown only beside a request.
    static func from(_ list: RequestList) -> [ActiveRequest] {
        var items: [ActiveRequest] = []
        func find(_ type: String, _ tmdb: Int?, _ tvdb: Int?, _ title: String) -> Int? {
            items.firstIndex {
                $0.type == type && (tmdb != nil || tvdb != nil
                    ? (tmdb != nil && $0.tmdbId == tmdb) || (tvdb != nil && $0.tvdbId == tvdb)
                    : $0.title.lowercased() == title.lowercased())
            }
        }
        for request in list.requests {
            if let i = find(request.type, request.tmdbId, request.tvdbId, request.title) {
                items[i].requests.append(request)
            } else {
                items.append(ActiveRequest(id: request.tmdbId.map { "\(request.type):\($0)" } ?? "request:\(request.id)",
                                           type: request.type, title: request.title, year: request.year, picture: request.picture,
                                           tmdbId: request.tmdbId, tvdbId: request.tvdbId, requests: [request]))
            }
        }
        for job in list.looking where job.upgrade != true {
            // A show's row the helper keys by its request ("request:12", for one Sonarr wasn't given) still names its TVDB ID.
            let type = job.id.hasPrefix("tv:") || job.tvdbId != nil ? "tv" : "movie"
            // Without Sonarr, an episode's job is named "Show S01E02".
            let title = job.tmdbId == nil ? job.title.replacing(/\ S\d+E\d+$/, with: "") : job.title
            if let i = find(type, job.tmdbId, job.tvdbId, title) {
                items[i].looking.append(job)
                if items[i].picture == nil { items[i].picture = job.picture }
            } else if job.upgrade == false {
                items.append(ActiveRequest(id: job.tmdbId.map { "\(type):\($0)" } ?? job.id, type: type, title: title, year: "",
                                           picture: job.picture, tmdbId: job.tmdbId, tvdbId: job.tvdbId, looking: [job]))
            }
        }
        // Active while the selector looks for a missing part, or while a request is open and the title is not all in.
        return items.filter { item in
            item.looking.contains { $0.upgrade == false }
                || (item.requests.contains { !$0.isFulfilled } && !item.requests.contains { $0.status == "In your library" })
        }
    }
}

/// An overview's first sentence, for a hero. The system's sentences also end after a title or an initial, so one
/// that ends in "Lt.", "Dr.", "J." or "U.S." goes on into the next: "Lt. Henri Vasseur, an officer, …", not "Lt.".
/// tests/first-sentence.swift checks this.
nonisolated func firstSentence(_ text: String) -> String {
    let titles: Set<String> = ["mr", "mrs", "ms", "dr", "st", "jr", "sr", "lt", "sgt", "capt", "col", "gen", "maj", "cpl",
                               "pvt", "adm", "cmdr", "prof", "rev", "fr", "gov", "sen", "rep", "det", "insp", "supt",
                               "mt", "ft", "vs"]
    var end = text.startIndex
    text.enumerateSubstrings(in: text.startIndex..., options: [.bySentences, .substringNotRequired]) { _, range, _, stop in
        end = range.upperBound
        let last = text[..<end].split(whereSeparator: \.isWhitespace).last ?? ""
        guard last.hasSuffix(".") else { stop = true; return }
        let word = last.dropLast().drop { !$0.isLetter }.lowercased()
        let initials = !word.isEmpty && word.split(separator: ".", omittingEmptySubsequences: false)
            .allSatisfy { $0.count == 1 && $0.first!.isLetter }
        stop = !titles.contains(word) && !initials
    }
    return text[..<end].trimmingCharacters(in: .whitespacesAndNewlines)
}

/// A movie's picture quality when it is worth saying, from Radarr's label and the file's range: "4K Dolby Vision",
/// "4K HDR", "4K". Nothing for 1080p and below.
nonisolated func pictureQuality(label: String, range: String) -> String {
    let hdr = range.contains("Dolby Vision") || range.uppercased().hasPrefix("DV") ? "Dolby Vision"
        : range.uppercased().contains("HDR") || range.uppercased().contains("HLG") ? "HDR" : ""
    let size = label == "4K" || label.contains("2160") ? "4K" : ""
    return [size, hdr].filter { !$0.isEmpty }.joined(separator: " ")
}

/// "99%" for something not yet done: rounded down, so it never reads 100% while it still goes.
nonisolated func percentDone(_ fraction: Double) -> String {
    (min((fraction * 100).rounded(.down), 99) / 100).formatted(.percent.precision(.fractionLength(0)))
}

/// "1 hr 8 min left". A minute at least.
nonisolated func timeLeft(_ seconds: Double) -> String { runtime(Int(max(seconds, 60) / 60)) + " left" }

/// "2 hr 18 min", "48 min". Empty for nothing.
nonisolated func runtime(_ minutes: Int) -> String {
    guard minutes > 0 else { return "" }
    let (hours, rest) = minutes.quotientAndRemainder(dividingBy: 60)
    return hours == 0 ? "\(rest) min" : rest == 0 ? "\(hours) hr" : "\(hours) hr \(rest) min"
}

/// The helper's `checkSite` reply: what happened when the server reached for a search site, step by step, and what it
/// means (`verdict`: ok, dns, missing, down, name, certificate or cloudflare).
nonisolated struct SiteCheck: Codable {
    struct Step: Codable, Hashable, Identifiable {
        let name, words: String
        let ok: Bool
        var id: String { name }
    }
    /// Whether the server can send Prowlarr's searches for a site through its VPN (can), whether this site goes that
    /// way (on), whether that's worth trying (offer), and the site's name in Prowlarr, if it's there.
    struct VPN: Codable {
        let can, on, offer: Bool
        let site: String?
    }
    let host, verdict, words: String
    let steps: [Step]
    /// Nil from a server before release 15.
    var vpn: VPN?
    /// Reached: from this network, or through the VPN.
    var isFine: Bool { verdict == "ok" || verdict == "vpn" }
}

/// What Use the VPN for This Site, or Stop Using the VPN, did.
nonisolated struct SiteVPN: Codable {
    let on: Bool
    let words: String
}

/// A home video's length from its seconds: "4 min", a minute at least. Empty for none.
nonisolated func videoLength(_ seconds: Int) -> String { seconds > 0 ? runtime(max(seconds / 60, 1)) : "" }

extension Library.Video {
    /// Where it starts: part way through, unless it was watched to its end.
    var resume: Double? { viewing.flatMap { $0.position > 0 && !$0.played ? $0.position : nil } }
    /// How far through, for its bar.
    var progress: Double? { resume.flatMap { runtime > 0 ? min($0 / Double(runtime), 1) : nil } }
    /// "12 min left" part way through, else how long it is.
    var note: String { resume.map { timeLeft(Double(runtime) - $0) } ?? videoLength(runtime) }
    var isWatched: Bool { viewing?.played == true }

    /// Whether a search finds it, by its title.
    func matches(_ query: String) -> Bool { query.isEmpty || title.localizedStandardContains(query) }
}

nonisolated func seasonNames(_ seasons: [Int]) -> String {
    seasons.isEmpty ? "" : (seasons.count == 1 ? "Season " : "Seasons ") + seasons.map(String.init).joined(separator: ", ")
}

nonisolated func episodeNames(_ episodes: [Int]) -> String {
    (episodes.count == 1 ? "Episode " : "Episodes ") + episodes.map(String.init).joined(separator: ", ")
}

/// Whether a book's chapters have their numbers in their names, as "Chapter 3", "3. The Letter" and "Part Two" do, so that
/// a count beside them would say it twice. A chapter without a name is called by its number. Opening credits and the
/// like have none, so it goes by most of them.
nonisolated func numberThemselves(_ chapters: [String]) -> Bool {
    let numbered = chapters.filter { name in
        let name = name.lowercased()
        return name.isEmpty || name.hasPrefix("chapter ") || name.hasPrefix("part ") || name.contains(where: \.isNumber)
    }
    return numbered.count * 2 > chapters.count
}

/// Which of the optional parts the server has, so the screens offer only what works there: "books" (Audiobookshelf),
/// "bookDownloads" (Shelfmark), "vpn" (and with it qBittorrent), "selector", "readAlong", "smallerCopies", "hardcover"
/// (a Hardcover token, for books' ratings and reviews) and "koreaderSync" (a KOReader sync login). Kept on the device with the last reply, so a missing part doesn't
/// show for a moment at launch.
@Observable final class ServerParts {
    static let shared = ServerParts()
    private struct Info: Decodable {
        let parts: [String]?
        let release: Int?
        let media: [String]?
    }

    /// Nil from a server before Dec 8, 2026, whose replies have no `parts`: it has them all.
    private(set) var parts: Set<String>? = (Remembered.value("serverInfo") as Info?)?.parts.map(Set.init)
    /// The helper's release, for what an older one can't do. 0 from one before Dec 23, 2026.
    private(set) var release: Int = (Remembered.value("serverInfo") as Info?)?.release ?? 0
    /// The kinds of media the server is for, as its setup was told: "movies", "shows", "books". Nil from a server
    /// before Dec 30, 2026, which is for movies and shows, and for books where it has Audiobookshelf.
    private(set) var media: Set<String>? = (Remembered.value("serverInfo") as Info?)?.media.map(Set.init)

    func has(_ part: String) -> Bool { parts?.contains(part) ?? true }

    /// Whether the server is for this kind of media: the apps show only the tabs and rows of the kinds it's for.
    func offers(_ kind: String) -> Bool { media?.contains(kind) ?? (kind == "books" ? has("books") : true) }
    /// Movies or shows, or both: what Discover, Jellyfin's player and the library's tabs are for.
    var offersVideo: Bool { offers("movies") || offers("shows") }

    /// What Home says when the library has none of what the server is for: the kinds by name, and where to find some.
    var nothingYet: (title: String, symbol: String, find: String, place: String) {
        guard offersVideo else { return ("No Books Yet", "books.vertical", "Find something to read in Books.", "Books") }
        let title = !offers("shows") ? "No Movies Yet" : !offers("movies") ? "No TV Shows Yet" : "No Movies or Shows Yet"
        return (title, "film.stack", "Find something to watch in Discover.", "Discover")
    }

    /// "a movie, show or book": what a search can find on this server.
    var findable: String {
        let names = [("movies", "movie"), ("shows", "show"), ("books", "book")].filter { offers($0.0) }.map(\.1)
        guard let last = names.last else { return "a title" }
        return "a " + (names.count > 1 ? names.dropLast().joined(separator: ", ") + " or " + last : last)
    }

    /// "Movies, shows and books": what can be asked for on this server, as a sentence starts.
    var requestable: String {
        let names = [("movies", "movies"), ("shows", "shows"), ("books", "books")].filter { offers($0.0) }.map(\.1)
        guard let last = names.last else { return "Titles" }
        let words = names.count > 1 ? names.dropLast().joined(separator: ", ") + " and " + last : last
        return words.prefix(1).uppercased() + words.dropFirst()
    }

    /// Radarr and Sonarr, those of the kinds the server is for, by the names the library's errors give them.
    var managers: [(id: String, name: String)] {
        [("radarr", "Radarr"), ("sonarr", "Sonarr")].filter { offers($0.0 == "radarr" ? "movies" : "shows") }
    }

    /// A server without the VPN has no downloader at all: what it is, where downloads would be, and what to do.
    var resting: String { has("vpn") ? "Idle" : "Online" }
    var cannotDownload: String { "\(Helper.serverName) can’t download until it has a VPN. Run setup again with your VPN’s config." }

    func read() async {
        if let info: Info = try? await Helper.call("serverInfo") { take(info) }
    }

    /// A Hardcover token for the server (setHardcover), which answers with its parts once Hardcover took it: Books'
    /// Discover then reads again. Throws the server's words when Hardcover turns it down.
    func addHardcover(_ token: String) async throws {
        take(try await Helper.call("setHardcover", ["token": token], timeout: 30))
    }

    private func take(_ info: Info) {
        (parts, release, media) = (info.parts.map(Set.init), info.release ?? 0, info.media.map(Set.init))
    }
}

#if os(macOS)     // The iPhone app keeps its own state.
/// The downloads list, refreshed while the app is visible.
@Observable final class Store {
    private(set) var list: DownloadList?
    private(set) var updated: Date?
    /// Why the list's last read failed: ServerState tells a refusal from no answer. Not a read while the server is out of
    /// reach (Reach): the tabs stay as they were under the offline page.
    private(set) var downloadsError: (any Error)?
    var failure: String? { downloadsError?.localizedDescription }
    /// The list couldn't be read since it last was: once it comes again, the screens read theirs too, as what kept it, such
    /// as Docker stopped, kept more than the list.
    private var isBehind = false
    private(set) var isChanging = false
    /// Changes when the screen on show should load again.
    private(set) var reloads = 0
    /// Each download's picture, by hash.
    private(set) var pictures: [String: String] = [:]
    var alert: String?
    /// The screen on show in the window. Another one empties the stack over the last.
    var section: ContentView.Section? = Preview.screen ?? .home {
        didSet {
            guard section != oldValue else { return }
            if !pages.isEmpty { pages = NavigationPath() }
            ahead = []
            arrival = Arrival(number: arrival.number + 1, way: .tab)
        }
    }
    /// The pages on the window's stack, over the screen on show: Discover's (`Page`) and titles' (`TitleLink`).
    var pages = NavigationPath() {
        didSet {
            guard pages.count != oldValue.count else { return }
            // Going back keeps the stack it left, for Forward; a page opened anew forgets them.
            if pages.count < oldValue.count { ahead.append(oldValue) } else if !isGoingForward { ahead = [] }
            arrival = Arrival(number: arrival.number + 1, way: pages.count > oldValue.count ? .forward : .back)
        }
    }
    /// The stacks gone back from, the last one first for Forward.
    private(set) var ahead: [NavigationPath] = []
    private var isGoingForward = false

    /// The server can't be reached: the offline page is over the screen and the pages on it, which stay as they were
    /// until it answers.
    private(set) var isAway = !Reach.shared.isOnline
    /// The show open on the offline page, over it.
    var awayShows: [OfflineShow] = [] {
        didSet {
            guard awayShows.count != oldValue.count else { return }
            arrival = Arrival(number: arrival.number + 1, way: awayShows.count > oldValue.count ? .forward : .back)
        }
    }
    /// What is on the window's stack: the pages, then out of reach the offline page over them, and what is open on that.
    var stack: NavigationPath {
        get {
            var stack = pages
            if isAway {
                stack.append(OfflinePlace())
                for show in awayShows { stack.append(show) }
            }
            return stack
        }
        set {
            guard isAway else { return pages = newValue }
            // Back from a show. Only the server answering takes the offline page away.
            let shows = newValue.count - pages.count - 1
            if (0..<awayShows.count).contains(shows) { awayShows.removeLast(awayShows.count - shows) }
        }
    }

    /// As Reach has it, whether or not a window is open.
    private func followReach() async {
        for await isOnline in Observations({ Reach.shared.isOnline }) where isAway == isOnline {
            (isAway, isBehind) = (!isOnline, false)
            awayShows = []
            arrival = Arrival(number: arrival.number + 1, way: .tab)     // It fades in as another tab does, and out.
            guard isOnline else { continue }
            // At once, as a poll can be seconds away, and whatever comes of the list: a server that has just started
            // answers before Docker does, and refuses the list until then.
            catchUp()
            Task { await refresh() }
        }
    }

    /// The server is back, or answers again: the screens read theirs, and what was watched here meanwhile goes up.
    private func catchUp() {
        reloads += 1
        Task { await readServices() }     // Or Docker stopped would still show.
        Task { await Downloaded.shared.sendPlaces() }
    }

    var canGoBack: Bool { isAway ? !awayShows.isEmpty : !pages.isEmpty }
    var canGoForward: Bool { !isAway && !ahead.isEmpty }

    func goBack() {
        guard canGoBack else { return }
        if isAway { awayShows.removeLast() } else { pages.removeLast() }
    }

    func goForward() {
        guard canGoForward, let next = ahead.popLast() else { return }
        isGoingForward = true
        pages = next
        isGoingForward = false
    }

    /// Another screen on show, from the View menu's ⌘-numbers or the menu bar item. The offline page stays.
    func show(_ wanted: ContentView.Section) { if !isAway { section = wanted } }

    /// How what fills the window last changed, set in the same moment as the change, so the content's arrival
    /// (`Arriving`) starts on the frame it shows.
    private(set) var arrival = Arrival()
    /// qBittorrent's settings, for the speed limit menu. Empty until they have been read.
    private(set) var settings: Settings?
    /// The stack's parts and indexers, for what needs attention, read every 30 seconds while a window is on show, and
    /// as often as Server Details reads them.
    var services: ServiceStatus?
    /// The part Server Details scrolls to as it opens: Home's row for it was clicked.
    var serverFocus: String?
    /// The VPN as it was last read, for the server's popover, and whether the last try failed, as with Docker stopped.
    private(set) var vpn: VPN?
    private(set) var vpnIsUnknown = false
    /// The download speed over the last ten minutes, one reading each time the list is read.
    private(set) var history: [(time: Date, speed: Int)] = []
    /// Words the library has no title for, which Discover looks for as it comes on show.
    var toDiscover: String?
    /// The download whose details Downloads shows once its list is here: a notification about it was clicked, or Home's
    /// row for it.
    var toShow: String?
    /// Opens a window for a clicked notification, which can come while none is open. From the menu bar item and the main
    /// window.
    @ObservationIgnored var open: OpenWindowAction?

    /// Shows what a clicked notification is about: a title's or a book's page over the screen on show, so Back returns
    /// there; a download's details on Downloads; Server Details for the VPN. Out of reach the window has only what is on
    /// this Mac.
    func follow(_ link: NoticeLink) async {
        for _ in 0..<50 where open == nil { try? await Task.sleep(for: .milliseconds(100)) }     // The click opened the app.
        open?(id: link == .server ? "server" : "main")
        NSApp.activate()
        guard Reach.shared.isOnline else { return }
        switch link {
        case .title(let title): pages.append(TitleLink.title(title))
        case .show(let picture):
            if LibraryStore.shared.library == nil { await LibraryStore.shared.load() }
            let show = LibraryStore.shared.library?.shows?.first { $0.picture == picture }
            if let show { pages.append(TitleLink.show(show.id)) }
        case .audiobook(let item):
            if BookShelf.shared.books == nil { await BookShelf.shared.load() }
            let book = BookShelf.shared.books?.first { $0.audiobook?.item == item }
            if let book { pages.append(BookLink(id: book.id)) }
        case .download(let hash):
            section = .downloads
            toShow = hash
        case .server: break
        }
    }
    /// What the screen on show wants in the toolbar's search, and whether its field is open.
    var find: Find?
    var isSearching = false
    /// Counts ⌘F, which puts the keyboard in the search field even when it is already open.
    private(set) var findPresses = 0
    func pressFind() {
        isSearching = true
        findPresses += 1
    }
    /// The screens whose picture is under the toolbar now (Home's, Discover's): on show, the toolbar draws nothing
    /// behind its tabs.
    var heroesUnderToolbar: Set<ContentView.Section> = []
    private var isReadingServices = false
    private var changes = 0
    private var askedForPictures: (hashes: Set<String>, time: Date)?
    private var lastRead = Date.distantPast
    /// Since when a menu is open, the menu bar item's most often.
    @ObservationIgnored private var menuOpened: Date?
    /// For two minutes at most while a menu is open, nothing is read again and Home's picture doesn't turn: anything
    /// new the menu shows rebuilds it, and the picture turning redraws it, either closing the submenu open in it, a
    /// request's Allow among them.
    var menuIsOpen: Bool { (menuOpened?.timeIntervalSinceNow ?? -.infinity) > -120 }

    /// Whether a window of the app can be seen. The menu bar item's own window does not count.
    static var isOnShow: Bool {
        NSApp.windows.contains { $0.occlusionState.contains(.visible) && !$0.className.contains("StatusBar") }
    }

    static var showsMenuBarItem: Bool { UserDefaults.standard.object(forKey: "showsMenuBarItem") as? Bool ?? true }

    init() {
        Notifier.shared.store = self
        Task { await keepRefreshing() }
        Task { await followReach() }
        for (name, open) in [(NSMenu.didBeginTrackingNotification, true), (NSMenu.didEndTrackingNotification, false)] {
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.menuOpened = open ? .now : nil }
            }
        }
    }

    /// Every 5 seconds while a window is on show, and the stack's parts every 30. With only the menu bar item, the
    /// list every 30. What the notifications need besides, every two minutes.
    private func keepRefreshing() async {
        var turn = 0
        while !Task.isCancelled {
            if menuIsOpen {
                try? await Task.sleep(for: .seconds(1))
                continue
            }
            if Store.isOnShow || lastRead.timeIntervalSinceNow < -25 {
                // With no window nothing else asks whether the server is back (Reach), and the notifications wait for it.
                if !Store.isOnShow, !Reach.shared.isOnline { await Reach.shared.check() }
                await refresh()
            }
            // At once the first time a window is on show, for what needs attention.
            if Store.isOnShow, turn % 6 == 0 || services == nil { Task { await readServices() } }
            if turn % 24 == 0 { Task { await Notifier.shared.check() } }     // Requests in the library, the VPN down.
            turn += 1
            try? await Task.sleep(for: .seconds(5))
        }
    }

    /// Refresh, ⌘R, and Try Again. Out of reach, it asks whether the server is back, which reads everything.
    func refreshEverything() async {
        guard Reach.shared.isOnline else { return await Reach.shared.check() }
        Screens.shared.begin(fresh: true)     // Every screen's answers at once, read anew, for the screens reading again.
        reloads += 1
        await refresh()
        await readSettings()
        await readServices()
    }

    func readServices() async {
        guard !isReadingServices else { return }
        isReadingServices = true
        defer { isReadingServices = false }
        if let read: ServiceStatus = try? await Helper.call("services", timeout: 40) { services = read }
        await ServerParts.shared.read()
    }

    /// The screens, in the tabs' order, which the ⌘-numbers follow: those of the kinds of media the server is for, so
    /// Books only on a server with Audiobookshelf, and Discover only on one for movies or shows.
    var sections: [ContentView.Section] {
        let parts = ServerParts.shared
        return ContentView.Section.allCases.filter {
            switch $0 {
            case .books: parts.has("books")
            case .movies: parts.offers("movies")
            case .shows: parts.offers("shows")
            case .requests: parts.offersVideo
            case .home, .downloads: true
            }
        }
    }

    /// While it changes, again every five seconds, for as long as what asked is on show. A read can fail then too, as its
    /// parts are made anew, and says nothing.
    func readVPN() async {
        guard ServerParts.shared.has("vpn") else { return }
        while !Task.isCancelled {
            do {
                (vpn, vpnIsUnknown) = (try await Helper.call("vpn", timeout: 40), false)
            } catch where !Task.isCancelled {
                vpnIsUnknown = vpn?.isChanging != true
            } catch {}
            guard vpn?.isChanging == true else { return }
            try? await Task.sleep(for: .seconds(5))
        }
    }

    /// qBittorrent's, which runs only behind the VPN.
    func readSettings() async {
        guard ServerParts.shared.has("vpn") else { return }
        if let read: Settings = try? await Helper.call("settings") { settings = read }
    }

    /// Call when another screen saves the settings, so the speed limit menu shows them.
    func noteSettings(_ saved: Settings) { settings = saved }

    /// Changes only the download limit. The upload limit is read first, so it stays as it is.
    func setDownloadLimit(_ bytes: Int) async {
        guard !isChanging else { return }
        isChanging = true
        defer { isChanging = false }
        do {
            let current: Settings = try await Helper.call("settings")
            do {
                settings = try await Helper.call("setLimits", ["download": bytes, "upload": current.uploadLimit])
            } catch {
                alert = changeProblem(error)
                await readSettings()
            }
        } catch {
            alert = error.localizedDescription
        }
    }

    func refresh() async {
        let started = changes
        lastRead = .now
        let result: Result<DownloadList, any Error>
        do { result = .success(try await Helper.call("downloads")) } catch { result = .failure(error) }
        // A list read before a change finished would show the old state again.
        guard started == changes else { return }
        switch result {
        case .success(let new):
            if isBehind { catchUp() }
            (list, updated, downloadsError, isBehind) = (new, .now, nil, false)
            Notifier.shared.notice(new)
            history.append((.now, new.downloadSpeed))
            history.removeAll { $0.time.timeIntervalSinceNow < -600 }
            Task { await findPictures(for: Set(new.downloads.map(\.hash))) }
        case .failure(let error):
            isBehind = true
            // Unanswered: the failure waits for the ping, so a window going offline never shows it for a moment first.
            if case Helper.Failure.noAnswer = error, Reach.shared.isOnline { _ = await Reach.shared.isThere() }
            // Refused for the first time: the stack's parts at once, so Docker stopped shows as that without waiting.
            if downloadsError == nil, case Helper.Failure.refused = error { Task { await readServices() } }
            if Reach.shared.isOnline { downloadsError = error }
        }
    }

    /// Asks when there are new downloads, and now and then for any that had no picture.
    private func findPictures(for hashes: Set<String>) async {
        guard !hashes.isSubset(of: pictures.keys) else { return }
        if let asked = askedForPictures, asked.hashes == hashes, asked.time.timeIntervalSinceNow > -300 { return }
        askedForPictures = (hashes, .now)
        if let found: DownloadPictures = try? await Helper.call("pictures") { pictures = found.pictures }
    }

    /// Returns whether the server confirmed the change.
    @discardableResult
    func change(_ action: String, _ fields: [String: Any]) async -> Bool {
        guard !isChanging else { return false }
        isChanging = true
        changes += 1
        var confirmed = false
        do {
            let _: Nothing = try await Helper.call(action, fields)
            confirmed = true
        } catch {
            alert = changeProblem(error)
        }
        changes += 1
        isChanging = false
        await refresh()
        return confirmed
    }
}

#endif

func changeProblem(_ error: any Error) -> String {
    switch error {
    case Helper.Failure.noAnswer, Helper.Failure.unreadable:
        "\(Helper.serverName) did not confirm the change. Check whether it happened before trying again."
    default: error.localizedDescription
    }
}
