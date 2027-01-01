import AVKit
import MediaAccessibility
import MediaPlayer
import SwiftUI

/// The helper's `play` reply: what to stream and where the person left off. A movie's address carries this Mac's own
/// Jellyfin sign-in, so neither it nor an error about it ever reaches the screen.
nonisolated struct Playback: Codable {
    struct Chapter: Codable, Hashable {
        let title: String
        let start: Double
    }
    struct Subtitles: Codable, Hashable {
        let title: String
        let index: Int
        /// Picture-based: Jellyfin burns them into the picture, in a stream of their own.
        let burnIn: Bool
        /// As Jellyfin has it ("eng"), or "".
        let language: String
        /// Only the lines spoken in another language. Nil from a helper older than Dec 7.
        let forced: Bool?
    }
    struct Audio: Codable, Hashable {
        let title: String
        let index: Int
        let language: String
    }
    let what, id, session, source, title, subtitle: String
    let url: URL
    let mime: String?
    /// Bits a second: what streams, and what the file has. Nil for a book.
    let bitrate, sourceBitrate: Int?
    /// The cap it streams under (0 for none): Automatic asks with -1 and the server picks where it starts, by where this
    /// Mac is. What streams, in words ("4K HDR · 11 Mbps"), and whether this Mac is on the server's network ("home") or
    /// "away". Nil from a helper older than Dec 11, and for a book or a download.
    var cap: Int? = nil
    var stream: String? = nil
    var network: String? = nil
    let position, duration: Double
    /// The episode after this one in its show.
    struct Next: Codable, Hashable {
        let id, title, subtitle: String
    }
    /// An intro, a recap or the credits, as Intro Skipper found them on the server.
    struct Segment: Codable, Hashable {
        let kind: String
        let start, end: Double
    }
    let chapters: [Chapter]
    let subtitles: [Subtitles]
    let picture: String?
    let next: Next?
    let segments: [Segment]
    /// The file's audio, and the one streaming. A book has none to choose.
    let audio: [Audio]
    let audioIndex: Int?
    /// An episode's show, whose audio and subtitles are remembered.
    let show: String?
    /// The title's original language ("hin"), or "", which audio with no language is taken to be in. Nil from a helper
    /// older than Dec 7.
    let original: String?
    /// Jellyfin's trickplay pictures, for the timeline: sheets of `columns` by `rows`, one picture every `interval`
    /// seconds. None until Jellyfin has made them, for a book, and for a download, which has its own file to look in.
    struct Thumbnails: Codable, Hashable {
        let width, height, columns, rows, count: Int
        let interval: Double
    }
    let thumbnails: Thumbnails?

    var isBook: Bool { what == "book" }
    /// Downloaded to this Mac: no session on the server, and nothing to switch. (The stand-in for the server streams
    /// files too, so the address doesn't tell.)
    var isKept: Bool { session.isEmpty }
    var credits: Segment? { segments.first { $0.kind == "credits" } }
}

/// Something the title and book pages play.
nonisolated struct Playable: Hashable {
    /// A video is one of the person's own that Radarr doesn't know (the library's `videos`), by Jellyfin's ID.
    enum Kind: String { case movie, episode, video, book }
    let kind: Kind
    /// A TMDB number for a movie, else Jellyfin's or Audiobookshelf's ID.
    let id: String
    /// Its poster, for Now Playing.
    var picture: String?

    static func movie(_ tmdb: Int, picture: String? = nil) -> Playable { Playable(kind: .movie, id: String(tmdb), picture: picture) }
    static func episode(_ id: String, picture: String? = nil) -> Playable { Playable(kind: .episode, id: id, picture: picture) }
    static func book(_ id: String, picture: String? = nil) -> Playable { Playable(kind: .book, id: id, picture: picture) }
    static func video(_ id: String, picture: String? = nil) -> Playable { Playable(kind: .video, id: id, picture: picture) }
    /// Whichever episode of the show with this picture plays, for its Play's spinner before the episode is known.
    static func show(picture: String?) -> Playable { Playable(kind: .episode, id: "", picture: picture) }
}

/// Where the person is in a movie or an episode, as Jellyfin keeps it.
nonisolated struct Viewing: Codable, Hashable {
    let position: Double
    let played: Bool
    /// When it was last played. Nil when it never was, and from a helper older than Dec 23.
    var last: Double?
}

/// The helper's `episodes` reply: what Jellyfin has of one show, in order, and the one to play next.
nonisolated struct Episodes: Codable {
    struct Episode: Codable, Identifiable, Hashable {
        let id, title: String
        let season, number, runtime: Int
        let position: Double
        let played: Bool
        /// The episode's own picture, at 16:9. Nil from a helper older than Dec 7, or when TMDB and TVDB have none.
        let still: String?
        /// What happens in it. Nil from a helper older than Dec 7's second change.
        let overview: String?
    }
    let episodes: [Episode]
    let next: String?
    /// Jellyfin's ID for the show, under which its audio language is remembered.
    let show: String?
    /// When one of them was last played, and whether the show was taken off Continue Watching and not played since. Nil
    /// from a helper older than Dec 23.
    var last: Double?
    var left: Bool?
}

/// Plays one title at a time in the player window, and tells the server where the person is: once a minute, when a
/// movie pauses, and when it stops. Jellyfin and Audiobookshelf decide from that what counts as watched.
@Observable final class Player {
    static let shared = Player()

    /// The window that started what plays. Each window stops only what it started, so one closing late never
    /// ends what the other has just begun.
    enum Seat { case player, reader }

    /// The most a movie's stream may carry, in bits a second. Automatic follows the link through the movie; Original
    /// never re-encodes.
    enum Quality: Int, CaseIterable, Identifiable {
        case automatic = -1, original = 0, high = 20_000_000, medium = 8_000_000, low = 3_000_000
        var id: Int { rawValue }
        var name: String {
            switch self {
            case .automatic: "Automatic"
            case .original: "Original"
            case .high: "High, 20 Mbps"
            case .medium: "Medium, 8 Mbps"
            case .low: "Low, 3 Mbps"
            }
        }
    }

    static let device = Host.current().localizedName ?? "Mac"
    /// Audiobookshelf's sign-in limit allows a report this often, and not much more.
    private static let reportEvery = Duration.seconds(60)
    /// The name the player asks Jellyfin under, which the server's own asking uses too (helper.py `warm_stream`).
    private static let agent = "Prism"
    /// Seconds of picture fetched before it starts.
    private static let startAfter = 2.0

    let player = AVPlayer()
    private(set) var playback: Playback?
    private(set) var isStarting = false
    private(set) var failure: String?
    /// Why a Play pressed outside the player didn't start, for the main window to say: the player window opens only
    /// once the server answers, so a refusal doesn't open a window just to show it.
    var unstarted: String?
    /// A Play pressed outside the player, while the server is asked to start it: its button shows a spinner and
    /// presses on it do nothing; the other Play buttons are disabled (`waitsToPlay`).
    private(set) var waiting: Playable?

    /// A show's Play, which looks up the episode once pressed, asks with no ID and its show's picture (`Playable.show`).
    func isWaiting(for playable: Playable?) -> Bool {
        guard let waiting, let playable, waiting.kind == playable.kind else { return false }
        return waiting.id == playable.id || playable.id.isEmpty && playable.picture != nil && waiting.picture == playable.picture
    }
    /// Another Play waits: this one is disabled.
    func isBusy(besides playable: Playable?) -> Bool { waiting != nil && !isWaiting(for: playable) }
    /// The subtitles chosen, the line on show, and a word about subtitles that didn't load.
    private(set) var subtitles: Playback.Subtitles?
    private(set) var isLoadingSubtitles = false
    private(set) var isLoadingAudio = false
    private(set) var line = ""
    private(set) var notice = ""
    /// The picture's own size, zero until it is known: subtitles sit on the picture, not on the black around it.
    private(set) var pictureSize = CGSize.zero
    /// The chapter playing, as an index into the playback's chapters.
    private(set) var chapter: Int?
    /// Seconds until the next episode plays, while its card is on show.
    private(set) var upNext: Double?
    /// The intro or recap playing, which Skip Intro or Skip Recap jumps past.
    private(set) var skippable: Playback.Segment?
    /// How long Up Next counts down before the next episode plays.
    static let countdown = 15.0
    /// Up Next was closed, so the episode ends without playing the next.
    @ObservationIgnored private var keepsToThis = false
    /// The intros and recaps skipped by themselves this time it plays, by where they start: one
    /// the person seeks back into plays.
    @ObservationIgnored private var skipped: Set<Double> = []
    /// Up Next counts down and plays the next episode by itself (Settings' Play next episode); else it waits for Play.
    var playsNext: Bool { Preferences.shared.values.playNextEpisode }
    /// Seconds the subtitles are moved later (or earlier, below zero), for this title.
    private(set) var subtitleDelay = 0.0
    /// The sleep timer chosen for a book, and whole minutes of listening left on it.
    private(set) var sleep: Sleep?
    private(set) var sleepMinutesLeft: Int?
    @ObservationIgnored private var sleepLeft = 0.0
    /// A book's speed, kept between books, as Apple's Books keeps it, on every device (Settings' Books). A movie starts
    /// at 1×. Only the speeds the menu offers are kept.
    @ObservationIgnored private var bookSpeed: Float {
        get { Float(Preferences.shared.values.bookSpeed) }
        set {
            guard let speed = Preferences.speeds.first(where: { abs($0 - Double(newValue)) < 0.01 }) else { return }
            Preferences.shared.change { $0.bookSpeed = speed }
        }
    }
    /// How far a book's skip buttons and the remote's skip, in seconds (Settings' Books).
    var skipBack: Int { Preferences.shared.values.skipBack }
    var skipForward: Int { Preferences.shared.values.skipForward }

    enum Sleep: Hashable {
        case minutes(Int), chapterEnd
    }
    private(set) var seat = Seat.player
    /// Kept between launches, on this Mac.
    private(set) var quality = Quality(rawValue: UserDefaults.standard.object(forKey: "streamQuality") as? Int ?? -1) ?? .automatic {
        didSet { UserDefaults.standard.set(quality.rawValue, forKey: "streamQuality") }
    }

