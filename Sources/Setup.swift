import SwiftUI

/// Setting up a server on this Mac, as SPEC's contract with setup.sh and setup.py has it: the app writes the answers
/// and starts setup as a LaunchAgent ("Set It Up for Me"), or the person runs README's line in Terminal; both write the
/// same progress file, which this follows. tests/setup-screens.py names a folder of made-up events with
/// MEDIA_MANAGER_SETUP_STATE, and then nothing is ever started, stopped or copied: no job, no launchctl, no
/// ~/media-server.
@Observable final class Setup {
    static let shared = Setup()

    /// One line of the progress file.
    nonisolated struct Event: Decodable {
        struct Todo: Decodable, Hashable {
            let id: String
            var url: String?
            var new: Bool?
        }

        let t: Double
        let step, state: String
        var detail, error, mode, link, listed, pane, name, parts: String?
        var progress, left: Double?
        var pid, app: Int32?
        var todo: [Todo]?

        var isOver: Bool { ["done", "skipped"].contains(state) }
    }

    /// How a run ended, or why it isn't going any more.
    enum Ending { case ready, failed, stopped, interrupted }

    private static let environment = ProcessInfo.processInfo.environment
    static let isReplay = environment["MEDIA_MANAGER_SETUP_STATE"] != nil
    static let state = environment["MEDIA_MANAGER_SETUP_STATE"].map { URL(filePath: $0) }
        ?? URL.homeDirectory.appending(path: "media-server/state")
    private static let source = URL.homeDirectory.appending(path: "media-server/source")
    static let log = isReplay ? state.appending(path: "setup.log")
        : URL.homeDirectory.appending(path: "Library/Logs/media-server/setup.log")
    private static let progressFile = state.appending(path: "setup-progress.jsonl")
    private static let answersFile = state.appending(path: "setup-answers.json")
    private static let vpnCopy = state.appending(path: "setup-vpn.conf")
    private static let agent = state.appending(path: "setup-agent.plist")
    /// The root step's status and what it said, for setup.sh, which waits for it.
    private static let rootReply = state.appending(path: "setup-root-reply")
    private static let label = "local.media-manager.setup"
    private static var job: String { "gui/\(getuid())/\(label)" }

    /// Show Me the Commands: this app's own setup.sh, which uses the server/ beside it, so both ways install the same
    /// server. README's line, from the public repository, is for a Mac without the app.
    static var command: String {
        "sh " + quoted(Bundle.main.resourceURL?.appending(path: "setup/setup.sh").path ?? "setup.sh")
    }
    /// Homebrew's own line, which setup.sh asks for in Terminal when Homebrew is missing.
    static let homebrewCommand =
        #"/bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)""#

    private(set) var events: [Event] = []
    /// The answers file as the app wrote it: media, name and vpn.
    private(set) var answers: [String: String] = [:]
    /// Its answer for TVs, iPhones and iPads on this home network, which connect through the front door's door there,
    /// without Tailscale.
    private(set) var tvs = false
    /// Its answer for what the server is for, in setup's words and order: movies, shows and books. None from a Prism
    /// from before it asked, and setup keeps the kinds given before.
    private(set) var kinds: [String]?
    /// The kinds of media setup offers, in its order, as its answers name them.
    static let allKinds = ["movies", "shows", "books"]
    /// The services each kind needs, as setup.py's NEEDED has them. Any other, such as Prowlarr, every server has.
    static let needs = ["movies": ["jellyfin", "radarr", "seerr", "bazarr"], "shows": ["jellyfin", "sonarr", "seerr", "bazarr"],
                        "books": ["audiobookshelf", "shelfmark"]]

    /// Each kind of media setup offers, as its answers name it and as the apps show it, in setup's order.
    static let kindNames = [("movies", "Movies"), ("shows", "TV Shows"), ("books", "Books")]

