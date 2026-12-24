import AVFoundation
import MediaPlayer
import SwiftUI

/// Plays a movie, an episode or an audiobook streamed from the server, and tells the server where the person is, as the
/// Mac's Player does. A movie or an episode plays in Apple's own player (VideoController), whose subtitle menu lists
/// the text subtitles Jellyfin names; a book plays behind Now Playing. One downloaded to
/// this phone plays from its file.
@Observable final class Player {
    static let shared = Player()

    /// How much a stream may carry, in bits a second: Automatic measures the link, Original is the file as it is.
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

    enum Sleep: Hashable {
        case minutes(Int), chapterEnd
    }

    /// How long Up Next counts down before the next episode plays.
    static let countdown = 15.0
    /// Seconds of picture fetched before it starts.
    private static let startAfter = 2.0

    let player = AVPlayer()
    private(set) var playback: Playback?
    /// What was asked for, from the moment it was: its cover shows while it starts.
    private(set) var playing: Playable?
    private(set) var failure: String?
    /// Why a Play didn't start (`play`), for the app to say over the screen it was pressed on.
    var unstarted: String?
    /// A Play pressed where the player isn't on show, while the server is asked to start it: its button shows a
    /// spinner and presses on it do nothing, and the other Play buttons are disabled (`waitsToPlay`).
    private(set) var waiting: Playable?

    /// A show's Play, which looks up the episode once pressed, asks with no ID and its show's picture (`Playable.show`).
    func isWaiting(for playable: Playable?) -> Bool {
        guard let waiting, let playable, waiting.kind == playable.kind else { return false }
        return waiting.id == playable.id || playable.id.isEmpty && playable.picture != nil && waiting.picture == playable.picture
    }
    /// Another Play waits: this one is disabled.
    func isBusy(besides playable: Playable?) -> Bool { waiting != nil && !isWaiting(for: playable) }
    var isShowingBook = false
    private(set) var isPaused = true
    /// The chapter playing, as an index into the playback's chapters.
    private(set) var chapter: Int?
    /// Seconds until the next episode plays, while its card is on show.
    private(set) var upNext: Double?
    /// The intro or recap playing, which Skip Intro or Skip Recap jumps past.
    private(set) var skippable: Playback.Segment?
    /// A new stream on its way, for other audio, burned-in subtitles or another quality.
    private(set) var isSwitching = false
    /// A few words over the picture, for four seconds.
    private(set) var notice = ""
    /// The picture-based subtitles burned into the stream, or -1.
    private(set) var burn = -1
    /// A download's text subtitles, drawn over the picture until they are packed into its file, and the line now.
    private(set) var drawn: Playback.Subtitles?
    private(set) var line = ""
    /// The sleep timer chosen for a book, and whole minutes of listening left on it.
    private(set) var sleep: Sleep?
    private(set) var sleepMinutesLeft: Int?
    /// Kept between launches, on this phone: one for Wi-Fi and one for cellular data (Settings' Playback), taken from
    /// the network in use as each title starts.
    private(set) var quality = Quality.automatic

    /// The audiobook playing, or starting.
    var book: Playable? { playing?.kind == .book ? playing : nil }

    /// Whether the server still has the session open, so it is told once that it stopped.
    @ObservationIgnored private var isOpen = false
    @ObservationIgnored private var startedAt = 0.0
    @ObservationIgnored private var listened = 0.0
    @ObservationIgnored private var lastTick: Date?
    /// Where it was then.
    @ObservationIgnored private var lastTime = 0.0
    @ObservationIgnored private var watchers: [Task<Void, Never>] = []
    @ObservationIgnored private var switching: Task<Bool, Never>?
    /// Automatic's rule for this title, which knows when it last changed the stream.
    @ObservationIgnored private var automatic = AutomaticQuality()
    /// What the stream was asked for: its most bits a second (0 for the original), and its audio (-1 for Jellyfin's pick).
    @ObservationIgnored private var cap = 0
    @ObservationIgnored private var audioChoice = -1
    /// Up Next was closed, so the episode ends without playing the next.
    @ObservationIgnored private var keepsToThis = false
    /// The show's remembered subtitles, or the automatic ones, were applied, so a change after that is the person's.
    @ObservationIgnored private var subtitlesApplied = false
    /// The option they turned on in Apple's menu (nil for none), whose change notice comes after: it isn't remembered.
    @ObservationIgnored private var applied: AVMediaSelectionOption?
    /// The subtitles the person picked in this title, by language ("off" for none) and name: every new stream shows them
    /// again, and Automatic may start one at any time.
    @ObservationIgnored private var picked: (language: String, name: String)?
    /// The language of the subtitles a download's Apple menu has on, so turning them off there turns off what it turned on.
    @ObservationIgnored private var menuLanguage = ""
    /// The intros and recaps skipped by themselves this time it plays, by where they start: one
    /// the person seeks back into plays.
    @ObservationIgnored private var skipped: Set<Double> = []
    @ObservationIgnored private var sleepLeft = 0.0
    @ObservationIgnored private var artwork: MPMediaItemArtwork?
    @ObservationIgnored private var cues: [Cue] = []

