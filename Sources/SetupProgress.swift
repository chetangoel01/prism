import SwiftUI

/// B2 and B3: setup going on as the app started it, one row per program, then macOS asking about the media folder.
struct SetupInstall: View {
    let changeAnswers: () -> Void
    @State private var setup = Setup.shared

    /// B2's rows: the name, and the steps that drive it.
    static let rows: [(name: String, steps: [String])] = [
        ("Apple’s command line tools", ["clt"]), ("Homebrew", ["homebrew", "python"]), ("Tailscale", ["tailscale"]),
        ("VPN tunnel", ["vpn"]), ("Jellyfin", ["jellyfin"]), ("Radarr and Sonarr", ["radarr", "sonarr"]),
        ("Prowlarr", ["prowlarr"]), ("Seerr", ["seerr"]), ("Audiobookshelf", ["audiobookshelf"]),
        ("Shelfmark", ["shelfmark"]), ("qBittorrent", ["qbittorrent"]), ("Bazarr", ["bazarr"]), ("Prism", ["frontdoor"]),
    ]
    /// The steps A2 counts as Installing.
    static let services = ["vpn", "jellyfin", "radarr", "sonarr", "prowlarr", "bazarr", "seerr", "audiobookshelf",
                           "shelfmark", "qbittorrent", "frontdoor"]
    /// Each program macOS asks about the media folder, in the order setup asks.
    static let programs: [(id: String, name: String)] = [
        ("helper", "Prism"), ("jellyfin", "Jellyfin"), ("radarr", "Radarr"), ("sonarr", "Sonarr"),
        ("qbittorrent", "qBittorrent"), ("audiobookshelf", "Audiobookshelf"), ("shelfmark", "Shelfmark"),
        ("bazarr", "Bazarr"),
    ]

    /// The rows of what setup installs for the kinds of media chosen: "Radarr" alone on a server for movies alone.
    private var rows: [(name: String, steps: [String])] {
        let kinds = setup.chosenKinds
        return Self.rows.compactMap { row in
            let steps = row.steps.filter { Setup.isNeeded($0, by: kinds) }
            guard !steps.isEmpty else { return nil }
            return (steps == row.steps ? row.name : steps.map(\.capitalized).joined(separator: " and "), steps)
        }
    }

    private var skipsAllow: Bool { setup.latest("allow")?.state == "skipped" }
    /// allow.helper asks early and the rest near the end, so B3 comes, gives way to B2, and comes back.
    private var isAllowing: Bool { !skipsAllow && setup.current?.step.hasPrefix("allow.") == true }

    var body: some View {
        if setup.ready != nil {
            SetupReady()
        } else if isAllowing {
            allow
        } else {
            install
        }
    }

    private var install: some View {
        SetupPage(step: 1, skipsAllow: skipsAllow, title: "Setting up \(setup.name ?? "this Mac")",
                  subtitle: setup.sentence ?? timeLeft) {
            VStack(alignment: .leading, spacing: 14) {
                if setup.ending == nil { ProgressView(value: setup.progress) }
                if setup.isGoing, let password = setup.latest("password"), password.state == "asking" {
                    Note(symbol: "lock.fill", text: password.detail.nonEmpty ?? "Enter your Mac’s password in the dialog.")
                }
                if setup.isGoing, let tailscale = setup.latest("tailscale"), tailscale.state == "asking" {
                    Note(symbol: "person.badge.key.fill", text: "Sign in to Tailscale in your browser.") {
                        if let link = tailscale.link.flatMap(URL.init(string:)) {
                            Button("Open Again") { NSWorkspace.shared.open(link) }
                        }
                    }
                }
                if setup.isGoing, Self.services.dropFirst().contains(where: { setup.latest($0) != nil }) {
                    Label("As each service starts, macOS shows a notice and lists it in Login Items.", systemImage: "bell")
                        .font(.callout).foregroundStyle(.secondary)
                }
                // Two columns, so every row is in sight in a window of a usual size; in a short one, they scroll as one.
                ScrollView {
                    let rows = rows, half = (rows.count + 1) / 2
                    HStack(alignment: .top, spacing: 12) {
                        ForEach([rows.prefix(half), rows.dropFirst(half)], id: \.first?.name) { column in
                            GroupBox {
                                VStack(alignment: .leading, spacing: 0) {
                                    ForEach(Array(column.enumerated()), id: \.element.name) { index, row in
                                        if index > 0 { Divider() }
                                        self.row(row).padding(.vertical, 7).padding(.horizontal, 4)
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                    }
                                }
                            }
                        }
                    }
                }
                .scrollBounceBehavior(.basedOnSize)
            }
        } footer: {
            SetupFooter(changeAnswers: changeAnswers)
        }
    }