    /// Whether setup installs this service for these kinds of media.
    static func isNeeded(_ service: String, by kinds: [String]) -> Bool {
        !needs.values.joined().contains(service) || kinds.contains { needs[$0]?.contains(service) == true }
    }

    /// "Jellyfin, Radarr, Seerr and Bazarr": the programs Prism installs for these kinds, beside Prowlarr and the
    /// downloads, which every server has.
    static func programs(for kinds: [String]) -> String {
        listed(["Jellyfin", "Radarr", "Sonarr", "Seerr", "Bazarr", "Audiobookshelf", "Shelfmark"]
            .filter { isNeeded($0.lowercased(), by: kinds) })
    }

    /// "Movies, TV Shows and Books": these kinds by their names, in setup's order.
    static func named(_ kinds: [String]) -> String {
        listed(kindNames.filter { kinds.contains($0.0) }.map(\.1))
    }

    /// "movies and TV shows": these kinds as a sentence says them, as setup.py's MEDIA_KINDS does.
    static func inWords(_ kinds: [String]) -> String {
        listed(kindNames.filter { kinds.contains($0.0) }.map { $0.0 == "shows" ? "TV shows" : $0.0 })
    }

    /// Words as a sentence lists them: "a, b and c".
    static func listed(_ words: [String]) -> String {
        words.count < 2 ? words.joined() : words.dropLast().joined(separator: ", ") + " and " + words.last!
    }
    /// The job is loaded, or the run's process is alive and is setup.
    private(set) var isAlive = false
    /// Stored, not worked out from the events, so the app's scenes are drawn again only when it changes.
    private(set) var isGoing = false
    private(set) var isStopping = false
    /// Started from this window, before setup's first event.
    private(set) var isStarting = false
    /// Stopped from here, and setup ended without saying so.
    private var stoppedHere = false
    private(set) var hasChecked = false
    private(set) var hasHomebrew = true
    /// The end of setup.log, while Show Details is open.
    private(set) var logTail = ""
    var showsDetails = Preview.word("details") != nil
    var isWindowOpen = false { didSet { if isWindowOpen { follow() } } }

    @ObservationIgnored private var following: Task<Void, Never>?
    @ObservationIgnored private var attaching: Task<Void, Never>?
    @ObservationIgnored private var read: (Date, Int)?
    @ObservationIgnored private var foundServer = false
    /// Where setup.log was when this app started a run, so Show Details shows only that run's lines.
    @ObservationIgnored private var logStart: UInt64 = 0
    /// The password event this app has run the root step for.
    @ObservationIgnored private var rootAsked: Double?

    // MARK: What the events say

    private var runs: [Event] { events.filter { $0.step == "run" } }
    var mode: String? { runs.lazy.compactMap(\.mode).first ?? (isStarting ? "app" : nil) }
    var started: Date? { runs.first.map { Date(timeIntervalSince1970: $0.t) } }
    private var end: Event? { runs.last { ["done", "failed", "stopped"].contains($0.state) } }
    /// setup.py's own, once it has started; setup.sh's before.
    private var pid: Int32? { runs.last { $0.state == "running" && $0.pid != nil }?.pid }

    /// The last event for each step.
    func latest(_ step: String) -> Event? { events.last { $0.step == step } }
    /// The last event that isn't a run's.
    var current: Event? { events.last { $0.step != "run" } }
    var ready: Event? { events.last { $0.step == "ready" && $0.state == "done" } }
    var progress: Double? { events.last { $0.progress != nil }?.progress }
    var left: Double? { events.last { $0.progress != nil }?.left }
    var name: String? { ready?.name ?? answers["name"] }

    var ending: Ending? {
        if ready != nil { return .ready }
        if let end { return end.state == "failed" ? .failed : end.state == "stopped" ? .stopped : .ready }
        if stoppedHere { return .stopped }
        if hasChecked && !isAlive && !isStarting && !runs.isEmpty { return .interrupted }
        return nil
    }

