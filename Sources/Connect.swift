import SwiftUI
import SystemConfiguration

/// This Mac's key from Connect, for the screens, and why it isn't connected any more. As the iPhone's Connection; the
/// key itself is Helper.pairing.
@Observable final class Connection {
    static let shared = Connection()

    private(set) var pairing = Helper.pairing
    /// Whether this Mac is the server, as Helper last worked out.
    private(set) var isLocal = Helper.isLocal
    /// Why this Mac isn't connected any more, said quietly on Connect.
    var notice: String?

    /// Whether the window shows Connect: this Mac isn't the server and has no key from Connect, and either has no helper
    /// to run, so nothing can answer it, or has never reached a server over ssh and its first ping went unanswered. So
    /// a Mac that reached the server before still opens offline while the server sleeps, and one whose key is gone
    /// (removed, or lost from the Keychain) is never left offline with no way to connect.
    var isNeeded: Bool {
        if Preview.word("connect") != nil { return pairing == nil }     // tests/screens.py, on the stand-in.
        guard !isLocal, pairing == nil else { return false }
        return !Helper.hasRoute || Reach.shared.since == nil && !Reach.shared.isOnline && Reach.shared.hasChecked
    }

    /// Setup finished on this Mac: its helper is there now, so the window leaves Connect.
    func lookAgain() {
        Helper.lookAgain()
        isLocal = Helper.isLocal
    }

    func paired() {
        pairing = Helper.pairing
        notice = nil
    }

    /// The front door refused this Mac's key: another device removed it (`by`, when the server knows). A Mac with its
    /// own ssh goes on over ssh.
    func removed(by: String? = nil) {
        guard let pairing else { return }
        let server = pairing.serverName ?? pairing.server.host() ?? pairing.server.absoluteString
        Helper.keep(nil)
        self.pairing = nil
        if Helper.hasSSH { return }
        notice = by.map { "\($0) removed this Mac." } ?? "This Mac was removed from \(server)."
        Reach.shared.forget()
        Remembered.forgetAll()
    }

    /// A Mac that reaches the server over ssh with its own key pairs itself with the front door, once (the helper's
    /// pairMac): its calls then go over HTTP to the helper kept loaded there, a few hundredths of a second each where
    /// one over ssh takes about 0.7 s before the helper starts. A server older than Dec 11 refuses, and ssh goes on.
    func pairOverSSH() async {
        guard pairing == nil, Helper.hasSSH else { return }
        struct Paired: Decodable {
            let server: URL
            let key, id, name: String
            let serverName, owner: String?
        }
        guard let made: Paired = try? await Helper.call("pairMac", ["name": ConnectPage.computerName,
                                                                   "model": await ConnectPage.model()]),
              pairing == nil else { return }
        Helper.keep(.init(server: made.server, key: made.key, id: made.id, name: made.name, serverName: made.serverName,
                          owner: made.owner))
        paired()
    }
}

/// The main window on a Mac that has never reached a server: the server's backdrops, three checks and Connect.
struct ConnectPage: View {
    /// A server that answered /hello.
    struct Found: Identifiable, Sendable {
        let server: URL
        let hello: Helper.Hello
        var id: URL { server }
    }
    private struct Joining: Identifiable {
        let asking: Helper.Asking
        let found: Found
        var id: String { asking.id }
    }

    @Environment(Store.self) private var store
    @Environment(\.openWindow) private var openWindow
    @State private var connection = Connection.shared
    @State private var setup = Setup.shared
    /// Nil while it is read; `.missing` when this Mac has no Tailscale.
    @State private var tailnet: Tailnet?
    /// Nil while it looks.
    @State private var found: [Found]?
    @State private var chosen: Found?
    /// A server that refused this Mac's Tailscale login, in its own words, when none answered.
    @State private var otherAccount: String?
    /// A request to connect, with the server it went to: the sheet asks that one, whatever is chosen by then.
    @State private var asking: Joining?
    @State private var isAsking = false
    @State private var failure: String?
    @State private var isEntering = false

    private var name: String? { chosen?.hello.name }
    private var isOn: Bool { if case .on? = tailnet { true } else { false } }