    @ViewBuilder private func row(_ row: (name: String, steps: [String])) -> some View {
        // Homebrew's Python comes after the root step, from setup.sh: until it has an event, Homebrew's own decides,
        // and Python says nothing unless it's installing.
        let steps = row.steps.filter { $0 != "python" || setup.latest($0) != nil }
        let events = steps.compactMap(setup.latest)
        let state = Self.state(events, of: steps.count, ended: setup.ending != nil)
        // No VPN file: the tunnel and qBittorrent are off, not done, unless an earlier run set them up.
        if ["vpn", "qbittorrent"].contains(row.steps[0]), setup.answers["vpn"] == nil,
           setup.latest("qbittorrent")?.state != "done", !events.isEmpty, events.allSatisfy({ $0.state == "skipped" }) {
            StateRow(state: "off", title: row.name, line: "Off: no VPN file, so no downloads.")
        } else {
            // A row setup stopped in says nothing it was doing.
            StateRow(state: state, title: row.name,
                     line: state == "stopped" ? nil : events.filter { $0.step != "python" || $0.detail.nonEmpty != nil }
                        .max { $0.t < $1.t }?.detail.nonEmpty)
        }
    }

    private var allow: some View {
        let kinds = setup.chosenKinds
        let events = Self.programs.filter { Setup.isNeeded($0.id, by: kinds) }
            .map { (program: $0, event: setup.latest("allow." + $0.id)) }
        // In the order macOS asks; the ones still to come after.
        let ordered = events.filter { $0.event != nil }.sorted { $0.event!.t < $1.event!.t }
            + events.filter { $0.event == nil }
        let refused = events.contains { $0.event?.state == "failed" }
        return SetupPage(step: 2, title: "Let each service use \(volume)",
                         subtitle: setup.sentence
                             ?? "macOS asks once for each program that reads your media. Choose Allow each time.") {
            Form {
                ForEach(ordered, id: \.program.id) { program, event in
                    let state = event?.state ?? "waiting"
                    StateRow(state: state == "done" ? "done" : state, title: program.name,
                             line: event.map { event in
                                 switch event.state {
                                 case "done": "Allowed"
                                 // macOS's question names the program as it is on disk, which can differ.
                                 case "asking": event.listed.map { $0 == program.name ? "macOS is asking now." : "macOS is asking now, for “\($0)”." }
                                     ?? "macOS is asking now."
                                 case "failed": Self.refusal(event)
                                 default: event.detail.nonEmpty ?? ""
                                 }
                             }, isAsking: state == "asking")
                }
            }
            .setupForm()
        } footer: {
            SetupFooter(changeAnswers: changeAnswers, opensSettings: refused)
        }
    }

    /// "About 6 minutes left.", and that the window can close.
    private var timeLeft: String {
        let rest = "You can close this window. Setup keeps going, and the menu bar shows it."
        guard let left = setup.left else { return rest }
        let minutes = Int((left / 60).rounded())
        let time = minutes < 1 ? "Less than a minute left." : minutes == 1 ? "About a minute left."
            : "About \(minutes) minutes left."
        return time + " " + rest
    }