    /// What setup said when it failed or stopped, with what to do.
    var sentence: String? {
        switch ending {
        case .failed: end?.error ?? events.last { $0.state == "failed" }?.error ?? end?.detail
        case .stopped: end?.error ?? end.flatMap { $0.detail?.isEmpty == false ? $0.detail : nil }
            ?? "Setup stopped. Run it again to carry on where it left off."
        case .interrupted: mode == "terminal" ? "Setup stopped before it finished. Run the command again to carry on."
            : "Setup stopped when this Mac restarted."
        default: nil
        }
    }

    /// Off until setup.py has started: before, the password step's processes are root's.
    var canStop: Bool { isGoing && !isStopping && mode == "app" && runs.contains { $0.mode == nil && $0.pid != nil } }

    /// A run going on, or one that stopped, failed or was cut off on a Mac with no server yet: the window opens for it
    /// at launch, once, and from the Dock, and Connect and the menu bar say so. On a Mac that's a server already (a run
    /// again for the VPN, say), or connects to another, a run that didn't finish waits in the setup window.
    var isUnfinished: Bool {
        isGoing || [.stopped, .failed, .interrupted].contains(ending)
            && !Connection.shared.isLocal && Connection.shared.pairing == nil && !Helper.hasSSH
    }

    /// Opens the setup window, for the Dock: kept by the views that can.
    @ObservationIgnored var show: (() -> Void)?

    // MARK: Following the progress file

    /// At launch: a run with no end comes back while its job or process is there.
    func attach() async {
        if attaching == nil {
            attaching = Task {
                readFiles()
                await checkAlive()
                update()
                follow()
            }
        }
        await attaching?.value
    }

    /// Reads the files once a second while the window is open or a run goes on. A stat each time, and a read only when
    /// the file changed: setup.sh replaces it at each run, which a watched descriptor would lose.
    private func follow() {
        guard following == nil else { return }
        following = Task {
            var tick = 0
            while true {
                readFiles()
                if tick % 5 == 0 { await checkAlive() }
                update()
                tick += 1
                guard isWindowOpen || isGoing || isStarting || isStopping else { break }
                try? await Task.sleep(for: .seconds(1))
            }
            following = nil
        }
    }

    private func readFiles() {
        hasHomebrew = Self.isReplay ? Preview.word("brew") != "missing"
            : FileManager.default.isExecutableFile(atPath: "/opt/homebrew/bin/brew")
        let facts = try? FileManager.default.attributesOfItem(atPath: Self.progressFile.path)
        let stamp = facts.map { ($0[.modificationDate] as? Date ?? .distantPast, $0[.size] as? Int ?? 0) }
        if stamp?.0 != read?.0 || stamp?.1 != read?.1 {
            read = stamp
            let text = (try? String(contentsOf: Self.progressFile, encoding: .utf8)) ?? ""
            // A last line half written doesn't parse, and is read again next time.
            events = text.split(separator: "\n").compactMap {
                try? JSONDecoder().decode(Event.self, from: Data($0.utf8))
            }
            if !events.isEmpty { isStarting = false }
        }
        // Read even with no progress file, as before a first run or after one that never started: the questions
        // start from these answers.
        let object = (try? Data(contentsOf: Self.answersFile)).flatMap { try? JSONSerialization.jsonObject(with: $0) }
        let given = (object as? [String: Any] ?? [:]).compactMapValues { $0 as? String }
        if given != answers { answers = given }
        let givenTVs = (object as? [String: Any])?["tvs"] as? Bool ?? false
        if givenTVs != tvs { tvs = givenTVs }
        let givenKinds = (object as? [String: Any])?["kinds"] as? [String]
        if givenKinds != kinds { kinds = givenKinds }
        if showsDetails {
            let tail = (try? FileHandle(forReadingFrom: Self.log)).flatMap { handle -> Data? in
                defer { try? handle.close() }
                let size = (try? handle.seekToEnd()) ?? 0
                try? handle.seek(toOffset: max(size > 8000 ? size - 8000 : 0, logStart <= size ? logStart : 0))
                return try? handle.readToEnd()
            }
            logTail = tail.map {
                String(decoding: $0, as: UTF8.self).split(separator: "\n").suffix(40).joined(separator: "\n")
            } ?? ""
        }
        if let asking = latest("password"), asking.state == "asking", let parts = asking.parts,
           asking.app == getpid(), asking.t != rootAsked, !Self.isReplay {
            rootAsked = asking.t
            Task { await Self.runAsRoot(parts) }
        }
        if ready != nil, !foundServer, !Self.isReplay {
            foundServer = true
            Connection.shared.lookAgain()
            Task { await Reach.shared.check() }
        }
    }

