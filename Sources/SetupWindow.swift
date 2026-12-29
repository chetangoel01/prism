import SwiftUI
import SystemConfiguration

/// The Setup window, from Connect's Make This Mac the Server: the choice, then the questions and setup's progress
/// ("Set It Up for Me"), or the commands and their progress ("Show Me the Commands").
struct SetupWindow: View {
    enum Page: String { case chooser, questions, commands, install }

    @State private var setup = Setup.shared
    @State private var page: Page?
    /// When Show Me the Commands was chosen: a Terminal run from before then doesn't count.
    @State private var since: Date?

    var body: some View {
        Group {
            switch page {
            case .chooser?: SetupChooser { chosen in
                if chosen == .commands { since = .now }
                page = chosen
            }
            case .questions?: SetupQuestions { page = .chooser } started: { page = .install }
            case .commands?: SetupCommands(since: since) { page = .chooser }
            case .install?: SetupInstall { page = .questions }
            case nil: Color.clear
            }
        }
        .frame(minWidth: 700, minHeight: 640)
        .toolbar(removing: .title)
        .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
        .onAppear {
            setup.isWindowOpen = true
            NSApp.setActivationPolicy(.regular)
        }
        .onDisappear {
            setup.isWindowOpen = false
            Dock.update()
        }
        // A run started here from a page other than the questions (Choose VPN File… on the last page) goes on here.
        .onChange(of: setup.isStarting) { if setup.isStarting, page != nil { page = .install } }
        .task {
            await setup.attach()
            // A run goes on where it is: in this window, or in Terminal.
            page = Preview.word("setup").flatMap(Page.init)
                ?? (setup.mode == "app" ? .install : setup.mode == "terminal" ? .commands : .chooser)
            guard Preview.isOn else { return }
            // tests/setup-screens.py: the window's number, at a known size, for `screencapture -l`.
            try? await Task.sleep(for: .seconds(1))
            if let window = NSApp.windows.first(where: { $0.identifier?.rawValue.hasPrefix("setup") == true }) {
                window.setContentSize(NSSize(width: 760, height: Double(Preview.number("setupheight") ?? 720)))
                print("setup-window", window.windowNumber)
                fflush(stdout)
            }
        }
    }
}

/// A Setup page: the steps along the top, a title and a line, what the page holds, and its buttons at the bottom.
struct SetupPage<Content: View, Footer: View>: View {
    var step: Int?
    var skipsAllow = false
    let title: String
    var subtitle: String?
    @ViewBuilder var content: Content
    @ViewBuilder var footer: Footer

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let step {
                StepsBar(names: skipsAllow ? ["Questions", "Install", "Done"]
                             : ["Questions", "Install", "Allow", "Done"],
                         current: skipsAllow && step > 1 ? step - 1 : step)
                    .frame(maxWidth: .infinity)
                    .padding(.bottom, 24)
            }
            Text(title).font(.system(size: 28, weight: .bold))
            if let subtitle {
                Text(subtitle).font(.system(size: 15)).foregroundStyle(.secondary).padding(.top, 6)
                    .fixedSize(horizontal: false, vertical: true)
            }
            content.padding(.top, 20).frame(maxHeight: .infinity, alignment: .top)
            HStack(alignment: .top, spacing: 12) { footer }.padding(.top, 16)
        }
        .padding(.horizontal, 40)
        .padding(.top, 8)
        .padding(.bottom, 24)
        .frame(maxWidth: 820)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

extension SetupPage where Footer == EmptyView {
    init(step: Int? = nil, skipsAllow: Bool = false, title: String, subtitle: String? = nil,
         @ViewBuilder content: () -> Content) {
        self.init(step: step, skipsAllow: skipsAllow, title: title, subtitle: subtitle, content: content) {
            EmptyView()
        }
    }
}

/// Where the questions and setup are: done, the one now, and the ones to come.
private struct StepsBar: View {
    let names: [String]
    let current: Int