    /// What was asked for, which Try Again plays again.
    @ObservationIgnored private(set) var playing: Playable?
    /// Whether the server still has the session open, so it is told once that it stopped.
    @ObservationIgnored private var isOpen = false
    @ObservationIgnored private var startedAt = 0.0
    /// Automatic's rule for this title, which knows when it last changed the stream.
    @ObservationIgnored private var automatic = AutomaticQuality()
    /// When the server was last told the link's speed (`link`), which it keeps for this network away.
    @ObservationIgnored private var linkTold = Date.distantPast
    /// What the stream was asked for: its most bits a second (0 for the original), and the subtitles burned in (-1 for none).
    @ObservationIgnored private var cap = 0
    @ObservationIgnored private var burn = -1
    /// The audio picked in the Audio menu for this title, or -1 for the show's remembered language or Jellyfin's pick.
    @ObservationIgnored private var audioChoice = -1
    @ObservationIgnored private var cues: [Cue] = []
    /// What Apple's Subtitles menu was last set to on the item playing, by the app or by the person: a change from it
    /// that they didn't make there is the system's, and goes back.
    @ObservationIgnored private var menuOption: AVMediaSelectionOption?
    /// The language of what macOS makes from the sound ("Transcribed"), picked by the person in Apple's menu where the
    /// title has no text of its own in that language: the system draws it, on each new stream too.
    @ObservationIgnored private var transcribed: String?
    /// When a menu last sent its action, and what played then: the person picks in Apple's menu only through one, once
    /// the title is there, so a menu's Play isn't taken for a pick.
    @ObservationIgnored private var menuPicked: (item: AVPlayerItem, at: Date)?
    /// Subtitles were picked in this title: the ones it starts with don't replace them.
    @ObservationIgnored private var subtitlesPicked = false
    @ObservationIgnored private var listened = 0.0
    @ObservationIgnored private var lastTick: Date?
    /// Where it was then.
    @ObservationIgnored private var lastTime = 0.0
    @ObservationIgnored private var watchers: [Task<Void, Never>] = []
    @ObservationIgnored private var switching: Task<Bool, Never>?

    var hasSession: Bool { isOpen }

    /// Where the person is, once the stream is ready: before that, the player's time is the start of the stream.
    var time: Double? { isReady && player.currentTime().seconds.isFinite ? player.currentTime().seconds : nil }