    var body: some View {
        GeometryReader { space in
            // The wall fades out above the icon, so the icon and the title sit on the page itself. The rest takes about
            // 500 points, so in a short window the wall gives way and Connect stays in sight.
            let top = max(100, min(space.size.height * 0.28 + 50, space.size.height - 500))
            ScrollView {
                VStack(spacing: 0) {
                    Spacer(minLength: top)
                    AppMark()
                    Text("Connect This Mac to \(name ?? "Your Server")")
                        .font(.system(size: 30, weight: .bold))
                        .multilineTextAlignment(.center)
                        .padding(.top, 22)
                    Text("Prism does everything through \(name ?? "your server"). This takes a minute, once.")
                        .font(.system(size: 15))
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.top, 8)
                    // While setup makes this Mac the server, Tailscale and the server are setup's to do.
                    if setup.isUnfinished {
                        setupState.padding(.top, 28)
                    } else {
                        checks.padding(.top, 28)
                        action.padding(.top, 24)
                    }
                    if let line = failure ?? connection.notice ?? name.map({ "You’ll allow it on another device, or on \($0) itself." }) {
                        Text(line)
                            .font(.system(size: 13))
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .padding(.top, 12)
                    }
                    // A link's height, so the page still fits its budget in the smallest window.
                    Button("Make This Mac the Server") { openWindow(id: "setup") }
                        .buttonStyle(.link)
                        .font(.system(size: 13))
                        .padding(.top, 10)
                    Spacer(minLength: 32)
                }
                .frame(maxWidth: 540)
                .padding(.horizontal, 32)
                .frame(maxWidth: .infinity, minHeight: space.size.height)
            }
            .scrollBounceBehavior(.basedOnSize)
            .background(alignment: .top) {
                BackdropWall(backdrops: chosen?.hello.backdrops ?? []).frame(height: top - 8)
            }
        }
        .ignoresSafeArea()
        .sheet(item: $asking) { joining in WaitingSheet(asking: joining.asking, found: joining.found) { finish($0) } }
        .sheet(isPresented: $isEntering) { EnterAddress { server, hello in pick(Found(server: server, hello: hello)) } }
        .task { await check() }
        // Back from the Tailscale app, or from turning it on.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            if asking == nil { Task { await check() } }
        }
    }

    private var setupState: some View {
        VStack(spacing: 24) {
            CheckRow(state: setup.isGoing ? .working : .problem,
                     title: setup.isGoing ? "Setup is running" : setup.ending == .failed ? "Setup didn’t finish" : "Setup stopped",
                     line: setup.isGoing ? "It’s making this Mac the server." : setup.sentence ?? "")
                .background(Look.raised, in: .rect(cornerRadius: 18, style: .continuous))
                .overlay { RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(.quaternary, lineWidth: 0.5) }
            Button("Show Setup") { openWindow(id: "setup") }.buttonStyle(PrimaryButton(onPage: true))
        }
    }

    private var checks: some View {
        VStack(spacing: 0) {
            switch tailnet {
            case nil: CheckRow(state: .working, title: "Tailscale", line: "Checking this Mac’s Tailscale.")
            case .missing?: CheckRow(state: .problem, title: "Tailscale isn’t on this Mac",
                                     line: "Install it from tailscale.com and sign in, then come back here.")
            case .off(let app)?:
                CheckRow(state: .problem, title: "Tailscale is off",
                         line: app ? "Turn it on in the Tailscale app, then come back here."
                             : "Turn it on with “tailscale up” in Terminal, then come back here.")
            case .on(let login, _)?: CheckRow(state: .done, title: "Tailscale is on", line: "This Mac is on your tailnet as \(person(login)).")
            }
            Divider().padding(.leading, 52)
            server
            Divider().padding(.leading, 52)
            CheckRow(state: .waiting(symbol: "key"), title: "A key for this Mac", line: "Made when you connect, and kept in this Mac’s Keychain.")
        }
        .background(Look.raised, in: .rect(cornerRadius: 18, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(.quaternary, lineWidth: 0.5) }
    }

    @ViewBuilder private var server: some View {
        if case .on? = tailnet {
            if let chosen {
                // A server from before joining answers /hello without a version, and can't take Connect.
                let isOld = chosen.hello.version == nil
                CheckRow(state: isOld ? .problem : .done,
                         title: isOld ? "\(chosen.hello.name) needs an update" : "\(chosen.hello.name) answers",
                         line: isOld ? Self.oldServer(chosen.hello.name) : "Found at \(chosen.server.host() ?? "").") {
                    if let found, found.count > 1 {
                        // Several servers on the tailnet: which one, ticked.
                        Menu("Choose") {
                            // Two with one name say where each is.
                            ForEach(found) { one in
                                let twin = found.contains { $0.server != one.server && $0.hello.name == one.hello.name }
                                Toggle(twin ? "\(one.hello.name) (\(one.server.host() ?? ""))" : one.hello.name,
                                       isOn: Binding(get: { one.server == chosen.server }, set: { _ in pick(one) }))
                            }
                            Divider()
                            Button("Enter Address…") { isEntering = true }
                        }
                        .fixedSize()
                    } else {
                        Button("Enter Address…") { isEntering = true }     // The one found may not be the one wanted.
                    }
                }
            } else if found == nil {
                CheckRow(state: .working, title: "Your server", line: "Asking each device on your tailnet.")
            } else if let otherAccount {
                CheckRow(state: .problem, title: "Another Tailscale account", line: otherAccount) { lookAgain }
            } else {
                CheckRow(state: .problem, title: "No server found", line: "No device on your tailnet answers.") { lookAgain }
            }
        } else {
            CheckRow(state: .waiting(symbol: "server.rack"), title: "Your server", line: "Found once Tailscale is on.")
        }
    }

    /// With no server found: one may have woken since, and one elsewhere can be typed.
    @ViewBuilder private var lookAgain: some View {
        Button("Look Again") {
            found = nil
            Task { await check() }
        }
        Button("Enter Address…") { isEntering = true }
    }

    @ViewBuilder private var action: some View {
        switch tailnet {
        case .missing?:
            Button("Get Tailscale") { NSWorkspace.shared.open(URL(string: "https://tailscale.com/download/mac")!) }
                .buttonStyle(PrimaryButton(onPage: true))
        case .off(app: true)?:
            Button("Open Tailscale") { Tailnet.open() }.buttonStyle(PrimaryButton(onPage: true))
        default:
            Button {
                if let chosen { connect(chosen) }
            } label: {
                if isAsking { ProgressView().controlSize(.small) } else { Text("Connect") }
            }
            .buttonStyle(PrimaryButton(onPage: true))
            .keyboardShortcut(.defaultAction)
            .disabled(chosen == nil || chosen?.hello.version == nil || isAsking || !isOn)
        }
    }

    /// Reads Tailscale, then finds the servers on the tailnet: each device online, asked for /hello at :4172, two
    /// seconds each, all at once. tests/screens.py names the stand-in with "connect:", so no real device is asked.
    private func check() async {
        failure = nil
        if let word = Preview.word("connect"), let server = URL(string: word) {
            tailnet = .on(login: "person@github", peers: [])
            let hello = try? await Helper.hello(server, timeout: 5)
            found = hello.map { [Found(server: server, hello: $0)] } ?? []
            chosen = found?.first
            // "join:1" presses Connect, once: at launch this runs twice, for the window's task and the app becoming
            // active, and a second request would take the place of the first under its open sheet.
            if Preview.word("join") != nil, let chosen, asking == nil, !isAsking { connect(chosen) }
            return
        }
        let read = await Tailnet.read()
        tailnet = read
        guard case .on(_, let peers) = read else { return }
        // A server already chosen, or typed, stays while it answers. One that now refuses this login says so.
        var refused: String?
        if let chosen {
            do {
                // What it says now: a server updated since it was found can take Connect.
                let fresh = Found(server: chosen.server, hello: try await Helper.hello(chosen.server, timeout: 2))
                found = found?.map { $0.server == fresh.server ? fresh : $0 }
                self.chosen = fresh
                return
            } catch Helper.Failure.otherAccount(let message) {
                refused = message
            } catch {}
        }
        let answers = await withTaskGroup(of: Result<Found, any Error>.self) { group in
            for address in peers {
                group.addTask {
                    let server = URL(string: "http://\(address):4172")!
                    do { return .success(Found(server: server, hello: try await Helper.hello(server, timeout: 2))) } catch { return .failure(error) }
                }
            }
            var all: [Result<Found, any Error>] = []
            for await one in group { all.append(one) }
            return all
        }
        let answered = answers.compactMap { try? $0.get() }.sorted { $0.hello.name < $1.hello.name }
        for case .failure(Helper.Failure.otherAccount(let message)) in answers { refused = refused ?? message }
        found = answered
        chosen = answered.first
        otherAccount = answered.isEmpty ? refused : nil
    }

    /// What Connect says of a server older than joining.
    static func oldServer(_ name: String) -> String { "\(name) runs an older Prism. Update it by running setup on it again." }

    private func pick(_ one: Found) {
        chosen = one
        otherAccount = nil
        if !(found ?? []).contains(where: { $0.server == one.server }) { found = (found ?? []) + [one] }
    }

    private func connect(_ found: Found) {
        isAsking = true
        failure = nil
        connection.notice = nil
        Task {
            do {
                asking = Joining(asking: try await Helper.join(found.server, name: Self.computerName, model: await Self.model()),
                                 found: found)
            } catch is Helper.OldServer {
                failure = Self.oldServer(found.hello.name)
            } catch Helper.Failure.noAnswer {
                failure = "\(found.hello.name) isn’t answering."
            } catch {
                failure = error.localizedDescription
            }
            isAsking = false
        }
    }

    /// The sheet ended: allowed, with the key kept; denied or expired, with why; or cancelled.
    private func finish(_ notice: String?) {
        asking = nil
        connection.notice = notice
        guard Helper.pairing != nil else { return }
        connection.paired()
        Notifier.shared.askPermission()     // Now, so the first device asking gets its banner.
        Task {
            await Reach.shared.check()
            await store.refreshEverything()
        }
    }

    /// What this Mac is called in Sharing settings, as the other devices will list it. MEDIA_MANAGER_MAC_NAME stands in
    /// for it in tests' pictures, which would otherwise show the name of whichever Mac took them.
    static var computerName: String {
        ProcessInfo.processInfo.environment["MEDIA_MANAGER_MAC_NAME"] ?? (SCDynamicStoreCopyComputerName(nil, nil) as String?) ?? "Mac"
    }

    /// "MacBook Pro", "Mac mini": as the server's own is read for Find Your Server.
    static func model() async -> String {
        guard let (output, _) = try? await Helper.run("/usr/sbin/system_profiler", ["SPHardwareDataType", "-json"], input: Data(), timeout: 10),
              let read = try? JSONSerialization.jsonObject(with: output) as? [String: [[String: Any]]],
              let name = read["SPHardwareDataType"]?.first?["machine_name"] as? String else { return "Mac" }
        return name
    }
}