    var body: some View {
        HStack(spacing: 10) {
            ForEach(Array(names.enumerated()), id: \.offset) { index, name in
                if index > 0 { Image(systemName: "chevron.forward").font(.caption).foregroundStyle(.tertiary) }
                Label {
                    Text(name)
                } icon: {
                    if index < current {
                        Image(systemName: "checkmark.circle.fill").foregroundStyle(.white, .green)
                    } else {
                        Image(systemName: "\(index + 1).circle.fill")
                            .foregroundStyle(.white, index == current ? Color.accentColor : .secondary)
                    }
                }
                .foregroundStyle(index == current ? .primary : .secondary)
            }
        }
        .font(.system(size: 13, weight: .medium))
        .accessibilityElement(children: .combine)
    }
}

/// The two ways: one click, which is the default, and the commands.
private struct SetupChooser: View {
    let choose: (SetupWindow.Page) -> Void

    var body: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 24)
            AppMark()
            Text("Make this Mac your server").font(.system(size: 28, weight: .bold)).padding(.top, 20)
            Text("Best on a Mac that stays on.").font(.system(size: 15)).foregroundStyle(.secondary).padding(.top, 6)
            HStack(alignment: .top, spacing: 16) {
                choice(symbol: "sparkles", title: "Set It Up for Me", isRecommended: true,
                       text: "Prism installs and connects everything. You answer a few questions, type your Mac’s "
                           + "password once and choose Allow a few times. It takes 10 to 15 minutes.") {
                    choose(.questions)
                }
                choice(symbol: "terminal", title: "Show Me the Commands", isRecommended: false,
                       text: "Run setup yourself in Terminal on this Mac, or over ssh into it. This window ticks off each "
                           + "step as it happens.") {
                    choose(.commands)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .padding(.top, 28)
            Text("Needs 10 GB free.")
                .font(.callout).foregroundStyle(.secondary).padding(.top, 18)
            Spacer(minLength: 24)
        }
        .padding(.horizontal, 40)
        .frame(maxWidth: 820)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func choice(symbol: String, title: String, isRecommended: Bool, text: String,
                        action: @escaping () -> Void) -> some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Image(systemName: symbol).font(.title2).foregroundStyle(.tint)
                    Spacer()
                    if isRecommended {
                        Text("Recommended").font(.caption.weight(.semibold)).foregroundStyle(.tint)
                            .padding(.horizontal, 8).padding(.vertical, 3)
                            .background(.tint.opacity(0.12), in: .capsule)
                    }
                }
                Text(title).font(.title3.bold())
                Text(text).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                if isRecommended {
                    Button("Continue", action: action).buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                } else {
                    Button("Show Commands", action: action)
                }
            }
            .controlSize(.large)
            .padding(10)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }
}

/// B1: the media folder, the server's name, the VPN's WireGuard file and TVs on this network, which setup would ask in
/// Terminal.
private struct SetupQuestions: View {
    let back: () -> Void
    let started: () -> Void

    @State private var media: URL?
    @State private var name: String
    @State private var vpn: URL?
    @State private var tvs: Bool
    /// What the server is for, from `Setup.allKinds`: never none.
    @State private var kinds: Set<String>
    /// Which Choose… opened the panel. Kept until the next, as the panel's result comes after it closes.
    @State private var picking = Picking.media
    @State private var isPicking = false
    @State private var isStarting = false
    @State private var failure: String?

    enum Picking { case media, vpn }