    private init() {
        player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 4), queue: .main) { [weak self] time in
            MainActor.assumeIsolated { self?.tick(time.seconds) }
        }
        listenForRemote()
        // As it is sent, before the menu's own action changes anything.
        NotificationCenter.default.addObserver(forName: NSMenu.willSendActionNotification, object: nil, queue: nil) { _ in
            MainActor.assumeIsolated { Player.shared.menuPicked = Player.shared.player.currentItem.map { ($0, .now) } }
        }
    }

    /// Ends what plays, then starts this: from where the person left it, or from `position`, as a book's chapter does.
    /// With `opening`, the player window opens once the server answers; a refusal goes to `unstarted` instead, unless
    /// the window is already on show.
    func play(_ playable: Playable, fromStart: Bool = false, at position: Double? = nil, from seat: Seat = .player,
              opening: OpenWindowAction? = nil) async {
        self.seat = seat
        // Pressed outside the player, nothing of it is set as playing until the server answers: no starting state
        // anywhere, and nothing to take back on a refusal. A start inside the player replaces one that waits.
        if opening != nil {
            if isWaiting(for: playable) { return }
            waiting = playable
        } else {
            waiting = nil
        }
        await stop(then: playable)
        let isCurrent = { opening == nil ? self.playing == playable : self.waiting == playable }
        let wasOpen = NSApp.windows.contains { $0.identifier?.rawValue.hasPrefix("player") == true && $0.isVisible }
        // Automatic leaves the start to the server (-1): the original at home, 12 Mbps away, less on a network it knows
        // is slower. From there it follows what the stream fetches.
        cap = quality == .automatic ? -1 : quality.rawValue
        (automatic, linkTold) = (AutomaticQuality(), .distantPast)
        do {
            // A downloaded title plays from this Mac, even while the server answers.
            let reply: Playback = if let kept = Downloaded.shared.title(for: playable) {
                await Downloaded.shared.playback(of: kept, fromStart: fromStart)
            } else {
                try await ask(playable, fromStart: fromStart)
            }
            if cap < 0 { cap = reply.cap ?? 0 }
            // Closed or replaced while it started: that session ends at once.
            if isCurrent() {
                if opening != nil { (playing, isStarting) = (playable, true) }
                opening?(id: "player")
                player.defaultRate = reply.isBook ? bookSpeed : 1
                begin(reply, at: position ?? reply.position)
                if !reply.isBook { Task { await keep(reply.show.map(remembered) ?? .init(), in: reply) } }
            } else if !reply.isKept {
                send(reply, position: reply.position, done: true)
            }
        } catch {
            if isCurrent() {
                if opening == nil || wasOpen {
                    (playing, failure) = (playable, error.localizedDescription)
                } else {
                    unstarted = error.localizedDescription
                }
            }
        }
        if playing == playable { isStarting = false }
        if waiting == playable { waiting = nil }
    }

    func retry() async {
        if let playing { await play(playing, from: seat) }
    }

    /// What plays goes on in the other window, as Read Along takes a book from the player to the reader: the
    /// window it leaves can close without stopping it.
    func hand(to seat: Seat) { self.seat = seat }

    /// Ends what plays, if this window started it.
    func stop(from seat: Seat) async {
        if self.seat == seat { await stop() }
    }

    /// Ends what plays and tells the server where the person stopped, waiting for that. With `next`, the window shows
    /// that starting at once rather than nothing while the server is told.
    func stop(then next: Playable? = nil) async {
        watchers.forEach { $0.cancel() }
        watchers = []
        let wasKept = playback?.isKept == true
        let report = isOpen ? playback.map { send($0, position: position, done: true) } : nil
        player.pause()
        player.replaceCurrentItem(with: nil)
        // A Play that waits for the server (`waiting`) is set as playing only once it answers; ending what plays
        // ends one that waits.
        let starting = waiting == nil ? next : nil
        if next == nil { waiting = nil }
        (playback, playing, failure, isStarting, isOpen, burn, audioChoice) = (nil, starting, nil, starting != nil, false, -1, -1)
        (subtitles, isLoadingSubtitles, cues, line, notice, chapter, listened) = (nil, false, [], "", "", nil, 0)
        (menuOption, menuPicked, subtitlesPicked, transcribed) = (nil, nil, false, nil)
        (upNext, keepsToThis, skippable, artwork, subtitleDelay, skipped) = (nil, false, nil, nil, 0, [])
        (sheets, decoded, frames, isPaused, pictureSize) = ([:], [], nil, true, .zero)
        setSleep(nil)
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        MPNowPlayingInfoCenter.default().playbackState = .stopped
        if wasKept { Downloaded.shared.sweep() }     // Watched downloads, once the player has let go of this one.
        if next == nil { Downloaded.shared.packNext() }     // A download that waited while it played.
        await report?.value
        if report != nil { reported += 1 }
    }

    /// How many times the server has been told where the person stopped: then the screens that
    /// show their place read it again.
    private(set) var reported = 0

    /// The person changed their place without playing: marked something as watched, or took it off Continue Watching.
    func placeChanged() { reported += 1 }

    /// A book's cover from the moment it is asked for, so its window never shows the black of a movie first: the
    /// library's, which the audiobook's own item can lack when the ebook brought the cover.
    var bookCover: String? {
        guard let playing, playback?.isBook ?? (isStarting && playing.kind == .book) else { return nil }
        return playing.picture ?? libraryBook?.picture ?? playback?.picture ?? "library:" + playing.id
    }

    /// The book playing, as the library has it, so its window names it while the stream is asked for.
    var libraryBook: BookLibrary.Book? {
        guard let playing, playing.kind == .book else { return nil }
        return BookShelf.shared.books?.first { $0.audiobook?.item == playing.id }
    }

    /// For a book's own controls: paused as the player says it, so the button changes as soon as it does.
    private(set) var isPaused = true
    var speed: Float { player.defaultRate }

    func togglePlay() {
        player.timeControlStatus == .paused ? player.play() : player.pause()
    }

    func skip(by seconds: Double) {
        seek(to: min(max(position + seconds, 0), max((playback?.duration ?? 0) - 1, 0)))
    }

    /// Kept for the next book by the watcher on the default rate.
    func setSpeed(_ speed: Float) {
        player.defaultRate = speed
        if player.rate > 0 { player.rate = speed }
    }

    /// Seeks, and returns once the player is there.
    func jump(to seconds: Double) async {
        await player.seek(to: CMTime(seconds: seconds, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
        publish()
    }

    func seek(to seconds: Double) {
        player.seek(to: CMTime(seconds: seconds, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero) { _ in
            Task { @MainActor in Player.shared.publish() }
        }
    }

    /// Shows these subtitles, or none. Picture-based ones come burned into a stream of their
    /// own, from where the person is.
    func show(_ subtitles: Playback.Subtitles?) async {
        let was = self.subtitles
        (self.subtitles, cues, line, notice) = (subtitles, [], "", "")
        let wanted = subtitles?.burnIn == true ? subtitles!.index : -1
        if wanted != burn {
            let before = burn
            burn = wanted
            isLoadingSubtitles = true
            let switched = await switchStream(cap: cap)
            guard self.subtitles == subtitles else { return }
            isLoadingSubtitles = false
            if !switched {
                (burn, self.subtitles) = (before, was?.burnIn == true ? was : nil)
                return say("These subtitles didn’t load.")
            }
        }
        guard let subtitles, !subtitles.burnIn else { return }
        isLoadingSubtitles = true
        let text: String? = if let playback, playback.isKept {
            Downloaded.shared.subtitles(of: playback.id, index: subtitles.index)
        } else if let playback {
            try? await Helper.subtitles(id: playback.id, source: playback.source, index: subtitles.index)
        } else { nil }
        guard self.subtitles == subtitles else { return }
        isLoadingSubtitles = false
        if let text {
            cues = Cue.all(text)
            if let time = isReady ? player.currentTime().seconds : nil { tick(time) }
        } else {
            self.subtitles = nil
            say("These subtitles didn’t load.")
        }
    }

    /// The next episode, now.
    func playNext() {
        guard let next = playback?.next else { return }
        Task { await play(.episode(next.id, picture: playing?.picture), from: seat) }
    }

    /// Streams this audio instead, from where the person is, and remembers its language for the show. Subtitles the
    /// person hasn't picked, here or for the show, follow it as Settings has them (`automaticSubtitles`).
    func choose(_ audio: Playback.Audio, remembering: Bool = true) async {
        guard let playback, audio.index != playback.audioIndex else { return }
        if remembering, let show = playback.show, !audio.language.isEmpty { remember(audio: audio.language, for: show) }
        let before = audioChoice
        audioChoice = audio.index
        isLoadingAudio = true
        if !(await switchStream(cap: cap)) {
            audioChoice = before
            say("This audio didn’t load.")
        } else if remembering, !subtitlesPicked, (playback.show.map(remembered)?.subtitles ?? "").isEmpty,
                  let now = self.playback, now.id == playback.id {
            await show(Self.automaticSubtitles(in: now))
            await showInMenu()
        }
        isLoadingAudio = false
    }

    /// Picks these subtitles, as the Subtitles menu does, and remembers their language for the show ("off" for none).
    /// Apple's menu is set to match.
    func pick(_ subtitles: Playback.Subtitles?) async {
        transcribed = nil
        await use(subtitles)
        await showInMenu()
    }

    private func use(_ subtitles: Playback.Subtitles?) async {
        subtitlesPicked = true
        if let show = playback?.show, subtitles?.language != "" { remember(subtitles: subtitles?.language ?? "off", for: show) }
        await show(subtitles)
    }

    /// The audio and subtitles last picked in an episode's show, in the same languages: the audio first, as its
    /// stream starts again, then the subtitles. With no audio picked for the show (or a movie), the language Settings
    /// asks for, where the file has it (Original keeps Jellyfin's pick); with no subtitles picked, as Settings has them
    /// (`automaticSubtitles`). Neither of those is remembered. Subtitles the person picks meanwhile stay.
    private func keep(_ picks: Preferences.Picks, in playback: Playback) async {
        let language = Preferences.shared.values.audioLanguage
        if let wanted = picks.audio ?? (language == "original" ? nil : language),
           !Self.sameLanguage(playback.audio.first(where: { $0.index == playback.audioIndex })?.language ?? "", wanted),
           let match = playback.audio.first(where: { Self.sameLanguage($0.language, wanted) }) {
            await choose(match, remembering: false)
        }
        guard let now = self.playback, now.id == playback.id else { return }
        if !subtitlesPicked {
            // "" is what the app kept for Off before Dec 7, and the automatic choice turned on for some: taken as no choice.
            let wanted = picks.subtitles ?? ""
            let subtitles = wanted.isEmpty ? Self.automaticSubtitles(in: now)
                : wanted == "off" ? nil : Self.best(now.subtitles.filter { Self.sameLanguage($0.language, wanted) })
            if let subtitles { await show(subtitles) }
        }
        await showInMenu()     // Off too: the system may have turned some on by itself.
    }

    /// The subtitles to start with when none were picked, as Settings' Subtitles has them, in its language: Always,
    /// those; Off, none; Automatic, those when the audio is in another language, else only its forced subtitles, which
    /// translate the lines spoken in other languages. Audio with no language is taken to be in the title's original
    /// language, and in Settings' when that isn't known either.
    static func automaticSubtitles(in playback: Playback) -> Playback.Subtitles? {
        let (rule, language) = (Preferences.shared.values.subtitles, Preferences.shared.values.subtitleLanguage)
        guard rule != "off" else { return nil }
        let audio = playback.audio.first { $0.index == playback.audioIndex }?.language ?? ""
        let spoken = audio.isEmpty ? playback.original ?? "" : audio
        let inLanguage = playback.subtitles.filter { sameLanguage($0.language, language) }
        if rule == "automatic", spoken.isEmpty || sameLanguage(spoken, language) { return inLanguage.first { $0.forced == true && !$0.burnIn } }
        return best(inLanguage)
    }

    /// Of subtitles in one language, the ones to show: plain text first, then picture-based, then forced.
    static func best(_ subtitles: [Playback.Subtitles]) -> Playback.Subtitles? {
        subtitles.min { ($0.forced == true ? 2 : 0) + ($0.burnIn ? 1 : 0) < ($1.forced == true ? 2 : 0) + ($1.burnIn ? 1 : 0) }
    }

    /// "eng" and "en" alike, as Jellyfin and the system name languages, and "fre" and "fra", Jellyfin's and the system's
    /// three letters where they differ. As the phone's.
    static func sameLanguage(_ one: String, _ other: String) -> Bool {
        func code(_ tag: String) -> String {
            Locale.Language(identifier: tag).languageCode?.identifier(.alpha3) ?? bibliographic[tag.lowercased()] ?? tag.lowercased()
        }
        return !one.isEmpty && code(one) == code(other)
    }

    private static let bibliographic = ["alb": "sqi", "arm": "hye", "baq": "eus", "bur": "mya", "chi": "zho", "cze": "ces", "dut": "nld",
                                        "fre": "fra", "geo": "kat", "ger": "deu", "gre": "ell", "ice": "isl", "mac": "mkd", "mao": "mri",
                                        "may": "msa", "per": "fas", "rum": "ron", "slo": "slk", "tib": "bod", "wel": "cym"]

    /// The audio language last picked in a show (by Jellyfin's ID), for its downloads: "" for none.
    func rememberedAudio(_ show: String) -> String { remembered(show).audio ?? "" }

    /// Per show, on every device (Preferences): the language of the audio and of the subtitles last picked ("off" for none).
    private func remembered(_ show: String) -> Preferences.Picks { Preferences.shared.values.tracks[show] ?? .init() }

    private func remember(audio: String? = nil, subtitles: String? = nil, for show: String) {
        Preferences.shared.remember(.init(audio: audio, subtitles: subtitles), for: show)
    }

    // MARK: Apple's Subtitles menu

    /// Sets Apple's Subtitles menu to the subtitles the overlay draws, or Off, and keeps the system's own drawing of
    /// them off the picture, so one set shows. Where the menu doesn't offer them, it goes to Off: a stream's menu offers
    /// only what macOS makes from the sound ("Transcribed"), as a download's does until its subtitles are packed. With
    /// burned-in subtitles, Off. Transcribed the person picked where the title has no text of its own stays on, drawn
    /// by the system. Set again on each stream once it is ready, as each is an item with a menu of its own.
    /// As the phone's, for a download.
    private func showInMenu() async {
        guard let playback, let item = player.currentItem,
              let group = try? await item.asset.loadMediaSelectionGroup(for: .legible), item === player.currentItem else { return }
        let option = if let subtitles {
            subtitles.burnIn ? nil : Self.option(for: subtitles, among: playback.subtitles, in: group)
        } else {
            transcribed.flatMap { language in
                group.options.first { $0.hasMediaCharacteristic(.machineGenerated) && Self.sameLanguage(Self.language(of: $0), language) }
            }
        }
        if option != nil { hideSystemSubtitles(subtitles != nil, in: item) }
        menuOption = option
        if item.currentMediaSelection.selectedMediaOption(in: group) != option { item.select(option, in: group) }
    }

    /// Subtitles picked in Apple's menu: the overlay draws the title's own, in the person's caption style and timing,
    /// and the system's drawing of them is kept off the picture. Picking what macOS makes from the sound
    /// ("Transcribed") turns on the title's own in that language where it has them, and a download's menu moves to them
    /// where its file has them; the system draws its own only where the title has none. Off there turns off the app's.
    /// Only the person's picks there count: the system changes the menu by itself too, as when it applies its own
    /// choice once a stream is ready (Transcribed, with captions set to Always On; none, for audio in a language with
    /// no subtitles), and the menu goes back to what it was. The app's own choices come
    /// back here too, and change nothing.
    private func menuChanged(in item: AVPlayerItem) async {
        guard let playback, item === player.currentItem,
              let group = try? await item.asset.loadMediaSelectionGroup(for: .legible), item === player.currentItem else { return }
        let option = item.currentMediaSelection.selectedMediaOption(in: group)
        guard option != menuOption else { return }
        guard let picked = menuPicked, picked.item === item, Date.now.timeIntervalSince(picked.at) < 1 else {
            Helper.subtitleLog.notice("""
                Apple’s menu went to \(option?.displayName ?? "Off", privacy: .public) by itself: back to \
                \(self.menuOption?.displayName ?? "Off", privacy: .public)
                """)
            return item.select(menuOption, in: group)
        }
        menuOption = option
        let own: Playback.Subtitles?
        if let option, option.hasMediaCharacteristic(.machineGenerated) {
            let alike = playback.subtitles.filter { !$0.burnIn && Self.sameLanguage(Self.tag(of: $0), Self.language(of: option)) }
            own = subtitles.flatMap { alike.contains($0) && $0.forced != true ? $0 : nil } ?? Self.best(alike)
        } else {
            // Off, or the forced-only option the system adds for each packed track, which shows only what is marked
            // forced, as Off does: none, unless it is a forced track's own.
            own = option.flatMap { Self.subtitles(for: $0, among: playback.subtitles, in: group) }
        }
        hideSystemSubtitles(own != nil, in: item)
        transcribed = own == nil ? option.flatMap { $0.hasMediaCharacteristic(.machineGenerated) ? Self.language(of: $0) : nil } : nil
        if own != subtitles { await use(own) }
        if own != nil { await showInMenu() }     // From "Transcribed" to the download's own, where the file has them.
    }

    /// What is on the picture, for tests/captions.py: Apple's menu's pick ("off", or its name, and whether macOS makes
    /// it from the sound), whether the system's drawing of it is kept off the picture, the language of the subtitles
    /// the app draws and whether a line of them shows, and the subtitles burned in (-1 for none).
    func captions() async -> String {
        guard let item = player.currentItem, let group = try? await item.asset.loadMediaSelectionGroup(for: .legible) else {
            return "menu=none"
        }
        let option = item.currentMediaSelection.selectedMediaOption(in: group)
        let hidden = item.outputs.contains { ($0 as? AVPlayerItemLegibleOutput)?.suppressesPlayerRendering == true }
        return ["menu=\(option.map { $0.displayName.replacing(" ", with: "_") } ?? "off")",
                "transcribed=\(option?.hasMediaCharacteristic(.machineGenerated) == true)", "hidden=\(hidden)",
                "drawn=\(subtitles.flatMap { $0.burnIn ? nil : $0.language } ?? "off")", "line=\(!line.isEmpty)",
                "burned=\(burn)", "options=\(group.options.map { $0.displayName.replacing(" ", with: "_") }.joined(separator: ","))"]
            .joined(separator: " ")
    }

    /// Keeps the subtitles on in Apple's menu off the picture, or lets the system draw them again.
    private func hideSystemSubtitles(_ hidden: Bool, in item: AVPlayerItem) {
        let hider = item.outputs.first { $0 is AVPlayerItemLegibleOutput && $0.suppressesPlayerRendering }
        if hidden, hider == nil {
            let output = AVPlayerItemLegibleOutput()
            output.suppressesPlayerRendering = true
            item.add(output)
        } else if !hidden, let hider {
            item.remove(hider)
        }
    }

    /// The option in a download's Apple menu for these subtitles. Packed into its file (`Packer`), each is a track of
    /// its own, in the order the download lists them within a language, each plain track followed by a forced-only
    /// option the system adds, and a forced track's option after those. Before they are packed: what macOS makes from
    /// the sound in that language ("Transcribed"), for plain subtitles.
    static func option(for subtitles: Playback.Subtitles, among all: [Playback.Subtitles],
                       in group: AVMediaSelectionGroup) -> AVMediaSelectionOption? {
        // Forced as Packer tells it, by Jellyfin's name.
        func isForced(_ subtitles: Playback.Subtitles) -> Bool { subtitles.title.lowercased().contains("forced") }
        let forced = isForced(subtitles), tag = tag(of: subtitles)
        // In index order, as Downloaded packs them.
        let alike = all.filter { !$0.burnIn && sameLanguage(Self.tag(of: $0), tag) }.sorted { $0.index < $1.index }
        let packed = group.options.filter { !$0.hasMediaCharacteristic(.machineGenerated) && sameLanguage(language(of: $0), tag) }
        let plain = packed.filter { !$0.hasMediaCharacteristic(.containsOnlyForcedSubtitles) }
        let forcedOnly = packed.filter { $0.hasMediaCharacteristic(.containsOnlyForcedSubtitles) }
        let plainAlike = alike.filter { !isForced($0) }, forcedAlike = alike.filter(isForced)
        if plain.count == plainAlike.count, forcedOnly.count == plain.count + forcedAlike.count {
            if forced, let place = forcedAlike.firstIndex(of: subtitles) { return forcedOnly[plain.count + place] }
            if !forced, let place = plainAlike.firstIndex(of: subtitles) { return plain[place] }
        }
        guard !forced else { return nil }
        return group.options.first { $0.hasMediaCharacteristic(.machineGenerated) && sameLanguage(language(of: $0), tag) }
    }

    /// The download's subtitles for a packed option in its Apple menu; nil for one of the system's own.
    static func subtitles(for option: AVMediaSelectionOption, among all: [Playback.Subtitles],
                          in group: AVMediaSelectionGroup) -> Playback.Subtitles? {
        guard !option.hasMediaCharacteristic(.machineGenerated) else { return nil }
        return all.first { !$0.burnIn && Self.option(for: $0, among: all, in: group) == option }
    }

    private static func language(of option: AVMediaSelectionOption) -> String {
        option.extendedLanguageTag ?? option.locale?.identifier ?? ""
    }

    /// The language tag the menu lists these subtitles under: "fr" for Jellyfin's "fre", which Locale doesn't know.
    private static func tag(of subtitles: Playback.Subtitles) -> String {
        Packer.names([Packer.Track(language: subtitles.language, title: subtitles.title, cues: [])])[0].tag
    }

    /// Moves the subtitles half a second later, or earlier; nil puts them back on time.
    func moveSubtitles(later: Bool?) {
        subtitleDelay = later.map { subtitleDelay + ($0 ? 0.5 : -0.5) } ?? 0
        if let time { tick(time) }
    }

    /// Pauses the book after this much listening, or when the chapter playing ends, fading out its last seconds.
    func setSleep(_ sleep: Sleep?) {
        self.sleep = sleep
        player.volume = 1
        if case .minutes(let minutes) = sleep { sleepLeft = Double(minutes) * 60 }
        sleepMinutesLeft = if case .minutes(let minutes) = sleep { minutes } else { nil }
    }

    /// To the end of the intro or recap playing.
    func skip() {
        if let skippable { seek(to: skippable.end) }
    }

    /// Lets this episode end without the next.
    func closeUpNext() {
        (keepsToThis, upNext) = (true, nil)
    }

    /// Picks how much the stream may carry. A fixed amount switches the stream at once; Automatic switches to the best
    /// the link carries, by what the stream on show has fetched.
    func choose(_ quality: Quality) async {
        self.quality = quality
        guard playback?.isBook == false, playback?.isKept == false else { return }
        if quality == .automatic {
            automatic = AutomaticQuality()
            if let item = player.currentItem { measure(item) }
        } else if quality.rawValue != cap {
            await switchStream(cap: quality.rawValue)
        }
    }

    /// A few words over the picture, for four seconds.
    private func say(_ words: String) {
        notice = words
        Task {
            try? await Task.sleep(for: .seconds(4))
            if notice == words { notice = "" }
        }
    }

    // MARK: The stream

    /// The server's play. A helper older than Dec 11 refuses Automatic's -1: that one starts with the original, as before.
    private func ask(_ playable: Playable, fromStart: Bool) async throws -> Playback {
        do {
            return try await Helper.call("play", fields(playable, fromStart: fromStart), timeout: 60)
        } catch Helper.Failure.refused where cap < 0 {
            cap = 0
            return try await Helper.call("play", fields(playable, fromStart: fromStart), timeout: 60)
        }
    }

    /// The Quality menu's Automatic, with what streams: "Automatic · 4K HDR · 12 Mbps".
    var automaticName: String {
        guard quality == .automatic, let stream = playback?.stream, !stream.isEmpty else { return Quality.automatic.name }
        return "\(Quality.automatic.name) · \(stream)"
    }

    private func fields(_ playable: Playable, fromStart: Bool) -> [String: Any] {
        ["what": playable.kind.rawValue, "id": playable.kind == .movie ? Int(playable.id) ?? 0 : playable.id,
         "device": Self.device, "fromStart": fromStart, "maxBitrate": cap, "burn": burn, "audio": audioChoice]
    }

    private func begin(_ playback: Playback, at position: Double) {
        watchers.forEach { $0.cancel() }
        (self.playback, isOpen, startedAt, chapter, menuOption) = (playback, true, position, nil, nil)
        var options: [String: Any] = playback.mime.map { [AVURLAssetOverrideMIMETypeKey: $0] } ?? [:]
        let streams = !playback.isBook && !playback.isKept
        // Jellyfin keeps one encoding per asker, told apart by this name among other things: the server already asked
        // for the piece at the resume point under it, so the encoding it started there is this stream's.
        if streams { options[AVURLAssetHTTPUserAgentKey] = Self.agent }
        let item = AVPlayerItem(asset: AVURLAsset(url: playback.url, options: options))
        // The picture starts once two seconds have come, not the five or more the player waits for on its own; once it
        // plays, the player goes back to filling up as far ahead as it likes (watch).
        if streams { item.preferredForwardBufferDuration = Self.startAfter }
        player.replaceCurrentItem(with: item)
        // Before the stream is ready, so Jellyfin starts encoding here, not at the start and then again here.
        if position > 0 {
            item.seek(to: CMTime(seconds: position, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero,
                      completionHandler: nil)
        }
        player.play()
        watch(item)
        publish()
        if artwork == nil, let picture = playback.picture ?? playing?.picture {
            Task {
                await Pictures.shared.load(picture)
                guard self.playback?.session == playback.session, let image = Pictures.shared[picture] else { return }
                artwork = Self.artwork(image)
                publish()
            }
        }
    }

    private func watch(_ item: AVPlayerItem) {
        let center = NotificationCenter.default
        let stalled = center.notifications(named: AVPlayerItem.playbackStalledNotification, object: item).map { _ in }
        let ended = center.notifications(named: AVPlayerItem.didPlayToEndTimeNotification, object: item).map { _ in }
        let jumped = center.notifications(named: AVPlayerItem.timeJumpedNotification, object: item).map { _ in }
        let control = changes(of: player, \.timeControlStatus)
        let status = changes(of: item, \.status)
        let rates = changes(of: player, \.defaultRate).dropFirst()
        let sizes = changes(of: item, \.presentationSize)
        let selected = center.notifications(named: AVPlayerItem.mediaSelectionDidChangeNotification, object: item).map { _ in }
        watchers = [
            Task { [weak self] in
                for await _ in selected { await self?.menuChanged(in: item) }
            },
            Task { [weak self] in
                for await size in sizes where size != self?.pictureSize { self?.pictureSize = size }
            },
            Task { [weak self] in
                for await status in status { self?.changed(status, of: item) }
            },
            Task { [weak self] in
                for await _ in stalled { self?.measure(item) }
            },
            Task { [weak self] in
                // Every few seconds at first and while the picture waits for more, so a stream the link can't carry is
                // swapped before it stalls or soon after; else twice a minute, so a slow spell doesn't keep the rest of
                // the movie at its quality.
                for reading in 0... {
                    let waits = self?.player.timeControlStatus == .waitingToPlayAtSpecifiedRate
                    try? await Task.sleep(for: .seconds(reading < 10 || waits ? 3 : 30))
                    guard let self, !Task.isCancelled else { return }
                    measure(item)
                }
            },
            Task { [weak self] in
                for await _ in ended { self?.finished() }
            },
            Task { [weak self] in
                var wasPlaying = false
                for await status in control {
                    self?.isPaused = status == .paused
                    if status == .playing, item.preferredForwardBufferDuration > 0 { item.preferredForwardBufferDuration = 0 }
                    // A movie that pauses says where; a book waits for the minute, for Audiobookshelf's sign-in limit.
                    if wasPlaying, status == .paused, self?.playback?.isBook == false { self?.report() }
                    wasPlaying = status == .playing
                    self?.publish()
                }
            },
            Task { [weak self] in
                for await _ in jumped { self?.publish() }
            },
            Task { [weak self] in
                // The speed chosen in the player's own controls.
                for await rate in rates {
                    guard let self else { return }
                    if playback?.isBook == true, rate > 0 { bookSpeed = rate }
                    publish()
                }
            },
            Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: Self.reportEvery)
                    if !Task.isCancelled { self?.report() }
                }
            },
        ]
    }

    private func changed(_ status: AVPlayerItem.Status, of item: AVPlayerItem) {
        guard item === player.currentItem else { return }
        switch status {
        case .readyToPlay:
            measure(item)
            Task { await showInMenu() }
        case .failed:
            // Fixed words: the player's own error names the address, which carries this Mac's sign-in.
            if let playback, isOpen { send(playback, position: position, done: true) }
            (failure, isOpen) = ("It didn’t start playing.", false)
            player.replaceCurrentItem(with: nil)
        default:
            break
        }
    }

    /// Swaps the stream for one that suits the link, with Quality on Automatic (AutomaticQuality): not while paused, as a
    /// new stream starts by playing. Away, the link's speed goes to the server too, every two minutes at most, for the
    /// next start there.
    private func measure(_ item: AVPlayerItem) {
        Task {
            guard quality == .automatic, let link = await AutomaticQuality.Link(of: item), item === player.currentItem,
                  switching == nil, !isPaused, let playback, let bitrate = playback.bitrate,
                  let full = playback.sourceBitrate, full > 0 else { return }
            if playback.network == "away", Date.now.timeIntervalSince(linkTold) > 120 {
                linkTold = .now
                Task { let _: Nothing? = try? await Helper.call("link", ["speed": min(link.speed, 10_000_000_000)]) }
            }
            if let target = automatic.step(link, bitrate: bitrate, full: full, cap: cap) { await switchStream(cap: target, byItself: true) }
        }
    }

    /// The same title from where the person is, in a stream that carries at most this many bits a second, with the
    /// subtitles asked for burned in. The first carries on if this fails.
    /// `byItself`, one paused while the server was getting the new stream stays paused.
    @discardableResult
    private func switchStream(cap: Int, byItself: Bool = false) async -> Bool {
        // One at a time: a remembered audio and the automatic quality can both switch in the first seconds, and the
        // second would otherwise find the first's session gone and fail.
        while let running = switching { _ = await running.value }
        let task = Task { await switchOnce(cap: cap, byItself: byItself) }
        switching = task
        defer { if switching == task { switching = nil } }
        return await task.value
    }

    private func switchOnce(cap: Int, byItself: Bool) async -> Bool {
        guard let old = playback, !old.isKept, let playing else { return false }
        let was = self.cap
        self.cap = cap
        guard let reply: Playback = try? await Helper.call("play", fields(playing, fromStart: false), timeout: 60) else {
            self.cap = was
            return false
        }
        guard self.playing == playing, playback?.session == old.session, isOpen else {
            send(reply, position: reply.position, done: true)
            return false
        }
        let at = position, wasPaused = player.timeControlStatus == .paused
        begin(reply, at: at)     // Subtitles stay: their file is the title's, not the stream's.
        if byItself, wasPaused { player.pause() }
        // Jellyfin stops the first stream's encoding, then hears the second is playing: it keeps one title playing
        // per Mac, so the other order would leave it showing nothing.
        await send(old, position: at, done: true).value
        if let playback, playback.session == reply.session, isOpen { send(reply, position: at, done: false) }
        return true
    }

    private func finished() {
        guard let playback, isOpen else { return }
        let report = send(playback, position: playback.duration > 0 ? playback.duration : position, done: true)
        isOpen = false
        // Once the server has this one as watched, and only if nothing else was opened or closed meanwhile.
        if let next = playback.next, !keepsToThis, playsNext, let ended = playing {
            Task {
                await report.value
                if playing == ended { await play(.episode(next.id, picture: ended.picture), from: seat) }
            }
        }
    }

    // MARK: Pictures over the timeline

    /// Jellyfin's sheets, as they came, by title and number, and the few most recently looked at, decoded.
    @ObservationIgnored private var sheets: [String: Task<CGImage?, Never>] = [:]
    @ObservationIgnored private var decoded: [String] = []
    @ObservationIgnored private var frames: (url: URL, generator: AVAssetImageGenerator)?

    /// Whether there are pictures for the timeline: Jellyfin's, once made, or a download's own.
    var hasThumbnails: Bool { playback.map { !$0.isBook && ($0.isKept || $0.thumbnails != nil) } ?? false }

    /// How long what plays is, as the timeline counts it.
    var length: Double {
        let seconds = player.currentItem?.duration.seconds ?? .nan
        return seconds.isFinite && seconds > 0 ? seconds : playback?.duration ?? 0
    }

    /// The picture at this time in what plays: from Jellyfin's trickplay pictures, or a download's own file. Nil
    /// while it is on its way, or where there is none.
    func thumbnail(at time: Double) async -> CGImage? {
        guard let playback, !playback.isBook else { return nil }
        if playback.isKept {
            if frames?.url != playback.url {
                let generator = AVAssetImageGenerator(asset: AVURLAsset(url: playback.url))
                generator.maximumSize = CGSize(width: 320, height: 320)
                // Near enough to come at once.
                generator.requestedTimeToleranceBefore = CMTime(seconds: 5, preferredTimescale: 600)
                generator.requestedTimeToleranceAfter = CMTime(seconds: 5, preferredTimescale: 600)
                frames = (playback.url, generator)
            }
            guard let generator = frames?.generator else { return nil }
            return await withCheckedContinuation { done in
                generator.generateCGImageAsynchronously(for: CMTime(seconds: time, preferredTimescale: 600)) { image, _, _ in
                    done.resume(returning: image)
                }
            }
        }
        guard let layout = playback.thumbnails else { return nil }
        let number = min(max(Int(time / layout.interval), 0), layout.count - 1), each = layout.columns * layout.rows
        guard let sheet = await sheet(number / each, of: playback, layout) else { return nil }
        let place = number % each
        return sheet.cropping(to: CGRect(x: place % layout.columns * layout.width, y: place / layout.columns * layout.height,
                                         width: layout.width, height: layout.height))
    }

    private func sheet(_ number: Int, of playback: Playback, _ layout: Playback.Thumbnails) async -> CGImage? {
        let key = "\(playback.id) \(playback.source) \(number)"
        let task = sheets[key] ?? Task {
            struct Sheet: Decodable { let image: String }
            let fields: [String: Any] = ["id": playback.id, "source": playback.source, "width": layout.width, "sheet": number]
            guard let reply: Sheet = try? await Helper.call("thumbnails", fields, timeout: 30),
                  let data = Data(base64Encoded: reply.image), let source = CGImageSourceCreateWithData(data as CFData, nil),
                  let image = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
            else { return nil }
            return image
        }
        sheets[key] = task
        let image = await task.value
        if image == nil { sheets[key] = nil }     // Asked again next time.
        // A sheet decoded is about 17 MB: three are kept, the rest come again from the server.
        decoded.removeAll { $0 == key }
        decoded.append(key)
        while decoded.count > 3 { sheets[decoded.removeFirst()] = nil }
        return image
    }

    // MARK: Now Playing

    @ObservationIgnored private var artwork: MPMediaItemArtwork?

    /// What Control Center, the media keys and other devices show: the title, where it is and whether it plays. The
    /// system works out the time in between from the rate.
    fileprivate func publish() {
        guard let playback else { return }
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: playback.title, MPMediaItemPropertyArtist: playback.subtitle,
            MPNowPlayingInfoPropertyMediaType: (playback.isBook ? MPNowPlayingInfoMediaType.audio : .video).rawValue,
            MPMediaItemPropertyPlaybackDuration: playback.duration, MPNowPlayingInfoPropertyElapsedPlaybackTime: position,
            MPNowPlayingInfoPropertyPlaybackRate: Double(player.rate), MPNowPlayingInfoPropertyDefaultPlaybackRate: Double(player.defaultRate)]
        if let artwork { info[MPMediaItemPropertyArtwork] = artwork }
        if let chapter, playback.isBook, !playback.chapters[chapter].title.isEmpty {
            info[MPMediaItemPropertyAlbumTitle] = playback.chapters[chapter].title
        }
        let center = MPNowPlayingInfoCenter.default()
        center.nowPlayingInfo = info
        center.playbackState = player.timeControlStatus == .paused ? .paused : .playing
        let commands = MPRemoteCommandCenter.shared()
        // As Apple's own players: ten seconds in a movie; in a book, as Settings has it (fifteen back and thirty on).
        commands.skipBackwardCommand.preferredIntervals = [NSNumber(value: playback.isBook ? skipBack : 10)]
        commands.skipForwardCommand.preferredIntervals = [NSNumber(value: playback.isBook ? skipForward : 10)]
    }

    /// The media keys, Control Center and headphones' buttons.
    private func listenForRemote() {
        let commands = MPRemoteCommandCenter.shared()
        func on(_ command: MPRemoteCommand, _ action: @escaping @MainActor (Player, MPRemoteCommandEvent) -> Void) {
            command.addTarget { event in
                MainActor.assumeIsolated {
                    guard Player.shared.playback != nil else { return .noActionableNowPlayingItem }
                    action(Player.shared, event)
                    return .success
                }
            }
        }
        on(commands.playCommand) { player, _ in player.player.play() }
        on(commands.pauseCommand) { player, _ in player.player.pause() }
        on(commands.togglePlayPauseCommand) { player, _ in
            player.player.timeControlStatus == .paused ? player.player.play() : player.player.pause()
        }
        on(commands.skipForwardCommand) { player, event in
            player.seek(to: player.position + ((event as? MPSkipIntervalCommandEvent)?.interval ?? 10))
        }
        on(commands.skipBackwardCommand) { player, event in
            player.seek(to: max(0, player.position - ((event as? MPSkipIntervalCommandEvent)?.interval ?? 10)))
        }
        on(commands.changePlaybackPositionCommand) { player, event in
            if let event = event as? MPChangePlaybackPositionCommandEvent { player.seek(to: event.positionTime) }
        }
    }

    nonisolated private static func artwork(_ image: NSImage) -> MPMediaItemArtwork {
        MPMediaItemArtwork(boundsSize: image.size) { _ in image }
    }

    // MARK: Reports

    /// Whether the stream has become ready, so the player's time is where the person is.
    private var isReady: Bool { player.currentItem?.status == .readyToPlay }

    /// Where the person is: the player's time once the stream is ready, else where it was to start.
    private var position: Double {
        let time = player.currentTime().seconds
        return isReady && time.isFinite ? time : startedAt
    }

    private func report() {
        if let playback, isOpen, isReady { send(playback, position: position, done: false) }
    }

    /// A report that fails is followed by the next one, and a final one by Jellyfin's and Audiobookshelf's own
    /// timeouts, so none is retried.
    @discardableResult
    private func send(_ playback: Playback, position: Double, done: Bool) -> Task<Void, Never> {
        if playback.isKept {
            Downloaded.shared.note(min(max(position, 0), 1_000_000), for: playback.id)
            listened = 0
            // Played to the end, as Jellyfin counts it: for Remove Watched and Download Next Episode.
            if done, !playback.isBook, playback.duration > 0, position >= playback.duration * 0.9 { Downloaded.shared.watched(playback.id) }
            return Task { if done { await Downloaded.shared.sendPlaces() } }
        }
        let fields: [String: Any] = [
            "what": playback.what, "id": playback.id, "session": playback.session, "source": playback.source,
            "position": min(max(position, 0), 1_000_000), "listened": min(listened, 100_000),
            "paused": player.timeControlStatus != .playing, "done": done, "device": Self.device]
        listened = 0
        return Task { let _: Nothing? = try? await Helper.call("played", fields, timeout: done ? 10 : 25) }
    }

    private func tick(_ time: Double) {
        let since = lastTick.map { player.rate > 0 ? Date.now.timeIntervalSince($0) : 0 } ?? 0
        let heard = min(since, 1)
        listened += heard
        lastTick = .now
        if case .minutes = sleep {
            sleepLeft -= heard
            player.volume = Float(min(max(sleepLeft / 10, 0), 1))
            if sleepLeft <= 0 {
                player.pause()
                setSleep(nil)
            } else if Int((sleepLeft / 60).rounded(.up)) != sleepMinutesLeft {
                sleepMinutesLeft = Int((sleepLeft / 60).rounded(.up))
            }
        }
        guard time.isFinite else { return }
        // Whether it got here by playing on, and not by a skip or a chapter picked.
        let playedOn = player.rate > 0 && time >= lastTime && time - lastTime <= since * Double(player.rate) + 2
        lastTime = time
        let subtitleTime = time - subtitleDelay
        let line = cues.filter { $0.start <= subtitleTime && subtitleTime < $0.end }.map(\.text).joined(separator: "\n")
        if line != self.line { self.line = line }
        // Up Next shows when the credits start, or near the end where none were found, and plays the next a few
        // seconds later, without waiting for the credits to end. Without Play Next Episode, the card stays to the end
        // with its Play button, and the episode ends.
        if let playback, playback.next != nil, !keepsToThis, isReady {
            let shows = playback.credits?.start ?? playback.duration - Self.countdown
            let plays = min(shows + Self.countdown, playback.duration)
            let upNext = !playsNext ? (time >= shows ? 0 : nil) : time >= shows && time < plays ? (plays - time).rounded(.up) : nil
            if upNext != self.upNext { self.upNext = upNext }
            if playsNext, time >= plays, plays < playback.duration { finished() }
        }
        let skippable = playback?.segments.first { $0.kind != "credits" && $0.start <= time && time < $0.end - 1 }
        if skippable != self.skippable { self.skippable = skippable }
        // Skip Intros and Recaps: once each, so one the person seeks back into plays.
        if let skippable, isReady, Preferences.shared.values.skipIntros, skipped.insert(skippable.start).inserted {
            seek(to: skippable.end)
            say(skippable.kind == "recap" ? "Skipped Recap" : "Skipped Intro")
        }
        let chapter = playback?.chapters.lastIndex { $0.start <= time + 0.5 }
        if chapter != self.chapter {
            // The sleep timer waits for the end of the chapter that is playing, whichever that has become since it was
            // set. The next starts from its beginning when the person comes back.
            if sleep == .chapterEnd, playedOn, let chapter, let playback {
                player.pause()
                seek(to: playback.chapters[chapter].start)
                setSleep(nil)
            }
            self.chapter = chapter
            if playback?.isBook == true { publish() }
        }
    }
}