    /// A book's speed, kept between books, as Apple's Books keeps it, on every device (Settings' Books). A movie starts
    /// at 1×. Only the speeds the menus offer are kept: AirPlay's or CarPlay's others play without.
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
    /// When the server was last told the link's speed (`link`), which it keeps for this network away.
    @ObservationIgnored private var linkTold = Date.distantPast
    /// This phone's speed to the server, from the last stream. Kept between launches.
    @ObservationIgnored private var linkSpeed: Double {
        get { UserDefaults.standard.double(forKey: "linkSpeed") }
        set { UserDefaults.standard.set(newValue, forKey: "linkSpeed") }
    }

    private var device: String { Helper.deviceName }
    /// Where this phone keeps the quality for the network in use. Low Data Mode counts as cellular.
    private var qualityKey: String { Downloaded.shared.onWiFi ? "streamQuality" : "streamQualityCellular" }
    /// Up Next counts down and plays the next episode by itself (Settings' Play Next Episode); else it waits for Play.
    var playsNext: Bool { Preferences.shared.values.playNextEpisode }
    var speed: Float { player.defaultRate }

    private init() {
        // The app picks the subtitles for every title (applySubtitles), and Apple's menu still picks the person's. Left
        // to the system, captions set to Always On turn on its own over the app's: what it makes from the sound
        // ("Transcribed"), or a stream's default text, as each new stream starts, which a change notice
        // can't tell from the person's pick.
        player.appliesMediaSelectionCriteriaAutomatically = false
        player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 4), queue: .main) { [weak self] time in
            MainActor.assumeIsolated { self?.tick(time.seconds) }
        }
        listenForRemote()
    }

    // MARK: Playing

    /// Ends what plays, then starts this: a book behind Now Playing (or under the reader's text), anything else in
    /// Apple's player. From where the person left it, or from `position`, as a book's chapter does.
    /// The player shows once the server answers, and meanwhile the Play pressed waits (`waiting`); a refusal goes to
    /// `unstarted`, for the screen Play was pressed on, rather than a player opened just to say so.
    func play(_ playable: Playable, fromStart: Bool, at position: Double? = nil, inReader: Bool = false) async {
        let wasShown = inReader || (playable.kind == .book ? isShowingBook : VideoController.isOnScreen)
        // Pressed where the player isn't on show, nothing of it is set as playing until the server answers: no mini
        // player or cover anywhere, and nothing to take back on a refusal. A start in the player replaces one that waits.
        if !wasShown {
            if isWaiting(for: playable) { return }
            waiting = playable
        } else {
            waiting = nil
        }
        await end(then: playable)
        let isCurrent = { wasShown ? self.playing == playable : self.waiting == playable }
        if inReader { isShowingBook = false }
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: playable.kind == .book ? .spokenAudio : .moviePlayback)
        try? AVAudioSession.sharedInstance().setActive(true)
        quality = Quality(rawValue: UserDefaults.standard.object(forKey: qualityKey) as? Int ?? -1) ?? .automatic
        // Automatic leaves the start to the server (-1): the original at home, 12 Mbps away, less on a network it knows
        // is slower. From there it follows what the stream fetches.
        cap = quality == .automatic ? -1 : quality.rawValue
        (automatic, linkTold) = (AutomaticQuality(), .distantPast)
        do {
            let reply: Playback = if let kept = Downloaded.shared.title(for: playable) {
                await Downloaded.shared.playback(of: kept, fromStart: fromStart)
            } else {
                try await ask(playable, fromStart: fromStart)
            }
            if cap < 0 { cap = reply.cap ?? 0 }
            // Closed or replaced while it started: that session ends at once.
            if isCurrent() {
                if !wasShown {
                    playing = playable
                    if playable.kind == .book { isShowingBook = true } else { VideoController.present() }
                }
                player.defaultRate = reply.isBook ? bookSpeed : 1
                begin(reply, at: Preview.number("at").map(Double.init) ?? position ?? reply.position)
                Task { await keepAudio(in: reply) }
            } else {
                send(reply, position: reply.position, done: true)
            }
        } catch where !(error is CancellationError) {
            if isCurrent() {
                if wasShown { failure = error.localizedDescription } else { unstarted = error.localizedDescription }
            }
        } catch {}
        if waiting == playable { waiting = nil }
    }

    /// `inReader` for Try Again in the reader: the book starts under its text again, not in Now Playing.
    func retry(inReader: Bool = false) async {
        if let playing { await play(playing, fromStart: false, inReader: inReader) }
    }

    /// Ends what plays, as closing the player does.
    func stop() {
        Task { await end() }
    }

    /// Ends what plays and tells the server where the person stopped, waiting for that.
    private func end(then next: Playable? = nil) async {
        watchers.forEach { $0.cancel() }
        watchers = []
        let report = isOpen ? playback.map { send($0, position: position, done: true) } : nil
        let kind = playing?.kind
        let wasKept = playback?.isKept == true
        player.pause()
        player.replaceCurrentItem(with: nil)
        // A Play that waits for the server (`waiting`) is set as playing only once it answers; ending what plays
        // ends one that waits.
        if next == nil { waiting = nil }
        (playback, playing, failure, isOpen, burn, audioChoice) = (nil, waiting == nil ? next : nil, nil, false, -1, -1)
        (chapter, upNext, keepsToThis, skippable, notice, listened, artwork, isPaused) = (nil, nil, false, nil, "", 0, nil, true)
        (drawn, cues, line, menuLanguage, skipped, picked) = (nil, [], "", "", [], nil)
        if next?.kind != .book { isShowingBook = false }
        setSleep(nil)
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        MPNowPlayingInfoCenter.default().playbackState = .stopped
        if wasKept, next == nil { Downloaded.shared.packNext() }     // One that waited while it played.
        if wasKept { Downloaded.shared.sweep() }     // Watched downloads, once the player has let go of this one.
        await report?.value
        if report != nil, let kind { await Store.shared.reread(after: kind) }
    }

    func togglePlay() {
        player.timeControlStatus == .paused ? player.play() : player.pause()
    }

    func skip(by seconds: Double) {
        seek(to: min(max(position + seconds, 0), max((playback?.duration ?? 0) - 1, 0)))
    }

    func seek(to seconds: Double) {
        player.seek(to: CMTime(seconds: seconds, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero) { _ in
            Task { @MainActor in Player.shared.publish() }
        }
    }

    /// Kept for the next book by the watcher on the default rate.
    func setSpeed(_ speed: Float) {
        player.defaultRate = speed
        if player.rate > 0 { player.rate = speed }
    }

    /// To the end of the intro or recap playing.
    func skip() {
        if let skippable { seek(to: skippable.end) }
    }

    /// The next episode, now.
    func playNext() {
        guard let next = playback?.next else { return }
        Task { await play(.episode(next.id, picture: playing?.picture), fromStart: false) }
    }

    /// Lets this episode end without the next.
    func closeUpNext() {
        (keepsToThis, upNext) = (true, nil)
    }

    /// Pauses the book after this much listening, or when the chapter playing ends, fading out its last seconds.
    func setSleep(_ sleep: Sleep?) {
        self.sleep = sleep
        player.volume = 1
        if case .minutes(let minutes) = sleep { sleepLeft = Double(minutes) * 60 }
        sleepMinutesLeft = if case .minutes(let minutes) = sleep { minutes } else { nil }
    }

    /// Streams this audio instead, from where the person is, and remembers its language for the show.
    func choose(_ audio: Playback.Audio, remembering: Bool = true) async {
        guard let playback, audio.index != playback.audioIndex else { return }
        if remembering, let show = playback.show, !audio.language.isEmpty { remember(audio: audio.language, for: show) }
        let before = audioChoice
        audioChoice = audio.index
        if !(await switchStream(cap: cap)) {
            audioChoice = before
            say("This audio didn’t load.")
        }
    }

    /// Burns these picture-based subtitles into a new stream from where the person is, or takes them out (nil). Picked
    /// in the menu, they are remembered for the show; turned on by themselves, not.
    func burnIn(_ subtitles: Playback.Subtitles?, remembering: Bool = true) async {
        let wanted = subtitles?.index ?? -1
        guard wanted != burn else { return }
        if remembering, let show = playback?.show { remember(subtitles: subtitles?.language ?? "off", for: show) }
        let before = (burn, picked)
        burn = wanted
        if remembering { picked = (subtitles?.language ?? "off", "") }
        if !(await switchStream(cap: cap)) {
            (burn, picked) = before
            say("These subtitles didn’t load.")
        }
    }

    /// Picks how much the stream may carry, and switches to such a stream at once.
    func choose(_ quality: Quality) async {
        self.quality = quality
        UserDefaults.standard.set(quality.rawValue, forKey: qualityKey)
        automatic = AutomaticQuality()
        // Automatic asks the server again where to start (-1), and follows the link from there.
        let cap = quality == .automatic ? -1 : quality.rawValue
        guard playback?.isBook == false, playback?.isKept == false, cap != self.cap else { return }
        await switchStream(cap: cap)
    }

    /// The server's play. A helper older than Dec 11 refuses Automatic's -1: that one starts by this phone's last
    /// measured speed, as before.
    private func ask(_ playable: Playable, fromStart: Bool) async throws -> Playback {
        do {
            return try await Helper.call("play", fields(playable, fromStart: fromStart), timeout: 60)
        } catch Helper.Failure.refused where cap < 0 {
            cap = AutomaticQuality.cap(linkSpeed)
            return try await Helper.call("play", fields(playable, fromStart: fromStart), timeout: 60)
        }
    }

    /// The Quality menu's Automatic, with what streams: "Automatic · 4K HDR · 12 Mbps".
    var automaticName: String {
        guard quality == .automatic, let stream = playback?.stream, !stream.isEmpty else { return Quality.automatic.name }
        return "\(Quality.automatic.name) · \(stream)"
    }

    private func say(_ words: String) {
        notice = words
        Task {
            try? await Task.sleep(for: .seconds(4))
            if notice == words { notice = "" }
        }
    }

    // MARK: Remembered audio and subtitles

    /// Per show, on every device (Preferences): the language of the audio and of the subtitles last picked ("off" for none).
    private func remembered(_ show: String) -> Preferences.Picks { Preferences.shared.values.tracks[show] ?? .init() }

    /// The audio language last picked in a show, for its downloads.
    func rememberedAudio(_ show: String) -> String { remembered(show).audio ?? "" }

    private func remember(audio: String? = nil, subtitles: String? = nil, for show: String) {
        Preferences.shared.remember(.init(audio: audio, subtitles: subtitles), for: show)
    }

    /// The audio last picked in an episode's show, else the language Settings asks for: where the file has it in
    /// another language than the one streaming, its stream starts again in that one. Original keeps Jellyfin's pick.
    private func keepAudio(in playback: Playback) async {
        let language = Preferences.shared.values.audioLanguage
        if let wanted = playback.show.flatMap({ remembered($0).audio }) ?? (language == "original" ? nil : language),
           !Self.sameLanguage(playback.audio.first(where: { $0.index == playback.audioIndex })?.language ?? "", wanted),
           let match = playback.audio.first(where: { Self.sameLanguage($0.language, wanted) }) {
            await choose(match, remembering: false)
        }
    }

    /// Once the stream is ready: the subtitles picked in this title or remembered for the show, else as Settings'
    /// Subtitles has them: Always, in its language; Off, none; Automatic, in its language when the audio is in another,
    /// else only its forced subtitles, which translate the lines spoken in other languages. Jellyfin marks the one it was given as the default, which
    /// the player would otherwise turn on. In a stream with subtitles burned in, none. None of these is remembered.
    private func applySubtitles(to item: AVPlayerItem) async {
        defer { subtitlesApplied = true }
        guard let playback else { return }
        // "" is what the app kept for Off before Dec 7, and the automatic choice turned on for some: taken as no choice.
        let remembered = Preview.word("subtitles") ?? picked?.language ?? playback.show.flatMap { remembered($0).subtitles } ?? ""
        let (rule, language) = (Preferences.shared.values.subtitles, Preferences.shared.values.subtitleLanguage)
        let audio = playback.audio.first { $0.index == playback.audioIndex }?.language ?? ""
        let spoken = audio.isEmpty ? playback.original ?? "" : audio     // Audio with no language: the original's.
        let foreign = !spoken.isEmpty && !Self.sameLanguage(spoken, language)
        let wanted = remembered == "off" || remembered.isEmpty && rule == "off" ? nil : remembered.isEmpty ? language : remembered
        let forced = remembered.isEmpty && rule == "automatic" && !foreign
        // A packed download's subtitles are in its file and not listed: its record says which it has.
        let listed = playback.isKept && playback.subtitles.isEmpty
            ? playing.flatMap { Downloaded.shared.title(for: $0)?.kept.subtitles } ?? [] : playback.subtitles
        let own = wanted.flatMap { wanted in
            Self.best(listed.filter { Self.sameLanguage($0.language, wanted) && (!forced || $0.forced == true && !$0.burnIn) })
        }
        if playback.isKept, !playback.subtitles.isEmpty {     // A download whose subtitles aren't packed into its file yet.
            draw(own)
            return await showInMenu(own, in: item)
        }
        guard let group = try? await item.asset.loadMediaSelectionGroup(for: .legible) else { return }
        guard burn < 0 else {     // Burned into the picture: nothing over them, the stream's text and the system's neither.
            applied = nil
            return item.select(nil, in: group)
        }
        let same = picked.flatMap { picked in group.options.first { $0.displayName == picked.name } }
        let option = same ?? (forced && own == nil ? nil : wanted.flatMap { Self.option(in: group, language: $0, forced: forced) })
        applied = option
        if let option {
            item.select(option, in: group)
        } else if let own, own.burnIn {
            item.select(nil, in: group)
            await burnIn(own, remembering: false)
        } else {
            item.select(nil, in: group)
        }
    }

    /// Of subtitles in one language, the ones to show: plain text first, then picture-based, then forced. As the Mac's.
    private static func best(_ subtitles: [Playback.Subtitles]) -> Playback.Subtitles? {
        subtitles.min { ($0.forced == true ? 2 : 0) + ($0.burnIn ? 1 : 0) < ($1.forced == true ? 2 : 0) + ($1.burnIn ? 1 : 0) }
    }

    /// The subtitles in Apple's menu in this language, not made from the sound: plain ones first, or only forced ones.
    /// Of forced ones, the last: in a packed download each plain track also brings a forced-only option of its own, which
    /// shows nothing, listed before the forced track's. (A stream lists each subtitle once.)
    private static func option(in group: AVMediaSelectionGroup, language: String, forced: Bool) -> AVMediaSelectionOption? {
        let options = group.options.filter { sameLanguage(Self.language(of: $0), language) && !$0.hasMediaCharacteristic(.machineGenerated) }
        let forcedOnly = { (option: AVMediaSelectionOption) in option.hasMediaCharacteristic(.containsOnlyForcedSubtitles) }
        return forced ? options.last(where: forcedOnly) : options.first { !forcedOnly($0) } ?? options.first
    }

    /// Draws these downloaded subtitles over the picture, or none, and remembers the choice for the show.
    func draw(_ subtitles: Playback.Subtitles?) {
        guard let playback, playback.isKept else { return }
        if subtitlesApplied, let show = playback.show { remember(subtitles: subtitles?.language ?? "off", for: show) }
        let text = subtitles.flatMap { Downloaded.shared.subtitles(of: playback.id, index: $0.index) }
        (drawn, cues, line) = (text == nil ? nil : subtitles, text.map(Cue.all) ?? [], "")
        if subtitles != nil, text == nil { say("These subtitles didn’t load.") }
        if isReady { showLine(at: player.currentTime().seconds) }
    }

    /// A download's subtitles picked in the player's own menu: drawn, and Apple's menu set to match.
    func pick(_ subtitles: Playback.Subtitles?) {
        draw(subtitles)
        guard let item = player.currentItem, playback?.isKept == true else { return }
        Task { await showInMenu(subtitles, in: item) }
    }

    /// Sets a download's Apple menu to match the subtitles drawn: on in their language where the menu offers it, else
    /// off. A download's file has no subtitles of its own, so what the menu offers is what iOS makes from the sound
    /// ("Transcribed"), which is kept off the picture while the download's own are drawn.
    private func showInMenu(_ subtitles: Playback.Subtitles?, in item: AVPlayerItem) async {
        guard let group = try? await item.asset.loadMediaSelectionGroup(for: .legible), item === player.currentItem else { return }
        let option = subtitles.flatMap { subtitles in group.options.first { Self.sameLanguage(Self.language(of: $0), subtitles.language) } }
        if option != nil { hideSystemSubtitles(true, in: item) }
        if item.currentMediaSelection.selectedMediaOption(in: group) != option { item.select(option, in: group) }
    }

    /// Subtitles picked in a download's Apple menu. The download's own in that language are drawn in place of the ones
    /// iOS makes from the sound, which mark every line with a symbol; iOS draws its own only where the download has
    /// none in that language. Off there turns off the subtitles it turned on.
    private func menuChanged(to option: AVMediaSelectionOption?, in item: AVPlayerItem, for playback: Playback) {
        guard let option else {
            if let drawn, Self.sameLanguage(drawn.language, menuLanguage) { draw(nil) }
            menuLanguage = ""
            return
        }
        let language = Self.language(of: option)
        let own = drawn.flatMap { Self.sameLanguage($0.language, language) ? $0 : nil }
            ?? playback.subtitles.first { !$0.burnIn && Self.sameLanguage($0.language, language) }
        hideSystemSubtitles(own != nil, in: item)
        menuLanguage = language
        if own != drawn { draw(own) }
    }

    /// Keeps the subtitles picked in Apple's menu off the picture, or lets the system draw them again.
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

    private static func language(of option: AVMediaSelectionOption) -> String {
        option.extendedLanguageTag ?? option.locale?.identifier ?? ""
    }

    private func showLine(at time: Double) {
        let line = cues.filter { $0.start <= time && time < $0.end }.map(\.text).joined(separator: "\n")
        if line != self.line { self.line = line }
    }

    /// The subtitles picked in the system's menu, remembered for this title and for the show; not the ones the app turned
    /// on itself. A download's are drawn by `menuChanged`.
    private func subtitlesChanged(in item: AVPlayerItem) async {
        guard item === player.currentItem, let group = try? await item.asset.loadMediaSelectionGroup(for: .legible),
              item === player.currentItem, let playback else { return }
        let option = item.currentMediaSelection.selectedMediaOption(in: group)
        if playback.isKept, !playback.subtitles.isEmpty { return menuChanged(to: option, in: item, for: playback) }
        guard subtitlesApplied, option != applied else { return }
        applied = option
        let language = option.map { Self.language(of: $0) } ?? "off"
        picked = (language, option?.displayName ?? "")
        if let show = playback.show { remember(subtitles: language, for: show) }
    }

    /// "eng" and "en" alike, as Jellyfin and the system name languages, and "fre" and "fra", Jellyfin's and the system's
    /// three letters where they differ.
    private static func sameLanguage(_ one: String, _ other: String) -> Bool {
        func code(_ tag: String) -> String {
            Locale.Language(identifier: tag).languageCode?.identifier(.alpha3) ?? bibliographic[tag.lowercased()] ?? tag.lowercased()
        }
        return !one.isEmpty && code(one) == code(other)
    }

    private static let bibliographic = ["alb": "sqi", "arm": "hye", "baq": "eus", "bur": "mya", "chi": "zho", "cze": "ces", "dut": "nld",
                                        "fre": "fra", "geo": "kat", "ger": "deu", "gre": "ell", "ice": "isl", "mac": "mkd", "mao": "mri",
                                        "may": "msa", "per": "fas", "rum": "ron", "slo": "slk", "tib": "bod", "wel": "cym"]

    // MARK: The stream

    private func fields(_ playable: Playable, fromStart: Bool) -> [String: Any] {
        ["what": playable.kind.rawValue, "id": playable.kind == .movie ? Int(playable.id) ?? 0 : playable.id,
         "device": device, "fromStart": fromStart, "maxBitrate": cap, "burn": burn, "audio": audioChoice]
    }

    private func begin(_ playback: Playback, at position: Double) {
        watchers.forEach { $0.cancel() }
        (self.playback, isOpen, startedAt, chapter, subtitlesApplied, applied) = (playback, true, position, nil, false, nil)
        let options: [String: Any] = playback.mime.map { [AVURLAssetOverrideMIMETypeKey: $0] } ?? [:]
        let streams = !playback.isBook && !playback.isKept
        // The player asks under its own name, not the Mac's "Prism": it picks among Jellyfin's streams by the screen
        // (an iPad's isn't HDR), and Jellyfin keeps one encoding per asker and title, whichever stream it is, so a stream
        // the server started under the player's name could be handed to another of them (measured Dec 11).
        let item = AVPlayerItem(asset: AVURLAsset(url: playback.master ?? playback.url, options: options))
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
        if artwork == nil, let picture = playing?.picture ?? playback.picture {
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
        let selected = center.notifications(named: AVPlayerItem.mediaSelectionDidChangeNotification, object: item).map { _ in }
        let control = changes(of: player, \.timeControlStatus)
        let status = changes(of: item, \.status)
        let rates = changes(of: player, \.defaultRate).dropFirst()
        watchers = [
            Task { [weak self] in
                for await status in status {
                    guard let self, item === player.currentItem else { return }
                    if status == .readyToPlay {
                        measure(item)
                        if !subtitlesApplied { await applySubtitles(to: item) }
                    } else if status == .failed {
                        // Fixed words: the player's own error names the address, which carries the server's sign-in.
                        if let playback, isOpen { send(playback, position: position, done: true) }
                        (failure, isOpen) = ("It didn’t start playing.", false)
                        player.replaceCurrentItem(with: nil)
                    }
                }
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
                for await _ in selected { await self?.subtitlesChanged(in: item) }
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
                for await rate in rates {
                    guard let self else { return }
                    if playback?.isBook == true, rate > 0 { bookSpeed = rate }
                    publish()
                }
            },
            Task { [weak self] in
                // Audiobookshelf's sign-in limit allows a report this often, and not much more.
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(60))
                    if !Task.isCancelled { self?.report() }
                }
            },
        ]
    }

    /// Swaps the stream for one that suits the link, with Quality on Automatic (AutomaticQuality): not while paused, as a
    /// new stream starts by playing. Away, the link's speed goes to the server too, every two minutes at most, for the
    /// next start there.
    private func measure(_ item: AVPlayerItem) {
        Task {
            guard quality == .automatic, let link = await AutomaticQuality.Link(of: item), item === player.currentItem,
                  switching == nil, !isPaused, let playback, let bitrate = playback.bitrate,
                  let full = playback.sourceBitrate, full > 0 else { return }
            linkSpeed = link.speed
            if playback.network == "away", Date.now.timeIntervalSince(linkTold) > 120 {
                linkTold = .now
                Task { let _: Nothing? = try? await Helper.call("link", ["speed": min(link.speed, 10_000_000_000)]) }
            }
            if let target = automatic.step(link, bitrate: bitrate, full: full, cap: cap) { await switchStream(cap: target, byItself: true) }
        }
    }

    /// The same title from where the person is, in a stream that carries at most this many bits a second, with the
    /// audio and burned-in subtitles asked for. The first carries on if this fails.
    /// `byItself`, one paused while the server was getting the new stream stays paused.
    @discardableResult
    private func switchStream(cap: Int, byItself: Bool = false) async -> Bool {
        // One at a time: a remembered audio and the automatic quality can both switch in the first seconds.
        while let running = switching { _ = await running.value }
        let task = Task { await switchOnce(cap: cap, byItself: byItself) }
        switching = task
        isSwitching = true
        defer {
            if switching == task { switching = nil }
            isSwitching = switching != nil
        }
        return await task.value
    }

    private func switchOnce(cap: Int, byItself: Bool) async -> Bool {
        guard let old = playback, !old.isBook, !old.isKept, let playing else { return false }
        let was = self.cap
        self.cap = cap
        guard let reply: Playback = try? await ask(playing, fromStart: false) else {
            self.cap = was
            return false
        }
        if self.cap < 0 { self.cap = reply.cap ?? 0 }
        guard self.playing == playing, playback?.session == old.session, isOpen else {
            send(reply, position: reply.position, done: true)
            return false
        }
        let at = position, wasPaused = player.timeControlStatus == .paused
        begin(reply, at: at)
        if byItself, wasPaused { player.pause() }
        // Jellyfin stops the first stream's encoding, then hears the second is playing: it keeps one title playing
        // per device, so the other order would leave it showing nothing.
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
                if playing == ended { await play(.episode(next.id, picture: ended.picture), fromStart: false) }
            }
        }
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
        guard time.isFinite, let playback, isReady else { return }
        // Whether it got here by playing on, and not by a skip or a chapter picked.
        let playedOn = player.rate > 0 && time >= lastTime && time - lastTime <= since * Double(player.rate) + 2
        lastTime = time
        if !cues.isEmpty { showLine(at: time) }
        // Up Next shows when the credits start, or near the end where none were found, and plays the next a few
        // seconds later, without waiting for the credits to end.
        // Without Play Next Episode, the card stays to the end with its Play button, and the episode ends.
        if playback.next != nil, !keepsToThis {
            let shows = playback.credits?.start ?? playback.duration - Self.countdown
            let plays = min(shows + Self.countdown, playback.duration)
            let upNext = !playsNext ? (time >= shows ? 0 : nil) : time >= shows && time < plays ? (plays - time).rounded(.up) : nil
            if upNext != self.upNext { self.upNext = upNext }
            if playsNext, time >= plays, plays < playback.duration { finished() }
        }
        let skippable = playback.segments.first { $0.kind != "credits" && $0.start <= time && time < $0.end - 1 }
        if skippable != self.skippable { self.skippable = skippable }
        // Skip Intros and Recaps: once each, so one the person seeks back into plays.
        if let skippable, Preferences.shared.values.skipIntros, skipped.insert(skippable.start).inserted {
            seek(to: skippable.end)
            say(skippable.kind == "recap" ? "Skipped Recap" : "Skipped Intro")
        }
        let chapter = playback.chapters.lastIndex { $0.start <= time + 0.5 }
        if chapter != self.chapter {
            // The sleep timer waits for the end of the chapter that is playing, whichever that has become since it was
            // set. The next starts from its beginning when the person comes back.
            if sleep == .chapterEnd, playedOn, let chapter {
                player.pause()
                seek(to: playback.chapters[chapter].start)
                setSleep(nil)
            }
            self.chapter = chapter
            publish()
        }
    }

    // MARK: Now Playing

    /// What the Lock Screen, Control Center and AirPlay show: the title, where it is and whether it plays. The system
    /// works out the time in between from the rate.
    private func publish() {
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
        // As Apple's own players: ten seconds in a movie; in a book, as Settings' Books has it (15 back, 30 on at first).
        commands.skipBackwardCommand.preferredIntervals = [NSNumber(value: playback.isBook ? skipBack : 10)]
        commands.skipForwardCommand.preferredIntervals = [NSNumber(value: playback.isBook ? skipForward : 10)]
    }

    /// The Lock Screen, Control Center and headphones' buttons.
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
        on(commands.togglePlayPauseCommand) { player, _ in player.togglePlay() }
        on(commands.skipForwardCommand) { player, event in
            player.skip(by: (event as? MPSkipIntervalCommandEvent)?.interval ?? 10)
        }
        on(commands.skipBackwardCommand) { player, event in
            player.skip(by: -((event as? MPSkipIntervalCommandEvent)?.interval ?? 10))
        }
        on(commands.changePlaybackPositionCommand) { player, event in
            if let event = event as? MPChangePlaybackPositionCommandEvent { player.seek(to: event.positionTime) }
        }
    }

    nonisolated private static func artwork(_ image: UIImage) -> MPMediaItemArtwork {
        MPMediaItemArtwork(boundsSize: image.size) { _ in image }
    }

    // MARK: Reports

    private var isReady: Bool { player.currentItem?.status == .readyToPlay }

    /// Where the person is: the player's time once the stream is ready, else where it was to start.
    var position: Double {
        let time = player.currentTime().seconds
        return isReady && time.isFinite ? time : startedAt
    }

    /// How long what plays is.
    var length: Double {
        let seconds = player.currentItem?.duration.seconds ?? .nan
        return seconds.isFinite && seconds > 0 ? seconds : playback?.duration ?? 0
    }

    private func report() {
        if let playback, isOpen, isReady { send(playback, position: position, done: false) }
    }

    /// The app is going to the background, where a paused player is soon suspended: the server
    /// hears where the person is now.
    func wentToBackground() {
        guard isOpen, isReady, let playback else { return }
        let task = UIApplication.shared.beginBackgroundTask(withName: "Report the place")
        let report = send(playback, position: position, done: false)
        Task {
            await report.value
            UIApplication.shared.endBackgroundTask(task)
        }
    }

    /// A report that fails is followed by the next one, and a final one by Jellyfin's and Audiobookshelf's own
    /// timeouts, so none is retried.
    @discardableResult
    private func send(_ playback: Playback, position: Double, done: Bool) -> Task<Void, Never> {
        if playback.isKept {
            listened = 0
            Downloaded.shared.note(min(max(position, 0), 1_000_000), for: playback.id)
            // Played to the end, as Jellyfin counts it: for Remove Watched and Download Next Episode.
            if done, !playback.isBook, playback.duration > 0, position >= playback.duration * 0.9 { Downloaded.shared.watched(playback.id) }
            return Task { if done { await Downloaded.shared.sendPlaces() } }
        }
        let fields: [String: Any] = [
            "what": playback.what, "id": playback.id, "session": playback.session, "source": playback.source,
            "position": min(max(position, 0), 1_000_000), "listened": min(listened, 100_000),
            "paused": player.timeControlStatus != .playing, "done": done, "device": device]
        listened = 0
        return Task { let _: Nothing? = try? await Helper.call("played", fields, timeout: done ? 10 : 25) }
    }
}

/// Every value a property takes, from now, each kept until it is read. (A publisher's `values` lost ready to play,
/// which comes a moment after unknown on a fast link, so the remembered subtitles never came on.)
nonisolated func changes<Object: NSObject, Value: Sendable>(of object: Object, _ key: KeyPath<Object, Value> & Sendable) -> AsyncStream<Value> {
    AsyncStream { continuation in
        let observation = object.observe(key, options: [.initial, .new]) { object, _ in
            continuation.yield(object[keyPath: key])
        }
        continuation.onTermination = { _ in observation.invalidate() }
    }
}