    init(back: @escaping () -> Void, started: @escaping () -> Void) {
        (self.back, self.started) = (back, started)
        // The answers given before, for Change Answers.
        let answers = Setup.shared.answers
        _media = State(initialValue: answers["media"].map { URL(filePath: $0) })
        _name = State(initialValue: answers["name"] ?? ProcessInfo.processInfo.environment["MEDIA_MANAGER_MAC_NAME"]
                      ?? SCDynamicStoreCopyComputerName(nil, nil) as String? ?? "")
        _vpn = State(initialValue: answers["vpn"].flatMap {
            FileManager.default.fileExists(atPath: $0) ? URL(filePath: $0) : nil
        })
        _tvs = State(initialValue: Setup.shared.tvs)
        _kinds = State(initialValue: Set(Setup.shared.chosenKinds))
    }

    /// Each kind of media setup offers, as its answers name it and as this page does.
    static let kindNames = [("movies", "Movies"), ("shows", "TV Shows"), ("books", "Books")]

    private func isChosen(_ kind: String) -> Binding<Bool> {
        Binding {
            kinds.contains(kind)
        } set: { isOn in
            if isOn { kinds.insert(kind) } else if kinds.count > 1 { kinds.remove(kind) }
        }
    }

    /// The programs Prism installs for the kinds chosen, beside Prowlarr and the downloads, which every server has.
    private var programs: String {
        let names = ["Jellyfin", "Radarr", "Sonarr", "Seerr", "Bazarr", "Audiobookshelf", "Shelfmark"]
            .filter { Setup.isNeeded($0.lowercased(), by: Array(kinds)) }
        return names.count < 2 ? names.joined() : names.dropLast().joined(separator: ", ") + " and " + names.last!
    }

    /// "movies, books and downloads": the folders Prism makes in the media folder.
    private var folders: String {
        let names = Setup.allKinds.filter(kinds.contains) + ["downloads"]
        return names.dropLast().joined(separator: ", ") + " and " + names.last!
    }

    private var vpnFile: Setup.VPNFile? { vpn.map(Setup.check) }
    private var trimmed: String { name.trimmingCharacters(in: .whitespaces) }