/// The player window. A movie or an episode fills it; a book shows its cover over the controls.
struct PlayerWindow: View {
    private var player: Player { .shared }
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismissWindow) private var dismissWindow

    /// The book playing, as the library has it, when its ebook can be read along with it.
    private var readsAlong: BookLibrary.Book? {
        guard let playback = player.playback, playback.isBook,
              let book = BookShelf.shared.books?.first(where: { $0.audiobook?.item == playback.id }), book.ebook != nil,
              BookAbouts.shared[book.id]?.readAlong == .ready, Downloaded.shared.canRead(book) else { return nil }
        return book
    }

    var body: some View {
        let playback = player.playback
        Group {
            if let failure = player.failure {
                ContentUnavailableView {
                    Label("Couldn’t Play This", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(failure)
                } actions: {
                    Button("Try Again") { Task { await player.retry() } }
                }
                .frame(minWidth: 480, minHeight: 300)
            } else if let cover = player.bookCover {
                // As short as its controls allow: they set the least height themselves.
                BookPlayer(picture: cover, playback: playback).frame(minWidth: 480)
            } else {
                PlayerSurface()
                    .background(.black)
                    .background { HoldsShape(picture: player.pictureSize) }
                    .frame(minWidth: 480, minHeight: 300)
            }
        }
        // A film's window is dark in light mode too, its bar with it, as Apple's own. A book's follows the Mac's look, which
        // the reader keeps. It is always told which, as a window that was told to be dark stays dark when told nothing.
        .preferredColorScheme(player.bookCover == nil || Reader.shared.macIsDark ? .dark : .light)
        .navigationTitle(playback?.title ?? player.libraryBook?.title ?? "")
        .navigationSubtitle(playback?.subtitle ?? player.libraryBook?.author ?? "")
        .toolbar {
            ForEach(PlayerMenu.menus(for: playback), id: \.self) { menu in
                Menu {
                    PlayerChoices(menu: menu)
                } label: {
                    PlayerMenuLabel(menu: menu)
                }
            }
            if let book = readsAlong, let ebook = book.ebook {
                Button("Read Along", systemImage: "book.pages") {
                    // The reader's now, so this window closing doesn't stop it.
                    player.hand(to: .reader)
                    openWindow(id: "reader")
                    let reading = Reader.Book(ebook: ebook.item, audio: book.audiobook?.item, title: book.title)
                    Task { await Reader.shared.readAlong(reading, from: player.time ?? 0) }
                    dismissWindow(id: "player")
                }
                .help("Read Along: opens the ebook at the sentence being read")
            }
            if let playback, playback.isBook {
                Menu {
                    if let minutes = player.sleepMinutesLeft { Text("\(minutes) min left") }
                    Picker("Sleep Timer", selection: Binding(get: { player.sleep }, set: { player.setSleep($0) })) {
                        Text("Off").tag(Player.Sleep?.none)
                        if !playback.chapters.isEmpty { Text("When Current Chapter Ends").tag(Optional(Player.Sleep.chapterEnd)) }
                        ForEach([5, 10, 15, 30, 45], id: \.self) { Text("\($0) Minutes").tag(Optional(Player.Sleep.minutes($0))) }
                        Text("1 Hour").tag(Optional(Player.Sleep.minutes(60)))
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                } label: {
                    Label("Sleep Timer", systemImage: player.sleep == nil ? "moon.zzz" : "moon.zzz.fill")
                }
            }
        }
        .onAppear { Dock.update() }
        .task(id: playback?.id) {
            if let playback, playback.isBook, let book = BookShelf.shared.books?.first(where: { $0.audiobook?.item == playback.id }) {
                await BookAbouts.shared.load(book.id)
            }
        }
        .onDisappear {
            Task { await player.stop(from: .player) }
            Dock.update()
        }
    }
}

/// What there is to choose while something plays, each in a menu of its own: in the window's toolbar, and in the same corner
/// of the picture in full screen, where the toolbar doesn't come along.
private enum PlayerMenu: String, CaseIterable {
    case chapters = "Chapters", audio = "Audio", subtitles = "Subtitles", quality = "Quality"

    var symbol: String {
        switch self {
        case .chapters: "list.bullet"
        case .audio: "waveform"
        case .subtitles: "captions.bubble"
        case .quality: "dial.medium"
        }
    }

    /// Those with something in them.
    static func menus(for playback: Playback?) -> [PlayerMenu] {
        guard let playback else { return [] }
        return allCases.filter { menu in
            switch menu {
            case .chapters: !playback.chapters.isEmpty
            case .audio: playback.audio.count > 1
            case .subtitles: !playback.subtitles.isEmpty
            case .quality: !playback.isBook && !playback.isKept
            }
        }
    }
}

private struct PlayerMenuLabel: View {
    let menu: PlayerMenu
    private var player: Player { .shared }

    var body: some View {
        if menu == .audio && player.isLoadingAudio || menu == .subtitles && player.isLoadingSubtitles {
            ProgressView().controlSize(.small)
        } else {
            Label(menu.rawValue, systemImage: menu.symbol)
        }
    }
}

/// What is in one of them.
private struct PlayerChoices: View {
    let menu: PlayerMenu
    private var player: Player { .shared }

    var body: some View {
        if let playback = player.playback {
            switch menu {
            case .chapters: chapters(playback)
            case .audio: audio(playback)
            case .subtitles: subtitles(playback)
            case .quality: quality
            }
        }
    }

    private func chapters(_ playback: Playback) -> some View {
        Picker("Chapters", selection: Binding(get: { player.chapter }, set: { index in
            if let index { player.seek(to: playback.chapters[index].start) }
        })) {
            ForEach(Array(playback.chapters.enumerated()), id: \.offset) { index, chapter in
                Text(chapter.title.isEmpty ? "Chapter \(index + 1)" : chapter.title).tag(Optional(index))
            }
        }
        .pickerStyle(.inline)
        .labelsHidden()
    }

    private func audio(_ playback: Playback) -> some View {
        Picker("Audio", selection: Binding(get: { playback.audioIndex }, set: { index in
            if let audio = playback.audio.first(where: { $0.index == index }) { Task { await player.choose(audio) } }
        })) {
            ForEach(playback.audio, id: \.self) { Text($0.title).tag(Optional($0.index)) }
        }
        .pickerStyle(.inline)
        .labelsHidden()
    }

    @ViewBuilder private func subtitles(_ playback: Playback) -> some View {
        Picker("Subtitles", selection: Binding(get: { player.subtitles }, set: { choice in
            Task { await player.pick(choice) }
        })) {
            Text("Off").tag(Playback.Subtitles?.none)
            ForEach(playback.subtitles, id: \.self) { Text($0.title).tag(Optional($0)) }
        }
        .pickerStyle(.inline)
        .labelsHidden()
        if player.subtitles?.burnIn == false {
            Divider()
            // macOS's own caption styles, the ones in System Settings → Accessibility → Captions.
            Picker("Style", selection: Binding(get: { CaptionStyle.shared.active }, set: { CaptionStyle.shared.active = $0 })) {
                ForEach(CaptionStyle.shared.profiles, id: \.id) { Text($0.name).tag($0.id) }
            }
            Menu("Timing") {
                Button("Earlier") { player.moveSubtitles(later: false) }
                Button("Later") { player.moveSubtitles(later: true) }
                Divider()
                Button("On Time") { player.moveSubtitles(later: nil) }.disabled(player.subtitleDelay == 0)
            }
            if player.subtitleDelay != 0 {
                Text("\(abs(player.subtitleDelay).formatted()) s \(player.subtitleDelay > 0 ? "later" : "earlier")")
            }
        }
    }

    private var quality: some View {
        Picker("Quality", selection: Binding(get: { player.quality }, set: { quality in
            Task { await player.choose(quality) }
        })) {
            ForEach(Player.Quality.allCases) { Text($0 == .automatic ? player.automaticName : $0.name).tag($0) }
        }
        .pickerStyle(.inline)
        .labelsHidden()
    }
}

/// Apple's player view, with the subtitle line drawn over the picture and under the controls. Picture in
/// Picture is off: the line can't follow the picture there.
private struct PlayerSurface: NSViewRepresentable {
    func makeCoordinator() -> FullScreen { FullScreen() }

    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.player = Player.shared.player
        view.controlsStyle = .floating
        view.allowsPictureInPicturePlayback = false
        view.updatesNowPlayingInfoCenter = false     // The player says it itself, with the title and poster.
        view.showsFullScreenToggleButton = true
        view.delegate = context.coordinator
        if let overlay = view.contentOverlayView {
            let line = PassThrough(rootView: SubtitleLine())
            // Inside the player's view: over it, SwiftUI's own overlay doesn't show.
            let starting = PassThrough(rootView: Starting())
            starting.sizingOptions = []
            let scrub = ScrubCanvas(rootView: ScrubPicture(scrub: Scrub()))
            scrub.sizingOptions = []     // Or its empty size squeezes the player's own controls.
            // Its own size only, so clicks beside it reach the player. Inside the player's view, it stays in full screen.
            let card = NSHostingView(rootView: UpNextCard())
            card.sizingOptions = .intrinsicContentSize
            let menus = Corner(rootView: FullScreenMenus(screen: context.coordinator))
            menus.sizingOptions = .intrinsicContentSize
            for part in [starting, line, scrub, card, menus] as [NSView] {
                part.translatesAutoresizingMaskIntoConstraints = false
                overlay.addSubview(part)
            }
            NSLayoutConstraint.activate([starting, line, scrub].flatMap { whole in [
                whole.leadingAnchor.constraint(equalTo: overlay.leadingAnchor),
                whole.trailingAnchor.constraint(equalTo: overlay.trailingAnchor),
                whole.topAnchor.constraint(equalTo: overlay.topAnchor),
                whole.bottomAnchor.constraint(equalTo: overlay.bottomAnchor),
            ] } + [
                card.trailingAnchor.constraint(equalTo: overlay.trailingAnchor, constant: -28),
                card.bottomAnchor.constraint(equalTo: overlay.bottomAnchor, constant: -96),
                menus.trailingAnchor.constraint(equalTo: overlay.trailingAnchor, constant: -28),
                // Clear of the menu bar and the title bar, which come down over the picture with the pointer at the top.
                menus.topAnchor.constraint(equalTo: overlay.topAnchor, constant: 76),
            ])
        }
        return view
    }

    func updateNSView(_ view: AVPlayerView, context: Context) {}

    static func dismantleNSView(_ view: AVPlayerView, coordinator: FullScreen) { coordinator.leave() }

    /// Lets clicks and hovering reach the player's controls.
    private final class PassThrough<Content: View>: NSHostingView<Content> {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }

    /// Takes clicks only while its menus show.
    private final class Corner: NSHostingView<FullScreenMenus> {
        override func hitTest(_ point: NSPoint) -> NSView? { rootView.screen.showsMenus ? super.hitTest(point) : nil }
    }

    /// A spinner while a title starts, as the Apple TV app shows, where the black would otherwise say nothing.
    private struct Starting: View {
        var body: some View {
            if Player.shared.isStarting {
                ProgressView().controlSize(.large).environment(\.colorScheme, .dark)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }
}

/// Holds the player's window to the picture's own shape, so no black shows beside it: once the picture's size is known,
/// and each time the window has been resized. Under the title bar, that isn't a ratio of the window's own, so while it is
/// dragged it keeps the one it had, which is near enough, and settles on the right one when it is let go.
private struct HoldsShape: NSViewRepresentable {
    /// Zero until it is known.
    let picture: CGSize

    func makeNSView(context: Context) -> Holder { Holder() }

    func updateNSView(_ view: Holder, context: Context) {
        // Another stream of the same title comes in another size, and the next episode usually in the same shape: neither
        // moves a window the person has put somewhere.
        let ratio = picture.height > 0 ? picture.width / picture.height : 0
        guard ratio > 0, abs(ratio - view.ratio) > 0.01 else { return }
        view.ratio = ratio
        Task { view.fit() }     // Not while SwiftUI lays the window out.
    }

    final class Holder: NSView {
        var ratio = 0.0
        private var resized: (any NSObjectProtocol)?

        override func viewWillMove(toWindow new: NSWindow?) {
            super.viewWillMove(toWindow: new)
            if let resized { NotificationCenter.default.removeObserver(resized) }
            window?.contentResizeIncrements = NSSize(width: 1, height: 1)     // No ratio, for a book.
            resized = new.map { window in
                NotificationCenter.default.addObserver(forName: NSWindow.didEndLiveResizeNotification, object: window, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.fit() }
                }
            }
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            Task { fit() }
        }

        /// As wide as it is, with its top left corner where it is, unless the screen or the least size keeps it from that.
        func fit() {
            guard ratio > 0, let window, let screen = window.screen, bounds.height > 0, !window.styleMask.contains(.fullScreen) else { return }
            let bar = window.frame.height - bounds.height
            let room = screen.visibleFrame
            let least = CGSize(width: max(window.minSize.width, window.contentMinSize.width),
                               height: max(window.minSize.height, window.contentMinSize.height))
            let height = min(max(window.frame.width / ratio + bar, least.height), room.height)
            let size = CGSize(width: min(max(((height - bar) * ratio).rounded(), least.width), room.width), height: height.rounded())
            var frame = CGRect(x: window.frame.minX, y: window.frame.maxY - size.height, width: size.width, height: size.height)
            frame.origin.x = max(min(frame.minX, room.maxX - frame.width), room.minX)
            frame.origin.y = max(frame.minY, room.minY)
            if abs(frame.width - window.frame.width) > 1 || abs(frame.height - window.frame.height) > 1 {
                window.setFrame(frame, display: true, animate: window.isVisible && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
            }
            window.contentAspectRatio = window.contentRect(forFrameRect: window.frame).size
        }
    }
}

/// The player's own full screen, by the button in Apple's controls. It leaves the window behind, and with it the menus in
/// the title bar, so they come over the picture there, as Apple's controls do: while the pointer moves, and three seconds
/// more.
@Observable private final class FullScreen: NSObject, AVPlayerViewDelegate {
    private(set) var showsMenus = false
    @ObservationIgnored private var moved = Date.distantPast
    @ObservationIgnored private var monitor: Any?

    func playerViewDidEnterFullScreen(_ playerView: AVPlayerView) {
        playerView.contentOverlayView?.window?.acceptsMouseMovedEvents = true
        if monitor == nil {
            // Not a press: it would show the menus just before it lands, on one nobody could see.
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged]) { [weak self] event in
                self?.show()
                return event
            }
        }
        show()
        settle(playerView)
    }

    func playerViewWillExitFullScreen(_ playerView: AVPlayerView) { leave() }

    func playerViewDidExitFullScreen(_ playerView: AVPlayerView) { settle(playerView) }

    /// The button pressed to go in or out of full screen moves away from under the pointer as the picture grows or
    /// shrinks, and AVKit never hears that the pointer left its controls, so they would stay until it passed over them
    /// again: each place the pointer isn't over is told it left, as AppKit would have.
    private func settle(_ playerView: AVPlayerView) {
        guard let window = playerView.contentOverlayView?.window, let content = window.contentView else { return }
        let pointer = window.mouseLocationOutsideOfEventStream
        func all(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(all) }
        for view in all(content) {
            for area in view.trackingAreas where area.options.contains(.mouseEnteredAndExited)
                && !view.convert(area.options.contains(.inVisibleRect) ? view.bounds : area.rect, to: nil).contains(pointer) {
                // Which place it left, as AVKit reads it from the event.
                NSEvent.enterExitEvent(with: .mouseExited, location: pointer, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                       windowNumber: window.windowNumber, context: nil, eventNumber: 0,
                                       trackingNumber: Int(bitPattern: Unmanaged.passUnretained(area).toOpaque()), userData: nil)
                    .map { (area.owner as? NSResponder)?.mouseExited(with: $0) }
            }
        }
    }

    /// The window can close while its picture fills the screen, as when the last episode ends.
    func leave() {
        monitor.map(NSEvent.removeMonitor)
        (monitor, showsMenus) = (nil, false)
    }

    private func show() {
        moved = .now
        guard !showsMenus else { return }
        showsMenus = true
        Task {
            while monitor != nil, moved.timeIntervalSinceNow > -3 {
                try? await Task.sleep(for: .milliseconds(200))
                // No pointer moves are heard while a menu is open, and none come from someone using VoiceOver.
                if Notifier.shared.store?.menuIsOpen == true || NSWorkspace.shared.isVoiceOverEnabled { moved = .now }
            }
            showsMenus = false
        }
    }
}