/// One of Connect's three checks: done, being checked, a problem, or still to come.
private struct CheckRow<Trailing: View>: View {
    enum State {
        case done, working, problem
        case waiting(symbol: String)
    }

    let state: State
    let title, line: String
    @ViewBuilder var trailing: Trailing

    init(state: State, title: String, line: String, @ViewBuilder trailing: () -> Trailing) {
        (self.state, self.title, self.line, self.trailing) = (state, title, line, trailing())
    }

    var body: some View {
        HStack(spacing: 14) {
            Group {
                switch state {
                case .done: Image(systemName: "checkmark.circle.fill").foregroundStyle(.white, .green)
                case .working: ProgressView().controlSize(.small)
                case .problem: Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.white, .orange)
                case .waiting(let symbol):
                    Image(systemName: symbol).font(.system(size: 13)).foregroundStyle(.secondary)
                        .frame(width: 26, height: 26).background(.fill.tertiary, in: .circle)
                }
            }
            .font(.system(size: 24))
            .frame(width: 26, height: 26)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 14, weight: .semibold))
                Text(line).font(.system(size: 13)).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            trailing
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }
}

extension CheckRow where Trailing == EmptyView {
    init(state: State, title: String, line: String) { self.init(state: state, title: title, line: line) { EmptyView() } }
}