    private func update() {
        let going = (isStarting || (!runs.isEmpty && end == nil && ready == nil)) && isAlive && !stoppedHere
        if going != isGoing { isGoing = going }
    }

    /// The job, for a run the app started; else the run's process, which must still be setup: a Terminal closed
    /// mid-run leaves no end event, and its pid gone.
    private func checkAlive() async {
        defer { hasChecked = true }
        if Self.isReplay {
            isAlive = Preview.word("going") != "0"
            return
        }
        guard !runs.isEmpty || isStarting else { return isAlive = false }
        // A job whose run ended stays loaded, so only one launchd says is running counts.
        if mode == "app",
           let (output, status) = try? await Helper.run("/bin/launchctl", ["print", Self.job], input: Data(), timeout: 10),
           status == 0, String(decoding: output, as: UTF8.self).contains("state = running") {
            return isAlive = true
        }
        if let pid { isAlive = await Self.isSetup(pid) } else { isAlive = false }
    }

    /// Whether the process is setup.py, or with `onlyPython` false setup.sh (piped from curl, it's only "sh").
    private static func isSetup(_ pid: Int32, onlyPython: Bool = false) async -> Bool {
        guard kill(pid, 0) == 0,
              let (output, _) = try? await Helper.run("/bin/ps", ["-o", "args=", "-p", String(pid)],
                                                      input: Data(), timeout: 5)
        else { return false }
        let args = String(decoding: output, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        if args.contains("setup.py") { return true }
        let program = args.split(separator: " ").first.map { URL(filePath: String($0)).lastPathComponent } ?? ""
        return !onlyPython && (args.contains("setup.sh") || program == "sh")
    }

    // MARK: Starting and stopping

    /// Set Up: the media folders, the WireGuard file and the answers, then the job. `kinds` is what the server is for,
    /// from `allKinds`.
    func start(media: URL, name: String, vpn: URL?, tvs: Bool, kinds: [String]) async throws {
        guard !Self.isReplay else { return }
        let files = FileManager.default
        var isFolder: ObjCBool = false
        if files.fileExists(atPath: media.path, isDirectory: &isFolder), !isFolder.boolValue {
            throw Helper.Failure.refused("“\(media.lastPathComponent)” isn’t a folder. Choose the folder for your media.")
        }
        try files.createDirectory(at: Self.state, withIntermediateDirectories: true)
        // Made here, so setup never touches the media folder and macOS asks only about the programs that use it. Only
        // the kinds' own, so a server for books alone has no movies or shows folder.
        let kinds = Self.allKinds.filter(kinds.contains)
        guard !kinds.isEmpty else { throw Helper.Failure.refused("Choose Movies, TV Shows or Books.") }
        for folder in kinds + ["downloads"] {
            try files.createDirectory(at: media.appending(path: folder), withIntermediateDirectories: true)
        }
        // Copied, because macOS asks a program launchd starts before it reads ~/Downloads.
        if let vpn, vpn.standardizedFileURL != Self.vpnCopy.standardizedFileURL {
            try? files.removeItem(at: Self.vpnCopy)
            try files.copyItem(at: vpn, to: Self.vpnCopy)
        } else if vpn == nil {
            try? files.removeItem(at: Self.vpnCopy)     // Else setup.sh installs the one left waiting from before.
        }
        if vpn != nil { try files.setAttributes([.posixPermissions: 0o600], ofItemAtPath: Self.vpnCopy.path) }
        try writeAnswers(media: media.path, name: name, vpn: vpn == nil ? nil : Self.vpnCopy.path, tvs: tvs, kinds: kinds)
        try await launch()
    }

    /// Carry On and Try Again: the same answers, again. Setup deletes the WireGuard copy once the tunnel has its own,
    /// and reads an answer naming that copy, gone, as the tunnel's, so a run stopped before qBittorrent still sets up
    /// downloads.
    func carryOn() async throws {
        guard !Self.isReplay else { return }
        guard let media = answers["media"], let name = answers["name"] else {
            throw Helper.Failure.refused("Setup’s answers are gone. Choose Change Answers.")
        }
        try writeAnswers(media: media, name: name, vpn: answers["vpn"], tvs: tvs, kinds: kinds)
        try await launch()
    }

    /// Choose VPN File… after a run without one, or Change VPN File… in Server Details: the same answers with this file,
    /// and setup again, which carries on, puts the new file in the tunnel's place and does only what's missing.
    func addVPN(_ vpn: URL) async throws {
        let (media, name, tvs, kinds) = try given("Run setup again in Terminal with the VPN file.")
        try await start(media: URL(filePath: media), name: name, vpn: vpn, tvs: tvs, kinds: kinds)
    }

    /// Repair… in Server Details: setup again with the answers it was given and no new VPN file, which keeps the
    /// tunnel's, or the copy still waiting from a run that stopped before the tunnel took it. Each step does only
    /// what's missing, so it puts back whatever went.
    func repair() async throws {
        try await change(kinds: chosenKinds)
    }

    /// Kinds of Media's Change… in Server Details: setup again with its other answers as they were and these kinds. A
    /// kind added gets what it needs, which setup installs as for a new server; one left out has the services only it
    /// needed stopped, and its media, their settings and programs kept, so adding it again starts them as they were.
    func change(kinds: [String]) async throws {
        let (media, name, tvs, _) = try given("Run setup again in Terminal.")
        let waiting = FileManager.default.fileExists(atPath: Self.vpnCopy.path) ? Self.vpnCopy : nil
        try await start(media: URL(filePath: media), name: name, vpn: waiting, tvs: tvs, kinds: kinds)
    }

    /// Whether setup has the answers it was given, so Repair and Change… can run it again: not on a server set up
    /// some other way, which keeps it as it is.
    var hasAnswers: Bool { Preview.word("servermac") != nil || (try? given("")) != nil }

    /// The answers setup was given: this app's, or for a server set up in Terminal, setup.json's. A server whose
    /// answers name no kinds, set up before setup asked, is for all three.
    func given(_ otherwise: String) throws -> (media: String, name: String, tvs: Bool, kinds: [String]) {
        let saved = saved
        guard let media = answers["media"] ?? saved["media"] as? String,
              let name = answers["name"] ?? saved["name"] as? String else {
            throw Helper.Failure.refused("Setup’s answers are gone. " + otherwise)
        }
        return (media, name, answers.isEmpty ? saved["tvs"] as? Bool ?? false : tvs, chosenKinds)
    }

    /// What the server is for: this app's answer, or setup.json's for a server set up in Terminal, or all three for
    /// one set up before setup asked.
    var chosenKinds: [String] {
        let given = Preview.word("servermac").map { $0.split(separator: ",").map(String.init) }
        let kinds = Self.allKinds.filter((given ?? kinds ?? saved["kinds"] as? [String] ?? Self.allKinds).contains)
        return kinds.isEmpty ? Self.allKinds : kinds
    }

    /// What setup keeps of its runs, answers included: setup.json.
    private var saved: [String: Any] {
        (try? Data(contentsOf: Self.state.appending(path: "setup.json")))
            .flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any] ?? [:]
    }