/// The title bar's menus over the picture, in the corner they have there.
private struct FullScreenMenus: View {
    let screen: FullScreen

    var body: some View {
        HStack(spacing: 10) {
            ForEach(PlayerMenu.menus(for: Player.shared.playback), id: \.self) { menu in
                Menu {
                    PlayerChoices(menu: menu)
                } label: {
                    PlayerMenuLabel(menu: menu)
                }
                .menuStyle(.button)
                .buttonStyle(GlassButton(round: true))
                .menuIndicator(.hidden)
                .background(.black.opacity(0.35), in: .circle)
                .fixedSize()
                .help(screen.showsMenus ? menu.rawValue : "")     // One on show would stay after the buttons went.
            }
        }
        .labelStyle(.iconOnly)
        .environment(\.colorScheme, .dark)
        .opacity(screen.showsMenus ? 1 : 0)
        .animation(.easeOut(duration: 0.2), value: screen.showsMenus)
        .accessibilityHidden(!screen.showsMenus)
    }
}

/// The next episode and how soon it plays, over the end of this one; Skip Intro over its intro.
private struct UpNextCard: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var player: Player { .shared }

    var body: some View {
        ZStack {
            if let seconds = player.upNext, let next = player.playback?.next {
                upNext(next, in: seconds).transition(arrival)
            } else if let segment = player.skippable {
                skip(segment).transition(arrival)
            }
        }
        .environment(\.colorScheme, .dark)
        .animation(Motion.appear, value: player.upNext == nil)
        .animation(Motion.appear, value: player.skippable == nil)
    }

    /// It rises in and goes at once: the view this is in shrinks as it goes, and would carry it away.
    private var arrival: AnyTransition { .asymmetric(insertion: .rising(reduceMotion), removal: .identity) }

    private func upNext(_ next: Playback.Next, in seconds: Double) -> some View {
        HStack(spacing: 14) {
            Button(action: player.playNext) {
                ZStack {
                    Circle().stroke(.white.opacity(0.25), lineWidth: 3)
                    Circle().trim(from: 0, to: seconds / Player.countdown).stroke(.white, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                        .animation(.linear(duration: 0.25), value: seconds)
                    Image(systemName: "play.fill").font(.title3)
                }
                .frame(width: 44, height: 44)
                .contentShape(.circle)
            }
            .buttonStyle(.plain)
            .help("Play Now")
            VStack(alignment: .leading, spacing: 2) {
                Text("Up Next").font(.caption.weight(.semibold)).foregroundStyle(.white.opacity(0.7))
                Text(next.title).font(.headline).lineLimit(1)
                Text(next.subtitle).font(.callout).foregroundStyle(.white.opacity(0.7)).monospacedDigit()
            }
            .frame(maxWidth: 220, alignment: .leading)
            Button("Close", systemImage: "xmark", action: player.closeUpNext)
                .labelStyle(.iconOnly)
                .buttonStyle(.plain)
                .foregroundStyle(.white.opacity(0.7))
        }
        .foregroundStyle(.white)
        .padding(14)
        .background(.black.opacity(0.35), in: .rect(cornerRadius: 18))
        .glassEffect(.regular, in: .rect(cornerRadius: 18))
    }

    private func skip(_ segment: Playback.Segment) -> some View {
        Button(segment.kind == "recap" ? "Skip Recap" : "Skip Intro", action: player.skip)
            .font(.headline)
            .foregroundStyle(.white)
            .padding(.horizontal, 20)
            .padding(.vertical, 10)
            .background(.black.opacity(0.35), in: .capsule)
            .contentShape(.capsule)
            .buttonStyle(.plain)
            .glassEffect(.regular.interactive(), in: .capsule)
    }
}