/// The number this Mac shows while a device already connected allows it.
private struct WaitingSheet: View {
    let asking: Helper.Asking
    let found: ConnectPage.Found
    let finish: (String?) -> Void
    /// Polls in a row that got no answer: from the second, the sheet says the server isn't answering.
    @State private var failures = 0

    var body: some View {
        VStack(spacing: 14) {
            Text("Allow This Mac").font(.title2.bold())
            Text("Allow it on another device, or on \(found.hello.name) itself. Check it shows this number.")
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            Text(asking.number)
                .font(.system(size: 48, weight: .bold, design: .rounded))
                .monospacedDigit()
                .tracking(8)
                .padding(.vertical, 6)
                .accessibilityLabel(asking.number.map(String.init).joined(separator: " "))
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text(failures >= 2 ? "\(found.hello.name) isn’t answering. Still waiting…" : "Waiting for Allow…")
            }
            .foregroundStyle(.secondary)
            Button("Cancel") {
                let (server, asking) = (found.server, asking)
                Task { await Helper.cancel(server, asking) }
                finish(nil)
            }
            .keyboardShortcut(.cancelAction)
            .controlSize(.large)
            .padding(.top, 6)
        }
        .padding(28)
        .frame(width: 400)
        .task { await wait() }
    }

    private func wait() async {
        while !Task.isCancelled {
            let answer: Helper.Answer
            do {
                answer = try await Helper.answer(found.server, asking)
            } catch is CancellationError {
                return
            } catch {
                // No answer for now, as when the network changes: ask again until the request runs out.
                failures += 1
                if Date.now.timeIntervalSince1970 > asking.expires {
                    return finish("\(found.hello.name) stopped answering. Ask again once it’s back.")
                }
                try? await Task.sleep(for: .seconds(2))
                continue
            }
            failures = 0
            switch answer.state {
            case "allowed":
                guard let key = answer.key, let id = answer.id, let name = answer.name else { return finish("That request expired. Ask again.") }
                Helper.keep(Helper.Pairing(server: found.server, key: key, id: id, name: name,
                                           serverName: found.hello.name, owner: found.hello.owner))
                return finish(nil)
            case "denied":
                return finish(answer.by.map { "\($0) didn’t allow this Mac." } ?? "This Mac wasn’t allowed to connect to \(found.hello.name).")
            case "expired": return finish("That request expired. Ask again.")
            default: continue
            }
        }
    }
}