    var body: some View {
        SetupPage(step: 0, title: "A few questions first", subtitle: "Then Prism does the rest.") {
            Form {
                Section {
                    HStack(spacing: 20) {
                        ForEach(Self.kindNames, id: \.0) { kind, name in
                            Toggle(name, isOn: isChosen(kind))
                                .toggleStyle(.checkbox)
                                .disabled(kinds == [kind])
                        }
                        Spacer()
                    }
                } header: {
                    Text("What do you want on this server?")
                } footer: {
                    Text("Prism installs \(programs) for these, and nothing the others need.")
                        .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                Section {
                    HStack(spacing: 12) {
                        let isDrive = media.flatMap(Setup.pane)?.hasSuffix("Volumes") == true
                        Image(systemName: isDrive ? "externaldrive" : "folder")
                            .font(.title2).foregroundStyle(.tint).frame(width: 28)
                        if let media {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(media.lastPathComponent)
                                Text(Self.place(media)).font(.callout).foregroundStyle(.secondary)
                            }
                        } else {
                            Text("No folder chosen").foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Choose…") { pick(.media) }
                    }
                } header: {
                    Text("Where is your media?")
                } footer: {
                    VStack(alignment: .leading, spacing: 6) {
                        if let media, let pane = Setup.pane(media) {
                            Label {
                                let place = pane.hasSuffix("Volumes") ? "This folder is on another drive."
                                    : "This folder is in \(pane.replacing(" Folder", with: ""))."
                                Text(place + " Near the end, macOS asks once for each service to use it. Choose Allow "
                                     + "each time. A folder on this Mac’s own disk, outside Documents, Desktop and "
                                     + "Downloads, needs no asking.")
                            } icon: {
                                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                            }
                        }
                        Text("Prism makes \(folders) folders inside it.")
                            .foregroundStyle(.secondary)
                    }
                    .fixedSize(horizontal: false, vertical: true)
                }
                Section("Name this server") {
                    TextField("Name", text: $name, prompt: Text("Studio")).labelsHidden()
                }
                Section {
                    HStack(spacing: 12) {
                        Image(systemName: "key").font(.title2).foregroundStyle(.tint).frame(width: 28)
                        if let vpn, let vpnFile {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(vpn.lastPathComponent)
                                Self.verdict(vpnFile).font(.callout)
                            }
                            Spacer()
                            Button("Remove") { self.vpn = nil }
                        } else {
                            Text("No file chosen").foregroundStyle(.secondary)
                            Spacer()
                            Button("Choose…") { pick(.vpn) }
                        }
                    }
                } header: {
                    Text("VPN for downloads")
                } footer: {
                    HStack(spacing: 6) {
                        Text("Only downloads use it. Without one, downloads stay off.").foregroundStyle(.secondary)
                        Link("How to get one from Proton VPN",
                             destination: URL(string: "https://protonvpn.com/support/wireguard-configurations")!)
                    }
                }
                Section {
                    // The line under it in the row, as System Settings words a switch, so the page needn't grow.
                    Toggle(isOn: $tvs) {
                        Text("TVs on this home network can connect")
                        Text("Apple TV, Google TV and LG TVs, without Tailscale. Each needs your OK first.")
                    }
                } header: {
                    Text("TVs")
                }
            }
            .setupForm()
        } footer: {
            if let failure {
                Outcome(failure)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                // From setup's step times: Apple's tools and Homebrew, then qBittorrent behind the VPN, take longest.
                Label("Asks for your Mac’s password once. It takes about \(vpn != nil && !Setup.shared.hasHomebrew ? 15 : 10) "
                      + "minutes, and this Mac should stay awake.", systemImage: "lock")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            Button("Back", action: back)
            Button {
                start()
            } label: {
                if isStarting { ProgressView().controlSize(.small) } else { Text("Set Up") }
            }
            .buttonStyle(.borderedProminent)
            .keyboardShortcut(.defaultAction)
            .disabled(media == nil || trimmed.isEmpty || vpnFile == .notWireGuard || isStarting)
        }
        .controlSize(.large)
        .fileImporter(isPresented: $isPicking, allowedContentTypes: picking == .vpn ? [.data] : [.folder],
                      onCompletion: picked)
        .task {
            // tests/setup-screens.py: "pick:vpn:/path" is that Choose… and its panel closing with the file, in the order
            // fileImporter has them: the panel is gone before its result comes.
            guard let word = Preview.word("pick"), let colon = word.firstIndex(of: ":") else { return }
            try? await Task.sleep(for: .seconds(1))
            picking = word[..<colon] == "vpn" ? .vpn : .media
            isPicking = false
            picked(.success(URL(filePath: String(word[word.index(after: colon)...]))))
        }
    }

    private func pick(_ kind: Picking) {
        picking = kind
        isPicking = true
    }

    private func picked(_ result: Result<URL, any Error>) {
        guard case .success(let url) = result else { return }
        failure = nil
        if picking == .vpn {
            vpn = url
        } else if (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true {
            media = url
        } else {
            failure = "“\(url.lastPathComponent)” isn’t a folder. Choose the folder for your media."
        }
    }

    /// "Media Drive › Media", "The whole drive", or the folder's place in the home folder.
    private static func place(_ url: URL) -> String {
        let parts = url.pathComponents
        if parts.count == 3, parts[1] == "Volumes" { return "The whole drive" }
        if parts.count > 3, parts[1] == "Volumes" { return parts.dropFirst(2).joined(separator: " › ") }
        return (url.deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath
    }

    @ViewBuilder private static func verdict(_ file: Setup.VPNFile) -> some View {
        switch file {
        case .forwarding: Outcome("WireGuard, port forwarding on", isDone: true)
        case .wireGuard: Outcome("WireGuard", isDone: true)
        case .notForwarding: Outcome("Port forwarding is off in this file. Downloads need it on.")
        case .notWireGuard:
            Label { Text("This isn’t a WireGuard file.") } icon: { Image(systemName: "xmark.octagon.fill").foregroundStyle(.red) }
        }
    }

    private func start() {
        guard let media else { return }
        isStarting = true
        failure = nil
        Task {
            do {
                try await Setup.shared.start(media: media, name: trimmed, vpn: vpn, tvs: tvs, kinds: Array(kinds))
                started()
            } catch {
                failure = error.localizedDescription
            }
            isStarting = false
        }
    }
}

/// A1 and A2: README's line to paste in Terminal, then each step ticked off from setup's progress file.
private struct SetupCommands: View {
    let since: Date?
    let back: () -> Void
    @State private var setup = Setup.shared

    /// A Terminal run, and not one from before Show Me the Commands was chosen.
    private var isOurs: Bool {
        setup.mode == "terminal" && (since == nil || (setup.started ?? .distantPast) > since!.addingTimeInterval(-5))
    }

    var body: some View {
        if isOurs, setup.ready != nil {
            SetupReady()
        } else {
            SetupPage(title: "Set up with Terminal",
                      subtitle: isOurs ? setup.sentence ?? "Setup is running. Keep Terminal open until it finishes."
                          : "Paste one command. Setup asks its questions there, and this window ticks each step off.") {
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) { steps }
                }
                .scrollBounceBehavior(.basedOnSize)
            } footer: {
                Button("View setup.sh") { Setup.showScript() }.buttonStyle(.link)
                Spacer()
                Button("Back", action: back).controlSize(.large)
            }
        }
    }

    @ViewBuilder private var steps: some View {
        let latest: (String) -> Setup.Event? = { step in isOurs ? setup.latest(step) : nil }
        let brew = setup.hasHomebrew
        TerminalStep(number: 1, state: brew ? .done : .now, title: "Homebrew",
                     line: brew ? nil : "Install it first. Copy this, paste it in Terminal and press Return.") {
            if !brew { CommandBox(command: Setup.homebrewCommand) }
        }
        Divider()
        let running = isOurs
        TerminalStep(number: 2, state: running ? .done : brew ? .now : .todo, title: "Run setup in Terminal",
                     line: running ? setup.started.map { "Started \($0.formatted(.relative(presentation: .named)))." }
                         : "Copy this, open Terminal, paste it and press Return.") {
            if !running && brew {
                CommandBox(command: Setup.command)
                HStack(spacing: 14) {
                    Button("Open Terminal", systemImage: "terminal") {
                        NSWorkspace.shared.open(URL(filePath: "/System/Applications/Utilities/Terminal.app"))
                    }
                    ProgressView().controlSize(.small)
                    Text("Waiting for setup to start…").foregroundStyle(.secondary)
                }
                .padding(.top, 4)
            }
        }
        Divider()
        let questions = latest("questions")
        TerminalStep(number: 3, state: .of(questions), title: "Answer its questions",
                     line: questions?.detail.nonEmpty ?? "Your media folder, a name for this server, your VPN’s "
                         + "WireGuard file, or Return to skip downloads, and whether TVs here use it.")
        Divider()
        let password = latest("password")
        TerminalStep(number: 4, state: .of(password), title: "Type your Mac’s password once",
                     line: password?.state == "asking" ? "Terminal is asking for it."
                         : password?.detail.nonEmpty ?? "For Tailscale, keeping this Mac awake, and the VPN if "
                             + "you give it one.")
        Divider()
        let tailscale = latest("tailscale")
        TerminalStep(number: 5, state: .of(tailscale), title: "Sign in to Tailscale",
                     line: tailscale?.state == "asking" ? "Sign in to Tailscale in your browser."
                         : tailscale?.detail.nonEmpty ?? "Your browser opens by itself.") {
            if tailscale?.state == "asking", let link = tailscale?.link.flatMap(URL.init(string:)) {
                Button("Open Again") { NSWorkspace.shared.open(link) }
            }
        }
        Divider()
        let services = SetupInstall.services.compactMap(latest)
        // The VPN's tunnel comes with the password, before the sign-in: Installing starts once that's done.
        let installing: StepState = services.contains { $0.state == "failed" } ? .failed
            : latest("frontdoor")?.isOver == true ? .done : latest("tailscale")?.isOver != true ? .todo : .now
        let last = services.max { $0.t < $1.t }
        TerminalStep(number: 6, state: installing, title: "Installing",
                     line: last.flatMap { last in
                         let name = SetupInstall.rows.first { $0.steps.contains(last.step) }?.name ?? last.step
                         return last.detail.nonEmpty.map { "\(name): \($0)" }
                     }) {
            if installing == .now && setup.ending == nil { ProgressView(value: setup.progress).padding(.top, 4) }
        }
        Divider()
        let allows = SetupInstall.programs.compactMap { latest("allow." + $0.id) }
        let asking = allows.first { $0.state == "asking" }, refused = allows.first { $0.state == "failed" }
        // Skipped early when the folder needs no asking, but ticked only once the services are in.
        let allow: StepState = refused != nil ? .failed : asking != nil ? .now
            : latest("ready") != nil || latest("allow")?.state == "skipped" && installing == .done ? .done : .todo
        TerminalStep(number: 7, state: allow, title: "Choose Allow when macOS asks",
                     line: refused.map(SetupInstall.refusal)
                         ?? asking.map { "macOS is asking about \($0.listed ?? "a service") now." }
                         ?? "Once for each service that reads your media.") {
            if refused != nil { Button("Open Settings") { SetupInstall.openFilesAndFolders() } }
        }
    }
}

/// One step of the commands, numbered, with what it holds under its line.
private enum StepState {
    case done, now, todo, failed