private struct SubtitleLine: View {
    private var player: Player { .shared }

    var body: some View {
        GeometryReader { space in
            let text = player.notice.isEmpty ? player.line : player.notice
            let whole = CGRect(origin: .zero, size: space.size)
            let picture = player.pictureSize.width > 0 ? AVMakeRect(aspectRatio: player.pictureSize, insideRect: whole) : whole
            let style = CaptionStyle.shared.look
            // As Apple's player sizes them: from the picture's height, in whole points, then the style's own size.
            let size = max((picture.height * 0.031).rounded(), 9) * style.scale
            VStack {
                Spacer(minLength: 0)
                if !text.isEmpty {
                    Caption(text: text, style: style, size: size)
                        .padding(.horizontal, size * 0.3)
                        .padding(.top, size * 0.06)
                        .padding(.bottom, size * 0.07)
                        .background(Color(nsColor: style.window), in: .rect(cornerRadius: style.corner * picture.height / 1080))
                        .frame(maxWidth: picture.width * 0.86)
                }
            }
            .padding(.bottom, whole.maxY - picture.maxY + picture.height * 0.05)
            .frame(width: space.size.width, height: space.size.height)
        }
    }
}

/// The words of one subtitle in a caption style: its font, colours and edge, each line on its own band. AppKit draws them
/// without font smoothing, as Apple's player does: SwiftUI always smooths text, which makes it a weight heavier.
private struct Caption: NSViewRepresentable {
    let text: String
    let style: CaptionStyle.Look
    let size: Double