    /// The media folder's drive, else the folder.
    private var volume: String {
        guard let media = setup.answers["media"] else { return "your media folder" }
        let parts = URL(filePath: media).pathComponents
        return parts.count > 2 && parts[1] == "Volumes" ? parts[2] : URL(filePath: media).lastPathComponent
    }

    /// Radarr and Sonarr share a row: done when both are, failed when either is.
    private static func state(_ events: [Setup.Event], of steps: Int, ended: Bool) -> String {
        if events.isEmpty { return "waiting" }
        if events.contains(where: { $0.state == "failed" }) { return "failed" }
        if events.allSatisfy(\.isOver) && events.count == steps { return "done" }
        return ended ? "stopped" : "running"
    }

    /// What to turn on, where: the row of a program macOS was told not to allow.
    static func refusal(_ event: Setup.Event) -> String {
        "Turn on \(event.pane ?? "access") for \(event.listed ?? "it") in Privacy & Security, Files & Folders."
    }

    static func openFilesAndFolders() {
        NSWorkspace.shared.open(
            URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_FilesAndFolders")!)
    }
}

extension View {
    /// A grouped form whose sections line up with the page's title.
    func setupForm() -> some View {
        formStyle(.grouped).scrollContentBackground(.hidden).padding(.horizontal, -20).padding(.top, -20)
    }
}

/// One program: done, going, asking, waiting, failed or stopped, with setup's line for it.
private struct StateRow: View {
    let state: String
    let title: String
    let line: String?
    var isAsking = false

    var body: some View {
        HStack(spacing: 12) {
            Group {
                switch state {
                case "done", "skipped": Image(systemName: "checkmark.circle.fill").foregroundStyle(.white, .green)
                case "running": ProgressView().controlSize(.small)
                case "asking": Image(systemName: "hand.raised.circle.fill").foregroundStyle(.white, Color.accentColor)
                case "failed": Image(systemName: "xmark.circle.fill").foregroundStyle(.white, .red)
                case "stopped": Image(systemName: "pause.circle.fill").foregroundStyle(.white, .secondary)
                case "off": Image(systemName: "minus.circle.fill").foregroundStyle(.white, .tertiary)
                default: Image(systemName: "circle").foregroundStyle(.tertiary)
                }
            }
            .font(.system(size: 20))
            .frame(width: 22)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).foregroundStyle(["waiting", "off"].contains(state) ? .secondary : .primary)
                if let line, !line.isEmpty {
                    Text(line).font(.callout).foregroundStyle(isAsking ? Color.accentColor : .secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(.vertical, 1)
        .listRowBackground(isAsking ? Color.accentColor.opacity(0.12) : nil)
    }
}

/// What the person has to do now, above the rows.
private struct Note<Trailing: View>: View {
    let symbol: String
    let text: String
    @ViewBuilder var trailing: Trailing

    var body: some View {
        HStack(spacing: 10) {
            Label(text, systemImage: symbol).font(.system(size: 14, weight: .medium)).foregroundStyle(.tint)
            Spacer()
            trailing
        }
        .padding(12)
        .background(.tint.opacity(0.1), in: .rect(cornerRadius: 10, style: .continuous))
    }
}

extension Note where Trailing == EmptyView {
    init(symbol: String, text: String) { self.init(symbol: symbol, text: text) { EmptyView() } }
}

/// Show Details with the end of setup.log, and Stop, or Carry On or Try Again once setup stopped or failed.
private struct SetupFooter: View {
    let changeAnswers: () -> Void
    /// A program was refused the media folder: where to turn it on.
    var opensSettings = false
    @State private var setup = Setup.shared
    @State private var failure: String?
    @State private var isWorking = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let failure { Outcome(failure).fixedSize(horizontal: false, vertical: true) }
            details
        }
    }