    static func of(_ event: Setup.Event?) -> StepState {
        switch event?.state {
        case nil: .todo
        case "done"?, "skipped"?: .done
        case "failed"?: .failed
        default: .now
        }
    }
}

private struct TerminalStep<Extra: View>: View {
    let number: Int
    let state: StepState
    let title: String
    let line: String?
    @ViewBuilder var extra: Extra

    var body: some View {
        // A step setup stopped in is one still to do, with nothing it was doing.
        let isStopped = state == .now && Setup.shared.ending != nil
        let state = isStopped ? .todo : state
        HStack(alignment: .top, spacing: 14) {
            Group {
                switch state {
                case .done: Image(systemName: "checkmark.circle.fill").foregroundStyle(.white, .green)
                case .now: Image(systemName: "\(number).circle.fill").foregroundStyle(.white, Color.accentColor)
                case .todo: Image(systemName: "\(number).circle").foregroundStyle(.secondary)
                case .failed: Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.white, .red)
                }
            }
            .font(.system(size: 22))
            VStack(alignment: .leading, spacing: 6) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(state == .todo ? .secondary : .primary)
                    if let line, !isStopped {
                        Text(line).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                }
                if !isStopped { extra }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 12)
    }
}

extension TerminalStep where Extra == EmptyView {
    init(number: Int, state: StepState, title: String, line: String?) {
        self.init(number: number, state: state, title: title, line: line) { EmptyView() }
    }
}

/// A command to paste in Terminal, with Copy.
private struct CommandBox: View {
    let command: String
    @State private var copied = false

    var body: some View {
        HStack(spacing: 12) {
            Text(command).font(.system(.body, design: .monospaced)).textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(command, forType: .string)
                copied = true
                Task {
                    try? await Task.sleep(for: .seconds(2))
                    copied = false
                }
            }
        }
        .padding(12)
        .background(.fill.tertiary, in: .rect(cornerRadius: 10, style: .continuous))
    }
}

extension Optional<String> {
    /// Nil for an empty string too: setup's events carry "" for no detail.
    var nonEmpty: String? { self?.isEmpty == false ? self : nil }
}