    /// `kinds` nil, from a Prism from before setup asked, names none, and setup keeps the ones given before.
    private func writeAnswers(media: String, name: String, vpn: String?, tvs: Bool, kinds: [String]?) throws {
        var written: [String: Any] = ["media": media, "name": name, "vpn": vpn ?? NSNull(), "tvs": tvs]
        if let kinds { written["kinds"] = kinds }
        let data = try JSONSerialization.data(withJSONObject: written)
        try? FileManager.default.removeItem(at: Self.answersFile)
        guard FileManager.default.createFile(atPath: Self.answersFile.path, contents: data,
                                             attributes: [.posixPermissions: 0o600])
        else { throw Helper.Failure.refused("Setup couldn’t save its answers in \(Self.state.path).") }
        answers = ["media": media, "name": name].merging(vpn.map { ["vpn": $0] } ?? [:]) { $1 }
        self.tvs = tvs
        self.kinds = kinds
    }

    /// Copies the bundled setup, so an update to the app can't change it mid-run, and starts it in this person's
    /// session as a job that never runs again at login.
    private func launch() async throws {
        guard let sums = Bundle.main.object(forInfoDictionaryKey: "SetupRootSHA256") as? String, !sums.isEmpty,
              let bundled = Bundle.main.resourceURL?.appending(path: "setup") else {
            throw Helper.Failure.refused(
                "This copy of Prism can’t set up a server. Choose Show Me the Commands instead.")
        }
        let files = FileManager.default
        try? files.removeItem(at: Self.source)
        try files.createDirectory(at: Self.source.deletingLastPathComponent(), withIntermediateDirectories: true)
        try files.copyItem(at: bundled, to: Self.source)
        try files.createDirectory(at: Self.log.deletingLastPathComponent(), withIntermediateDirectories: true)
        let plist: [String: Any] = [
            "Label": Self.label,
            "ProgramArguments": ["/bin/sh", Self.source.appending(path: "setup.sh").path,
                                 "--answers", Self.answersFile.path],
            "RunAtLoad": true,
            "StandardOutPath": Self.log.path, "StandardErrorPath": Self.log.path,
            // The app's own pid: setup.sh asks it to run the root step, so macOS's password dialog names Prism.
            "EnvironmentVariables": ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "LANG": "en_US.UTF-8",
                                     "MEDIA_MANAGER_ROOT_SHA256": sums, "MEDIA_MANAGER_APP": String(getpid())],
        ]
        try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0).write(to: Self.agent)
        logStart = (try? files.attributesOfItem(atPath: Self.log.path)[.size] as? UInt64) ?? 0
        logTail = ""
        // The last run's events would show until setup.sh replaces the file.
        try? files.removeItem(at: Self.progressFile)
        (events, read, stoppedHere, isStarting) = ([], nil, false, true)
        _ = try? await Helper.run("/bin/launchctl", ["bootout", Self.job], input: Data(), timeout: 20)
        // Bootstrap can fail for a moment while the job booted out is still going away.
        var status: Int32 = -1
        for attempt in 0 ..< 5 where status != 0 {
            if attempt > 0 { try? await Task.sleep(for: .seconds(1)) }
            status = (try? await Helper.run("/bin/launchctl", ["bootstrap", "gui/\(getuid())", Self.agent.path],
                                            input: Data(), timeout: 20))?.1 ?? -1
        }
        guard status == 0 else {
            isStarting = false
            throw Helper.Failure.refused("macOS didn’t start setup. Try again, or choose Show Me the Commands.")
        }
        isAlive = true
        update()
        follow()
    }

    /// Stop: SIGINT to setup.py, which says it stopped; ten seconds later the job is booted out, and launchd ends
    /// whatever it left running.
    func stop() {
        guard canStop, let pid else { return }
        isStopping = true
        Task {
            if !Self.isReplay, await Self.isSetup(pid, onlyPython: true) { kill(pid, SIGINT) }
            try? await Task.sleep(for: .seconds(10))
            if !Self.isReplay {
                _ = try? await Helper.run("/bin/launchctl", ["bootout", Self.job], input: Data(), timeout: 20)
            }
            readFiles()
            if end == nil { stoppedHere = true }
            isStopping = false
            update()
        }
    }

    // MARK: The root step

    /// The root step, when setup.sh asks this app for it, so macOS's password dialog names Prism. setup.sh says only
    /// which parts; the command is built here, as setup.sh builds its own, from this app's hashes, so nothing another
    /// program wrote runs under Prism's name. Root copies as-root.sh and what it runs into a folder only it can change,
    /// and runs them only once they match the hashes (exit 86 when they don't). Its status and what it said go back in
    /// the reply file.
    private static func runAsRoot(_ asked: String) async {
        let names = ["clt": "Apple’s command line tools", "homebrew": "Homebrew", "tailscale": "Tailscale",
                     "power": "keeping this Mac awake", "vpn": "the VPN"]
        let parts = asked.split(separator: " ").map(String.init)
        let sums = Bundle.main.object(forInfoDictionaryKey: "SetupRootSHA256") as? String ?? ""
        let files = ["as-root.sh", "install-vpn.sh", "vpn.py"]
        let lines = sums.split(separator: "\n")
        guard !parts.isEmpty, parts.allSatisfy({ names[$0] != nil }), lines.count == files.count,
              files.allSatisfy({ file in lines.count { $0.wholeMatch(of: /[0-9a-f]{64}  \S+/) != nil
                                                       && $0.hasSuffix("  " + file) } == 1 })
        else { return reply(86, "") }
        var arguments = [NSUserName(), progressFile.path] + parts.filter { $0 != "vpn" }
        if parts.contains("vpn") {
            arguments += ["vpn", vpnCopy.path, state.path, "http://127.0.0.1:8080",
                          URL.homeDirectory.appending(path: "media-server/data/qbittorrent/qBittorrent/config/qBittorrent.ini").path]
        }
        let copies = files.map { quoted(source.appending(path: "server/\($0)").path) }.joined(separator: " ")
        let command = """
            folder=$(mktemp -d /tmp/media-manager-setup.XXXXXX) || exit 1
            cp \(copies) "$folder" &&
              cd "$folder" && printf '%s\\n' \(quoted(sums)) | shasum -a 256 -c - >/dev/null 2>&1 || { cd /; rm -rf "$folder"; exit 86; }
            sh "$folder/as-root.sh" \(arguments.map(quoted).joined(separator: " ")) > "$folder/log" 2>&1
            status=$?
            if [ $status = 0 ]; then cat "$folder/log"; else cat "$folder/log" >&2; fi
            cd / && rm -rf "$folder"
            exit $status
            """
        let what = parts.compactMap { names[$0] }
        let prompt = "Prism’s setup needs your Mac’s password once, for "
            + (what.count > 1 ? what.dropLast().joined(separator: ", ") + " and " + what.last! : what[0]) + "."
        func literal(_ text: String) -> String {
            "\"" + text.replacing("\\", with: "\\\\").replacing("\"", with: "\\\"") + "\""
        }
        let script = "do shell script \(literal(command)) with administrator privileges with prompt \(literal(prompt)) "
            + "without altering line endings"
        // Off the main thread: the dialog is the system's, and the root step takes minutes.
        let (status, said) = await Task.detached { () -> (Int, String) in
            var error: NSDictionary?
            if let result = NSAppleScript(source: script)?.executeAndReturnError(&error) {
                return (0, result.stringValue ?? "")
            }
            return (error?[NSAppleScript.errorNumber] as? Int ?? 1, error?[NSAppleScript.errorMessage] as? String ?? "")
        }.value
        reply(status, said)
    }

    private static func reply(_ status: Int, _ said: String) {
        try? Data("\(status)\n\(said)".utf8).write(to: rootReply, options: .atomic)
    }

    /// A shell word, in single quotes.
    static func quoted(_ text: String) -> String { "'" + text.replacing("'", with: #"'\''"#) + "'" }

    // MARK: Checking the answers

    /// The Files & Folders permission macOS asks each program for before it uses the folder, as setup.py's pane():
    /// none on this Mac's own disk outside Documents, Desktop and Downloads.
    static func pane(_ media: URL) -> String? {
        if isReplay, let pane = environment["MEDIA_MANAGER_SETUP_PANE"] { return pane.isEmpty ? nil : pane }
        let path = media.resolvingSymlinksInPath().path
        for name in ["Documents", "Desktop", "Downloads"] {
            let folder = URL.homeDirectory.appending(path: name).path
            if path == folder || path.hasPrefix(folder + "/") { return "\(name) Folder" }
        }
        var (folder, home) = (stat(), stat())
        guard stat(path, &folder) == 0, stat(URL.homeDirectory.path, &home) == 0, folder.st_dev != home.st_dev
        else { return nil }
        var volume = statfs()
        guard statfs(path, &volume) == 0 else { return "Removable Volumes" }
        let kind = withUnsafeBytes(of: volume.f_fstypename) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        return ["smbfs", "nfs", "afpfs", "webdav"].contains(kind) ? "Network Volumes" : "Removable Volumes"
    }

    enum VPNFile { case forwarding, notForwarding, wireGuard, notWireGuard }

    /// setup.py's own check, `[Interface]`, and Proton's port-forwarding line when there is one.
    static func check(vpn: URL) -> VPNFile {
        guard let data = try? Data(contentsOf: vpn, options: .alwaysMapped), data.count < 100_000
        else { return .notWireGuard }
        let text = String(decoding: data, as: UTF8.self)
        guard text.contains("[Interface]") else { return .notWireGuard }
        guard let line = text.firstMatch(of: /(?im)^#\s*NAT-PMP[^=\n]*=\s*(on|off)\s*$/) else { return .wireGuard }
        return line.1.lowercased() == "on" ? .forwarding : .notForwarding
    }

    /// The service password, from the Keychain item setup saved it in, by the tool that saved it, so Keychain doesn't
    /// ask.
    static func password() async -> String? {
        if isReplay { return "example-password" }
        return await inKeychain(passwordName(), ["-w"])?.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// That item's name: Prism, or Media Manager on a server set up while the app was called so.
    static func passwordName() async -> String {
        if isReplay { return "Prism" }
        if await inKeychain("Prism") == nil, await inKeychain("Media Manager") != nil { return "Media Manager" }
        return "Prism"
    }

    /// What `security` says of an item, or with -w its password. Nil when there is no such item.
    private static func inKeychain(_ name: String, _ more: [String] = []) async -> String? {
        let arguments = ["find-generic-password", "-a", "admin", "-s", name] + more
        guard let (output, status) = try? await Helper.run("/usr/bin/security", arguments, input: Data(), timeout: 10),
              status == 0 else { return nil }
        return String(decoding: output, as: UTF8.self)
    }

    /// The bundled setup.sh, opened in the app for plain text: the default for a shell script may be Terminal.
    static func showScript() {
        guard let script = Bundle.main.resourceURL?.appending(path: "setup/setup.sh") else { return }
        if let editor = NSWorkspace.shared.urlForApplication(toOpen: .plainText) {
            NSWorkspace.shared.open([script], withApplicationAt: editor, configuration: NSWorkspace.OpenConfiguration())
        } else {
            NSWorkspace.shared.activateFileViewerSelecting([script])
        }
    }
}