    // The log as wide as the page, with the buttons on Show Details' line.
    private var details: some View {
        DisclosureGroup(isExpanded: $setup.showsDetails) {
            ScrollView {
                Text(setup.logTail.isEmpty ? " " : setup.logTail)
                    .font(.system(size: 11, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(8)
            }
            .defaultScrollAnchor(.bottom)
            // Shorter in a short window, so the rows above keep room.
            .containerRelativeFrame(.vertical) { height, _ in min(140, max(70, height - 560)) }
            .background(.fill.quaternary, in: .rect(cornerRadius: 8))
            .padding(.top, 14)
        } label: {
            // The words open it too, as well as the triangle.
            Button("Show Details") { withAnimation { setup.showsDetails.toggle() } }.buttonStyle(.plain)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(alignment: .topTrailing) {
            HStack(spacing: 12) { buttons }.offset(y: -6)
        }
    }

    private var buttons: some View {
        Group {
            if opensSettings { Button("Open Settings") { SetupInstall.openFilesAndFolders() } }
            switch setup.ending {
            case .failed?:
                // A program macOS was told not to allow needs its setting, not other answers.
                if !opensSettings { Button("Change Answers", action: changeAnswers) }
                Button("Try Again", action: carryOn).buttonStyle(.borderedProminent).disabled(isWorking)
            case .stopped?, .interrupted?:
                Button("Change Answers", action: changeAnswers)
                Button("Carry On", action: carryOn).buttonStyle(.borderedProminent).disabled(isWorking)
            default:
                Button(setup.isStopping ? "Stopping…" : "Stop") { setup.stop() }.disabled(!setup.canStop)
                    .help(setup.canStop || setup.isStopping ? "" : "Setup can stop once the steps that need your password are done.")
            }
        }
        .controlSize(.large)
    }

    private func carryOn() {
        isWorking = true
        failure = nil
        Task {
            do { try await setup.carryOn() } catch { failure = error.localizedDescription }
            isWorking = false
        }
    }
}

/// B4: the server is ready. A code for the first iPhone or iPad, from the helper's `pairingCode` as Settings › Devices
/// has it, new when one is used or ten minutes pass; and what's left for the person.
struct SetupReady: View {
    @State private var setup = Setup.shared
    @State private var code: PairingCode?
    /// Why there is no code, as the server said it.
    @State private var codeFailure: String?
    @State private var password: String?
    /// Its name in the Keychain.
    @State private var passwordName = "Prism"
    @State private var isPickingVPN = false
    @State private var vpnFailure: String?

    var body: some View {
        SetupPage(step: 4, skipsAllow: setup.latest("allow")?.state == "skipped",
                  title: "\(setup.name ?? "Your server") is ready", subtitle: "Add your other devices.") {
            HStack(alignment: .top, spacing: 32) {
                VStack(alignment: .leading, spacing: 16) {
                    device("iphone", "iPhone or iPad", "Scan this code with its Camera.")
                    device("laptopcomputer", "Another Mac", "Open Prism there and choose Connect.")
                    let todo = setup.ready?.todo ?? []
                    if !todo.isEmpty {
                        GroupBox {
                            VStack(spacing: 0) {
                                ForEach(Array(todo.enumerated()), id: \.element) { index, item in
                                    if index > 0 { Divider() }
                                    row(item)
                                }
                            }
                        } label: {
                            Text("Left for you").font(.headline)
                        }
                        .padding(.top, 8)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                GroupBox {
                    VStack(spacing: 10) {
                        if let code, let image = PairingCode.qr(code.link) {
                            Image(nsImage: image).interpolation(.none).resizable()
                                .frame(width: 168, height: 168)
                                .padding(10)
                                .background(.white, in: .rect(cornerRadius: 10))
                                .accessibilityLabel("Pairing code")
                            Text(code.code).font(.system(size: 20, weight: .semibold, design: .monospaced))
                                .textSelection(.enabled)
                        } else {
                            ProgressView().frame(width: 188, height: codeFailure == nil ? 188 : 150)
                            if let codeFailure {
                                Text(codeFailure).font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        Text("Add an iPhone or iPad").font(.headline)
                    }
                    .padding(12)
                }
                .frame(width: 236)
            }
        }
        .task { await keepCode() }
        .task { passwordName = await Setup.passwordName() }
    }

    private func device(_ symbol: String, _ title: String, _ line: String) -> some View {
        Label {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                Text(line).foregroundStyle(.secondary)
            }
        } icon: {
            Image(systemName: symbol).foregroundStyle(.tint)
        }
        .font(.system(size: 14))
    }

    @ViewBuilder private func row(_ item: Setup.Event.Todo) -> some View {
        switch item.id {
        case "indexer":
            todo("magnifyingglass", "Add a search site in Prowlarr",
                 "Downloads find nothing until it has one. If Prowlarr can’t add one, Check a Site in Server Details says why.") {
                if let url = item.url.flatMap(URL.init(string:)) {
                    Button("Open Prowlarr") { NSWorkspace.shared.open(url) }
                }
            }
        case "password":
            todo("key", "One password for every service’s page", password ?? "Saved in your Keychain as \(passwordName).",
                 isSecret: password != nil) {
                if password == nil {
                    Button("Show") { Task { password = await Setup.password() } }
                } else {
                    Button("Hide") { password = nil }
                }
            }
        case "vpn":
            todo("lock.shield", "Downloads are off", vpnFailure ?? "Choose your VPN’s WireGuard file to turn them on.") {
                Button("Choose VPN File…") { isPickingVPN = true }
                    .fileImporter(isPresented: $isPickingVPN, allowedContentTypes: [.data]) { result in
                        guard case .success(let vpn) = result else { return }
                        addVPN(vpn)
                    }
            }
        case "autologin":
            todo("person.badge.clock", "Turn on automatic login",
                 "So the server comes back by itself after a power cut. It’s in Users & Groups.") {
                Button("Open Settings") {
                    NSWorkspace.shared.open(
                        URL(string: "x-apple.systempreferences:com.apple.Users-Groups-Settings.extension")!)
                }
            }
        case "filevault":
            todo("lock.laptopcomputer", "FileVault is on",
                 "So after a restart the server waits until someone logs in. With FileVault off, automatic login "
                 + "brings it back by itself. It’s in Privacy & Security.") {
                Button("Open Settings") {
                    NSWorkspace.shared.open(
                        URL(string: "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension")!)
                }
            }
        default:
            EmptyView()
        }
    }

    private func todo<Action: View>(_ symbol: String, _ title: String, _ line: String, isSecret: Bool = false,
                                    @ViewBuilder action: () -> Action) -> some View {
        HStack(spacing: 12) {
            Image(systemName: symbol).font(.title3).foregroundStyle(.tint).frame(width: 26)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                Text(line).font(isSecret ? .body.monospaced() : .callout)
                    .foregroundStyle(isSecret ? .primary : .secondary)
                    .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            action()
        }
        .padding(.vertical, 8)
        .padding(.horizontal, 4)
    }

    /// Setup again with the file, which carries on and does only the VPN: the window follows that run.
    private func addVPN(_ vpn: URL) {
        vpnFailure = nil
        guard Setup.check(vpn: vpn) != .notWireGuard else {
            vpnFailure = "“\(vpn.lastPathComponent)” isn’t a WireGuard file. Choose the one from your VPN."
            return
        }
        Task {
            do { try await setup.addVPN(vpn) } catch { vpnFailure = error.localizedDescription }
        }
    }

    /// A code at once, then a new one when it runs out or the list of devices grows, as a device used it.
    private func keepCode() async {
        if !Reach.shared.isOnline { await Reach.shared.check() }
        var known: Int?
        while !Task.isCancelled {
            let devices: Devices? = try? await Helper.call("devices")
            let count = devices?.devices.count
            if code == nil || Date.now.timeIntervalSince1970 > code!.expires || (known != nil && count ?? 0 > known!) {
                // One that ran out or was used goes, whether or not another comes.
                do { (code, codeFailure) = (try await Helper.call("pairingCode"), nil) } catch { (code, codeFailure) = (nil, error.localizedDescription) }
            }
            known = count ?? known
            try? await Task.sleep(for: .seconds(5))
        }
    }
}