    func makeNSView(context: Context) -> Words { Words() }

    func updateNSView(_ view: Words, context: Context) {
        (view.words, view.style, view.size) = (words, style, size)
        view.needsDisplay = true
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: Words, context: Context) -> CGSize? {
        let fits = words.boundingRect(with: CGSize(width: proposal.width ?? .greatestFiniteMagnitude, height: .greatestFiniteMagnitude),
                                      options: .usesLineFragmentOrigin)
        return CGSize(width: fits.width.rounded(.up), height: fits.height.rounded(.up))
    }

    private var words: NSAttributedString {
        let lines = NSMutableParagraphStyle()
        lines.alignment = .center
        lines.lineSpacing = size * 0.25
        return NSAttributedString(string: text, attributes: [.font: style.font(size: size), .foregroundColor: style.text,
                                                             .backgroundColor: style.background, .paragraphStyle: lines])
    }

    final class Words: NSView {
        var words = NSAttributedString()
        var style: CaptionStyle.Look?
        var size = 0.0

        override var isFlipped: Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override init(frame: NSRect) {
            super.init(frame: frame)
            clipsToBounds = false     // The outline and shadows reach past the words.
        }

        required init?(coder: NSCoder) { fatalError() }

        override func draw(_ dirtyRect: NSRect) {
            guard let style, let context = NSGraphicsContext.current?.cgContext else { return }
            context.setShouldSmoothFonts(false)
            let edge = size * 0.06
            // Shadows are offset in unflipped space: a negative height is down.
            switch style.edge {
            case .uniform:
                // An outline: the words again in black around them, softened.
                let outline = NSMutableAttributedString(attributedString: words)
                let all = NSRange(location: 0, length: outline.length)
                outline.addAttribute(.foregroundColor, value: NSColor.black.withAlphaComponent(style.text.alphaComponent), range: all)
                outline.removeAttribute(.backgroundColor, range: all)
                context.saveGState()
                context.setShadow(offset: .zero, blur: edge, color: .black)
                context.beginTransparencyLayer(auxiliaryInfo: nil)
                for step in 0..<12 {
                    let angle = Double(step) * .pi / 6
                    outline.draw(with: bounds.offsetBy(dx: cos(angle) * edge * 1.5, dy: sin(angle) * edge * 1.5), options: .usesLineFragmentOrigin)
                }
                context.endTransparencyLayer()
                context.restoreGState()
            case .dropShadow:
                context.setShadow(offset: CGSize(width: edge, height: -edge), blur: edge * 2, color: NSColor.black.withAlphaComponent(0.8).cgColor)
            case .raised:
                context.setShadow(offset: CGSize(width: edge / 2, height: -edge / 2), blur: 0, color: NSColor.black.withAlphaComponent(0.9).cgColor)
            case .depressed:
                context.setShadow(offset: CGSize(width: edge / 2, height: -edge / 2), blur: 0, color: NSColor.white.withAlphaComponent(0.6).cgColor)
            default:
                break
            }
            words.draw(with: bounds, options: .usesLineFragmentOrigin)
        }
    }
}