/// A server's address typed in, when none on the tailnet answered by itself.
private struct EnterAddress: View {
    let picked: (URL, Helper.Hello) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var failure: String?
    @State private var isChecking = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Enter Address").font(.title3.bold())
            Text("The server’s tailnet address and port, or its ts.net name.").foregroundStyle(.secondary)
            TextField("100.64.0.1:4172", text: $text).textFieldStyle(.roundedBorder).onSubmit(go)
                .onChange(of: text) { failure = nil }
            if let failure { Text(failure).font(.callout).foregroundStyle(.secondary) }
            HStack {
                if isChecking { ProgressView().controlSize(.small) }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Find") { go() }.keyboardShortcut(.defaultAction).disabled(text.isEmpty || isChecking)
            }
        }
        .padding(20)
        .frame(width: 380)
    }

    private func go() {
        let typed = text.trimmingCharacters(in: .whitespaces)
        guard let server = Self.address(typed) else { return failure = "That isn’t an address." }
        failure = nil
        isChecking = true
        Task {
            do {
                picked(server, try await Helper.hello(server, timeout: 8))
                dismiss()
            } catch Helper.Failure.otherAccount(let message) {
                failure = message
            } catch is Helper.OldServer {
                failure = ConnectPage.oldServer(typed)
            } catch {
                failure = "\(typed) didn’t answer as a Prism server."
            }
            isChecking = false
        }
    }

    /// "192.0.2.10" as http://192.0.2.10:4172, the front door on the tailnet; a ts.net name over https. Nil unless the
    /// host is an IP address or a DNS name.
    static func address(_ typed: String) -> URL? {
        let text = typed.trimmingCharacters(in: .whitespaces)
        guard let url = URL(string: text.contains("://") ? text : "http://\(text)"), let host = url.host(percentEncoded: true),
              host.wholeMatch(of: /[A-Za-z0-9]([A-Za-z0-9.-]*[A-Za-z0-9])?|\[?[0-9A-Fa-f:.]+\]?/) != nil else { return nil }
        if text.contains("://") { return url }
        if host.hasSuffix(".ts.net") { return URL(string: "https://\(host)") }
        return URL(string: "http://\(text.contains(":") ? text : text + ":4172")")
    }
}

/// The server's newest backdrops, tilted across the top of the page and fading into it, once eight have loaded, so none
/// pops in.
private struct BackdropWall: View {
    let backdrops: [String]
    @State private var pictures = Pictures.shared
    @State private var shown: [String] = []

    private var ids: [String] { backdrops.prefix(12).map { "wide:tmdb:" + $0 } }
    private var loaded: [String] { ids.filter { pictures[$0] != nil } }

    var body: some View {
        GeometryReader { space in
            let width = space.size.width * 0.27, gap: CGFloat = 16
            VStack(spacing: gap) {
                ForEach(0 ..< 4, id: \.self) { row in
                    HStack(spacing: gap) {
                        ForEach(0 ..< 5, id: \.self) { column in
                            if !shown.isEmpty, let image = pictures[shown[(row * 5 + column) % shown.count]] {
                                Image(nsImage: image).resizable().scaledToFill()
                                    .frame(width: width, height: width * 9 / 16)
                                    .clipShape(.rect(cornerRadius: 14, style: .continuous))
                            }
                        }
                    }
                    .offset(x: row.isMultiple(of: 2) ? -width * 0.2 : -width * 0.7)
                }
            }
            .rotationEffect(.degrees(-6))
            .frame(width: space.size.width, height: space.size.height, alignment: .top)
            .offset(y: -width * 0.25)
        }
        .clipped()
        .mask(LinearGradient(stops: [.init(color: .black, location: 0.3), .init(color: .black.opacity(0.5), location: 0.68),
                                     .init(color: .clear, location: 1)],
                             startPoint: .top, endPoint: .bottom))
        .opacity(shown.isEmpty ? 0 : 1)
        .animation(.easeOut(duration: 0.25), value: shown.isEmpty)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .task(id: backdrops) {
            await withTaskGroup(of: Void.self) { group in
                for id in ids { group.addTask { await Pictures.shared.load(id) } }
                // Counted as each arrives: they can all come at once from the cache.
                for await _ in group where shown.isEmpty && loaded.count >= min(8, ids.count) { shown = loaded }
            }
        }
    }
}

/// This Mac's Tailscale, from its command line (the app's, or Homebrew's): on or off, whose tailnet, and the tailnet
/// addresses of the other devices online.
enum Tailnet {
    case missing
    /// `app`: the Tailscale app's own command answered, not Homebrew's, which has no app to open.
    case off(app: Bool)
    case on(login: String, peers: [String])

    private static let commands = ["/Applications/Tailscale.app/Contents/MacOS/Tailscale", "/opt/homebrew/bin/tailscale",
                                   "/usr/local/bin/tailscale"]

    static func read() async -> Tailnet {
        guard let command = commands.first(where: FileManager.default.isExecutableFile) else { return .missing }
        guard let (output, _) = try? await Helper.run(command, ["status", "--json"], input: Data(), timeout: 5),
              let status = try? JSONSerialization.jsonObject(with: output) as? [String: Any],
              status["BackendState"] as? String == "Running" else { return .off(app: command == commands[0]) }
        let users = status["User"] as? [String: [String: Any]] ?? [:]
        let me = (status["Self"] as? [String: Any])?["UserID"].map { "\($0)" }
        let peers = (status["Peer"] as? [String: [String: Any]] ?? [:]).values
            .filter { $0["Online"] as? Bool == true }
            .compactMap { ($0["TailscaleIPs"] as? [String])?.first { $0.contains(".") } }
        return .on(login: me.flatMap { users[$0]?["LoginName"] as? String } ?? "", peers: peers)
    }

    static func open() {
        NSWorkspace.shared.open(URL(filePath: "/Applications/Tailscale.app"))
    }
}