/// macOS's caption style, which the subtitle line follows: chosen here, in the Subtitles menu, or in System Settings.
@Observable
final class CaptionStyle {
    struct Look {
        let scale: Double
        /// The words; the band behind each line of them; the box behind the whole subtitle, with its corners' radius
        /// for a 1080-point picture.
        let text, background, window: NSColor
        let corner: Double
        let edge: MACaptionAppearanceTextEdgeStyle
        let font: CTFontDescriptor

        func font(size: Double) -> NSFont { CTFontCreateWithFontDescriptor(font, size, nil) as NSFont }
    }

    static let shared = CaptionStyle()
    private(set) var look = CaptionStyle.read()
    let profiles: [(id: String, name: String)] = (MACaptionAppearanceCopyProfileIDs() as? [String] ?? []).map {
        ($0, MACaptionAppearanceCopyProfileName($0 as CFString) as String)
    }
    var active: String {
        get { _ = look; return MACaptionAppearanceCopyActiveProfileID() as String }
        set { MACaptionAppearanceSetActiveProfileID(newValue as CFString); look = Self.read() }
    }

    private init() {
        NotificationCenter.default.addObserver(forName: kMACaptionAppearanceSettingsChangedNotification as Notification.Name,
                                               object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { CaptionStyle.shared.look = CaptionStyle.read() }
        }
    }

    private static func read() -> Look {
        func color(_ copy: Unmanaged<CGColor>, _ opacity: CGFloat) -> NSColor {
            (NSColor(cgColor: copy.takeRetainedValue()) ?? .white).withAlphaComponent(opacity)
        }
        return Look(scale: MACaptionAppearanceGetRelativeCharacterSize(.user, nil),
                    text: color(MACaptionAppearanceCopyForegroundColor(.user, nil), MACaptionAppearanceGetForegroundOpacity(.user, nil)),
                    background: color(MACaptionAppearanceCopyBackgroundColor(.user, nil), MACaptionAppearanceGetBackgroundOpacity(.user, nil)),
                    window: color(MACaptionAppearanceCopyWindowColor(.user, nil), MACaptionAppearanceGetWindowOpacity(.user, nil)),
                    corner: MACaptionAppearanceGetWindowRoundedCornerRadius(.user, nil),
                    edge: MACaptionAppearanceGetTextEdgeStyle(.user, nil),
                    font: MACaptionAppearanceCopyFontDescriptorForStyle(.user, nil, .default).takeRetainedValue())
    }
}

/// AirPlay, for a book: a movie's is in the player's own controls.
struct AirPlayButton: NSViewRepresentable {
    func makeNSView(context: Context) -> AVRoutePickerView {
        let view = AVRoutePickerView()
        view.player = Player.shared.player
        view.isRoutePickerButtonBordered = false
        return view
    }

    func updateNSView(_ view: AVRoutePickerView, context: Context) {}
}

/// Every value a property takes, from now, each kept until it is read. (A publisher's `values` passes on only the
/// first: the player never heard its stream become ready, pause or fail.)
nonisolated func changes<Object: NSObject, Value: Sendable>(of object: Object, _ key: KeyPath<Object, Value> & Sendable) -> AsyncStream<Value> {
    AsyncStream { continuation in
        let observation = object.observe(key, options: [.initial, .new]) { object, _ in
            continuation.yield(object[keyPath: key])
        }
        continuation.onTermination = { _ in observation.invalidate() }
    }
}
