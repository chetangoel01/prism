import SwiftUI

/// The helper's `services` reply. Ids and health stay strings, so a new value never fails to decode.
nonisolated struct ServiceStatus: Codable {
    struct Service: Codable, Identifiable, Hashable {
        let id: String
        /// Empty when its source did not answer.
        let running: Bool?
        /// healthy, unhealthy or starting. Empty for a part without a health check.
        let health: String?
        let started: Double?
        let restarting: Bool
        let problem: String?
        let canRestart: Bool
    }
    struct Indexer: Codable, Identifiable, Hashable {
        let name: String
        let enabled: Bool
        /// Set while Prowlarr has it off after failures.
        let disabledUntil: Double?
        /// Prowlarr reaches it through the server's VPN. Nil from a server before release 15.
        let vpn: Bool?
        var id: String { name }
        var isFailing: Bool { enabled && disabledUntil != nil }
    }
    /// Something setup left to do, or that went missing since: the part, its state in a few words, a sentence, and the
    /// button that puts it right (`fix`: prowlarr, sync, vpn or repair). Strings, so a new one never fails to decode.
    struct Missing: Codable, Identifiable, Hashable {
        let id, fix, name, state, words: String
        var symbol: String {
            switch fix {
            case "prowlarr", "sync": "magnifyingglass"
            case "vpn": id == "forwarding" ? "arrow.left.arrow.right" : "lock.shield"
            default: id == "site-vpn" ? "lock.shield" : id.hasPrefix("link") ? "link" : "arrow.down.circle"
            }
        }
    }
    let docker, stackOff: Bool
    let services: [Service]
    /// Empty when Prowlarr did not answer.
    let indexers: [Indexer]?
    /// Nil from a helper older than release 12.
    var missing: [Missing]?
}

/// What each part does, its product, its symbol and what stops while it restarts. An id it does not know still shows.
struct Part {
    let name, product, symbol: String
    var whileRestarting = ""

    static func named(_ id: String) -> Part {
        switch id {
        case "gluetun": Part(name: "VPN", product: "Gluetun", symbol: "lock.shield")
        case "qbittorrent": Part(name: "Downloads", product: "qBittorrent", symbol: "arrow.down.circle")
        case "radarr": Part(name: "Movies", product: "Radarr", symbol: "film",
                            whileRestarting: "Movie searches and imports stop while Radarr restarts.")
        case "sonarr": Part(name: "TV Shows", product: "Sonarr", symbol: "tv",
                            whileRestarting: "Show searches and imports stop while Sonarr restarts.")
        case "prowlarr": Part(name: "Indexers", product: "Prowlarr", symbol: "magnifyingglass",
                              whileRestarting: "Searches for movies, shows and ebooks stop while Prowlarr restarts.")
        case "byparr": Part(name: "Cloudflare Bypass", product: "Byparr", symbol: "shield.lefthalf.filled",
                            whileRestarting: "Searches on indexers behind Cloudflare fail while Byparr restarts.")
        case "seerr": Part(name: "Requests", product: "Seerr", symbol: "plus.magnifyingglass",
                           whileRestarting: "Requests stop working while Seerr restarts.")
        case "port-sync": Part(name: "Port Forwarding", product: "port-sync", symbol: "arrow.left.arrow.right")
        case "shelfmark": Part(name: "Books", product: "Shelfmark", symbol: "books.vertical",
                               whileRestarting: "Book searches and downloads stop while Shelfmark restarts.")
        case "audiobookshelf": Part(name: "Book Library", product: "Audiobookshelf", symbol: "headphones",
                                    whileRestarting: "Anyone listening or reading is cut off while Audiobookshelf restarts.")
        case "jellyfin": Part(name: "Streaming", product: "Jellyfin", symbol: "play.tv")
        case "bazarr": Part(name: "Subtitles", product: "Bazarr", symbol: "captions.bubble",
                            whileRestarting: "Subtitle searches stop while Bazarr restarts.")
        case "selector": Part(name: "Source Selection", product: "Media selector", symbol: "sparkle.magnifyingglass")
        case "vpn-proxy": Part(name: "VPN for Search Sites", product: "Prism", symbol: "lock.shield")
        default: Part(name: id, product: "", symbol: "shippingbox")
        }
    }
}

/// The stack's parts and the indexers, as sections of Server Details' form.
struct ServiceSections: View {
    /// Brings the part Home's row asked for into view (`Store.serverFocus`).
    let scroller: ScrollViewProxy
    @Environment(Store.self) private var store
    @State private var status: ServiceStatus?
    @State private var failure: String?
    @State private var confirming: ServiceStatus.Service?
    /// The part a restart was asked for, until it is back.
    @State private var restarting: String?
    @State private var isSending = false
    @State private var isSyncing = false
    @State private var isRepairing = false
    @State private var isPickingVPN = false
    @State private var isChangingKinds = false
    /// The site Check a Site opens with: "" for one to type, else a Prowlarr site's name.
    @State private var checking: CheckedSite?

    /// Setup runs on the server's own Mac, so only there can Repair, a VPN file or Prowlarr's page be had.
    private var isServerMac: Bool { Connection.shared.isLocal || Preview.word("servermac") != nil }

    /// Gray, and nothing to restart, while this screen's last read failed, so old states never look current.
    /// Not the downloads list's failure: that fails whenever qBittorrent is down, which this screen shows.
    private var isOld: Bool { failure != nil }

    var body: some View {
        Group {
            if let status {
                if let missing = status.missing, !missing.isEmpty {
                    Section {
                        ForEach(missing) { lack($0) }
                    } header: {
                        Text("What’s Missing")
                    } footer: {
                        if !isServerMac, missing.contains(where: { $0.fix != "sync" }) {
                            Text("Repair and the VPN file are in Server Details on the server’s own Mac.")
                        }
                    }
                }
                if isServerMac { setup(status) }
                Section("Services") {
                    summary(status)
                    if let failure, store.serverNow == .answering { Outcome(failure) }
                    ForEach(status.services) { row($0, docker: status.docker).id($0.id) }
                }
                Section("Indexers") {
                    if let indexers = status.indexers {
                        ForEach(indexers) { indexer($0) }
                        if indexers.isEmpty { Text("No indexers").foregroundStyle(.secondary) }
                    } else {
                        Outcome("Prowlarr isn’t answering.")
                    }
                    HStack {
                        Text("Prowlarr can’t reach a site?").foregroundStyle(.secondary)
                        Spacer()
                        Button("Check a Site…") { checking = CheckedSite(indexer: "") }
                    }
                    .id("indexers")
                }
            } else {
                Section("Services") {
                    if let failure { Outcome(failure) } else { ProgressView().controlSize(.small).frame(maxWidth: .infinity) }
                }
            }
        }
        .whileOnShow(id: "\(store.reloads) \(restarting ?? "")") {
            while !Task.isCancelled {
                if status == nil || Store.isOnShow { await load() }
                try? await Task.sleep(for: .seconds(restarting == nil ? 15 : 3))
            }
        }
        .onChange(of: store.serverFocus, initial: true) { focus() }
        .onChange(of: status == nil) { focus() }
        .confirmationDialog("Restart \(Part.named(confirming?.id ?? "").name)?", item: $confirming) { service in
            Button("Restart") { restart(service) }
        } message: { service in
            Text(Part.named(service.id).whileRestarting)
        }
        .confirmationDialog("Run Setup Again?", isPresented: $isRepairing) {
            Button("Repair") { repair() }
        } message: {
            Text("Setup checks every part of the server and puts back what’s missing, with the answers it was given. "
                 + "Your library, requests and settings stay. Parts restart while it runs.")
        }
        .fileImporter(isPresented: $isPickingVPN, allowedContentTypes: [.data]) { result in
            if case .success(let vpn) = result { useVPN(vpn) }
        }
        .sheet(item: $checking) { SiteCheckSheet(indexer: $0.indexer) { Task { await load() } } }
        .sheet(isPresented: $isChangingKinds) { KindsSheet() }
        .onAppear { if Preview.word("kinds") != nil { isChangingKinds = true } }
    }

    // What's missing, and setup again

    private func lack(_ missing: ServiceStatus.Missing) -> some View {
        HStack(spacing: 10) {
            Image(systemName: missing.symbol).foregroundStyle(.secondary).frame(width: 22)
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(missing.name)
                    Text(missing.state).font(.callout).foregroundStyle(isOld ? Color.secondary : Look.amber)
                }
                Text(missing.words).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 12)
            switch missing.fix {
            case "sync":
                if isSyncing { ProgressView().controlSize(.small) }
                Button("Sync Again", action: syncAgain).disabled(isOld || isSyncing)
            case "prowlarr" where isServerMac:
                Button("Open Prowlarr") { NSWorkspace.shared.open(URL(string: "http://127.0.0.1:9696")!) }
            case "vpn" where isServerMac:
                Button("Choose VPN File…") { isPickingVPN = true }.disabled(Setup.shared.isGoing)
            case "repair" where isServerMac:
                Button("Repair…") { isRepairing = true }.disabled(Setup.shared.isGoing)
            default:
                EmptyView()
            }
        }
        .accessibilityElement(children: .combine)
    }

    /// On the server's Mac: what the server is for, setup again, which mends what it finds missing, and another VPN file
    /// at any time, as to one with port forwarding.
    private func setup(_ status: ServiceStatus) -> some View {
        Section {
            if Setup.shared.hasAnswers {
                HStack(spacing: 10) {
                    Image(systemName: "rectangle.stack").foregroundStyle(.secondary).frame(width: 22)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Kinds of Media")
                        Text(Setup.named(Setup.shared.chosenKinds))
                            .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 12)
                    Button("Change…") { isChangingKinds = true }.disabled(Setup.shared.isGoing)
                }
            }
            HStack(spacing: 10) {
                Image(systemName: "wrench.and.screwdriver").foregroundStyle(.secondary).frame(width: 22)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Repair")
                    Text("Runs setup again with its answers, and puts back anything missing.")
                        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 12)
                Button("Repair…") { isRepairing = true }.disabled(Setup.shared.isGoing)
            }
            HStack(spacing: 10) {
                Image(systemName: "lock.shield").foregroundStyle(.secondary).frame(width: 22)
                VStack(alignment: .leading, spacing: 2) {
                    Text("VPN File")
                    Text(ServerParts.shared.has("vpn") ? "Another WireGuard file from your VPN, such as one with port forwarding."
                         : "Your VPN’s WireGuard file turns downloads on.")
                        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 12)
                Button(ServerParts.shared.has("vpn") ? "Change VPN File…" : "Choose VPN File…") { isPickingVPN = true }
                    .disabled(Setup.shared.isGoing)
            }
        } header: {
            Text("Setup")
        }
    }

    private func syncAgain() {
        isSyncing = true
        Task {
            do { show(try await Helper.call("syncSites", timeout: 90)) } catch { store.alert = changeProblem(error) }
            isSyncing = false
        }
    }

    /// Setup's window follows the run, as it does a first one.
    private func repair() {
        Task {
            do {
                try await Setup.shared.repair()
                Setup.shared.show?()
            } catch {
                store.alert = error.localizedDescription
            }
        }
    }

    private func useVPN(_ vpn: URL) {
        let found = Setup.check(vpn: vpn)
        guard found != .notWireGuard else {
            store.alert = "“\(vpn.lastPathComponent)” isn’t a WireGuard file. Choose the one from your VPN."
            return
        }
        Task {
            do {
                try await Setup.shared.addVPN(vpn)
                Setup.shared.show?()
            } catch {
                store.alert = error.localizedDescription
            }
        }
    }

    // The answer at a glance

    private func needsAttention(_ status: ServiceStatus) -> [String] {
        status.services.filter { $0.problem != nil && $0.id != restarting }.map { Part.named($0.id).name }
            + (status.indexers ?? []).filter(\.isFailing).map(\.name)
    }

    private func summary(_ status: ServiceStatus) -> some View {
        let names = needsAttention(status)
        let stopped = status.services.contains { $0.running == false && $0.problem != nil }
        let (symbol, tint, title): (String, Color, String) =
            status.stackOff ? ("power.circle.fill", .secondary, "Media Stack Is Off")
            : !status.docker ? ("xmark.octagon.fill", .red, ServerState.dockerDown.title)
            : names.isEmpty ? ("checkmark.circle.fill", .green, "All Running")
            : ("exclamationmark.triangle.fill", stopped ? .red : .orange,
               names.count == 1 ? "1 Needs Attention" : "\(names.count) Need Attention")
        return HStack(spacing: 12) {
            ZStack {
                Circle().fill((isOld ? Color.secondary : tint).opacity(0.15))
                Image(systemName: symbol).font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(isOld ? Color.secondary : tint)
            }
            .frame(width: 40, height: 40)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.title3.weight(.semibold))
                if !names.isEmpty { Text(names.formatted(.list(type: .and))).foregroundStyle(.secondary) }
            }
            .contentTransition(.opacity)
        }
        .padding(.vertical, 4)
        .animation(Motion.appear, value: title)
        .accessibilityElement(children: .combine)
    }

    // Rows

    private func row(_ service: ServiceStatus.Service, docker: Bool) -> some View {
        let part = Part.named(service.id)
        let isRestarting = service.restarting || service.id == restarting
        let (state, tint): (String, Color) =
            isRestarting ? ("Restarting", .secondary)
            : service.running == nil ? ("Unknown", .secondary)
            : service.running == false ? ("Stopped", .red)
            : service.health == "starting" ? ("Starting", .secondary)
            : service.problem != nil ? ("Running", .orange)
            : ("Running", .green)
        // The second line only when it says more than the state does.
        let reason = isRestarting ? nil : service.problem.flatMap { ["Stopped", "Not running"].contains($0) ? nil : $0 }
        return HStack(spacing: 10) {
            Image(systemName: part.symbol)
                .foregroundStyle(.secondary)
                .frame(width: 22)
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(part.name)
                    if !part.product.isEmpty { Text(part.product).font(.callout).foregroundStyle(.secondary) }
                }
                if let reason {
                    Text(reason).font(.callout).foregroundStyle(isOld ? Color.secondary : tint)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 12)
            stateLabel(state, tint: tint, isBusy: isRestarting || state == "Starting", since: service)
            if service.canRestart || service.id == restarting {
                Button { confirming = service } label: {
                    Image(systemName: "arrow.clockwise").frame(width: 20, height: 20).contentShape(.rect)
                }
                .buttonStyle(.borderless)
                .disabled(isOld || isSending || restarting != nil || !service.canRestart)
                .help("Restart \(part.name)…")
                .accessibilityLabel("Restart \(part.name)")
            }  else {
                Color.clear.frame(width: 20, height: 20)     // Keeps the states in one column.
            }
        }
        .contextMenu {
            if service.canRestart {
                Button("Restart \(part.name)…") { confirming = service }
                    .disabled(isOld || isSending || restarting != nil)
            }
        }
        .accessibilityElement(children: .combine)
    }

    /// The state, with a dot in its colour. A part started within the hour says when: a restart nobody asked for.
    private func stateLabel(_ state: String, tint: Color, isBusy: Bool, since service: ServiceStatus.Service) -> some View {
        let started = service.started.map { Date(timeIntervalSince1970: $0) }
        let recent = state == "Running" && (started?.timeIntervalSinceNow ?? -.infinity) > -3600
        return HStack(spacing: 6) {
            Text(recent ? "Started \(started!.formatted(.relative(presentation: .named)))" : state)
                .foregroundStyle(.secondary)
                .monospacedDigit()
            if isBusy {
                ProgressView().controlSize(.mini)
            } else {
                Circle().fill(isOld ? Color.secondary : tint).frame(width: 8, height: 8)
            }
        }
        .frame(minWidth: 12)
    }

    private func indexer(_ indexer: ServiceStatus.Indexer) -> some View {
        indexerRow(indexer).contextMenu {
            Button("Check This Site…") { checking = CheckedSite(indexer: indexer.name) }
        }
    }

    private func indexerRow(_ indexer: ServiceStatus.Indexer) -> some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(indexer.name).foregroundStyle(indexer.enabled ? .primary : .secondary)
                if indexer.isFailing, let until = indexer.disabledUntil {
                    Text("Off after failures until \(Date(timeIntervalSince1970: until).formatted(date: .omitted, time: .shortened))")
                        .font(.callout)
                        .foregroundStyle(isOld ? Color.secondary : Look.amber)
                }
                if indexer.vpn == true {
                    Text("Through the VPN").font(.callout).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 12)
            HStack(spacing: 6) {
                Text(indexer.isFailing ? "Failing" : indexer.enabled ? "On" : "Off").foregroundStyle(.secondary)
                // Off on purpose has no dot: nothing is wrong with it.
                Circle().fill(isOld ? Color.secondary : indexer.isFailing ? .orange : .green)
                    .frame(width: 8, height: 8)
                    .opacity(indexer.enabled ? 1 : 0)
            }
            Color.clear.frame(width: 20, height: 20)     // In line with the services' restart buttons.
        }
        .accessibilityElement(children: .combine)
    }

    // Reading and restarting

    private func load() async {
        do {
            let new: ServiceStatus = try await Helper.call("services")
            let isFirst = status == nil
            show(new)
            failure = nil
            if isFirst, Preview.word("scroll") == "end" {     // For tests/screens: the indexers, at the end.
                DispatchQueue.main.async { scroller.scrollTo("indexers", anchor: .bottom) }
            }
            if confirming == nil, let id = Preview.word("confirm") {     // For tests/screens.
                confirming = new.services.first { $0.id == id }
            }
            // For tests/screens: "check:TV+Tracker" checks that site, "check:" opens Check a Site to type one.
            if checking == nil, let site = Preview.word("check") {
                checking = CheckedSite(indexer: site.replacingOccurrences(of: "+", with: " "))
            }
        } catch {
            failure = error.localizedDescription
        }
    }

    /// Once its row is there, after this pass lays it out.
    private func focus() {
        guard let id = store.serverFocus, let status else { return }
        store.serverFocus = nil
        guard status.services.contains(where: { $0.id == id }) else { return }
        DispatchQueue.main.async { withAnimation(Motion.layout) { scroller.scrollTo(id, anchor: .center) } }
    }

    private func show(_ new: ServiceStatus) {
        if status == nil, let id = Preview.word("restarting") { restarting = id }     // For tests/screens.
        status = new
        store.services = new     // Home's Needs Attention says the same.
        // Back once it is running and no longer starting.
        if let id = restarting, let row = new.services.first(where: { $0.id == id }),
           !isSending, row.running == true, row.health != "starting", !row.restarting, Preview.word("restarting") == nil {
            restarting = nil
        }
    }

    private func restart(_ service: ServiceStatus.Service) {
        isSending = true
        restarting = service.id
        Task {
            do {
                show(try await Helper.call("restart", ["service": service.id], timeout: 150))
            } catch {
                store.alert = changeProblem(error)
                restarting = nil
            }
            isSending = false
        }
    }
}

/// What Check a Site opens with.
struct CheckedSite: Identifiable {
    /// A Prowlarr site's name, checked at once at the address Prowlarr has, or "" for one to type.
    let indexer: String
    var id: String { indexer }
}

/// Check a Site: the server reaches for a search site from its own network, step by step, and says why Prowlarr can't,
/// where Prowlarr's own test calls every failure a DNS or SSL problem.
/// Kinds of Media's Change… on the server's Mac: setup's first question again, with what the server is for ticked.
/// Change runs setup again, as Repair does, and its window follows the run.
struct KindsSheet: View {
    @Environment(\.dismiss) private var dismiss
    private let before = Set(Setup.shared.chosenKinds)
    /// Never none. tests/screens.py's kinds:movies,shows ticks those.
    @State private var kinds = Set(Preview.word("kinds").map { $0.split(separator: ",").map(String.init) }
                                   ?? Setup.shared.chosenKinds)
    @State private var isStarting = false
    @State private var failure: String?

    private func isChosen(_ kind: String) -> Binding<Bool> {
        Binding {
            kinds.contains(kind)
        } set: { isOn in
            if isOn { kinds.insert(kind) } else if kinds.count > 1 { kinds.remove(kind) }
        }
    }

    /// The kinds unticked: what setup stops, and keeps.
    private var leftOut: [String] { Setup.allKinds.filter { before.contains($0) && !kinds.contains($0) } }
    private var added: [String] { Setup.allKinds.filter { kinds.contains($0) && !before.contains($0) } }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Kinds of Media").font(.title2.weight(.semibold))
            Text("What do you want on this server?")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 20) {
                ForEach(Setup.kindNames, id: \.0) { kind, name in
                    Toggle(name, isOn: isChosen(kind))
                        .toggleStyle(.checkbox)
                        .disabled(kinds == [kind])
                }
            }
            VStack(alignment: .leading, spacing: 8) {
                Text("Prism installs \(Setup.programs(for: Array(kinds))) for these, and nothing the others need.")
                if !added.isEmpty {
                    Text("Setup runs again and adds what \(Setup.inWords(added)) need, which takes a few minutes.")
                }
                if !leftOut.isEmpty {
                    let words = Setup.inWords(leftOut)
                    Text("Prism stops the services only \(words) needed and hides \(words) in the apps. Your \(words), "
                         + "their settings and programs stay, so ticking \(Setup.named(leftOut)) again brings it all "
                         + "back as it was.")
                }
            }
            .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if let failure { Outcome(failure).fixedSize(horizontal: false, vertical: true) }
            HStack {
                if isStarting { ProgressView().controlSize(.small) }
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Change") { change() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(kinds == before || isStarting || Setup.shared.isGoing)
            }
        }
        .padding(20)
        .frame(width: 460)
    }

    private func change() {
        (isStarting, failure) = (true, nil)
        Task {
            do {
                try await Setup.shared.change(kinds: Setup.allKinds.filter(kinds.contains))
                dismiss()
                Setup.shared.show?()
            } catch {
                (isStarting, failure) = (false, error.localizedDescription)
            }
        }
    }
}

struct SiteCheckSheet: View {
    let indexer: String
    /// After the site goes through the VPN, or back off it, so Server Details reads it again.
    var changed: () -> Void = {}
    @Environment(\.dismiss) private var dismiss
    @State private var address = ""
    @State private var found: SiteCheck?
    @State private var failure: String?
    @State private var isChecking = false
    /// On or off, while the server makes that change.
    @State private var switching: Bool?
    /// What the last change did.
    @State private var switched: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(indexer.isEmpty ? "Check a Site" : "Check \(indexer)").font(.title2.weight(.semibold))
            Text("The server reaches for the site from its own network, as Prowlarr does, and says what stops it.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if indexer.isEmpty {
                HStack {
                    TextField("Address", text: $address, prompt: Text("example.org"))
                        .textFieldStyle(.roundedBorder)
                        .onSubmit { check() }
                    Button("Check") { check() }
                        .disabled(address.trimmingCharacters(in: .whitespaces).isEmpty || isChecking || switching != nil)
                }
            }
            if let switching {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(switching ? "Trying it through the VPN…" : "Putting it back on the server’s own connection…")
                        .foregroundStyle(.secondary)
                }
            } else if isChecking {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Checking…").foregroundStyle(.secondary)
                }
            }
            if let switched { Outcome(switched, isDone: true).fixedSize(horizontal: false, vertical: true) }
            if let failure { Outcome(failure).fixedSize(horizontal: false, vertical: true) }
            if let found {
                Outcome(found.words, isDone: found.isFine).fixedSize(horizontal: false, vertical: true)
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(found.steps) { step in
                        Label {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(step.name)
                                Text(step.words).font(.callout).foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        } icon: {
                            Image(systemName: step.ok ? "checkmark.circle.fill" : "xmark.circle.fill")
                                .foregroundStyle(step.ok ? .green : .red)
                        }
                    }
                }
                .padding(.leading, 4)
            }
            HStack {
                if let vpn = found?.vpn, vpn.can, vpn.on || vpn.offer, vpn.site != nil || switched == nil {
                    Button(vpn.on ? "Stop Using the VPN" : vpn.site == nil ? "Add the VPN Tag to Prowlarr"
                                                                           : "Use the VPN for This Site") {
                        use(!vpn.on, for: vpn.site ?? "")
                    }
                    .disabled(switching != nil || isChecking)
                }
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 460)
        .task { if !indexer.isEmpty { check() } }
    }

    /// After a change, what it did stays up until the check says the same.
    private func check(afterChange: Bool = false) {
        guard !isChecking else { return }
        (isChecking, failure, found) = (true, nil, nil)
        if !afterChange { switched = nil }
        Task {
            do {
                found = try await Helper.call("checkSite", ["address": indexer.isEmpty ? address : "", "indexer": indexer],
                                              timeout: 60)
                if afterChange { switched = nil }
            } catch {
                failure = error.localizedDescription
            }
            isChecking = false
        }
    }

    /// The site through the VPN, kept only once Prowlarr's test passes that way, or back off it; then checked again.
    /// With no site, Prowlarr is given the VPN's tag, to add one with.
    private func use(_ on: Bool, for site: String) {
        guard switching == nil else { return }
        (switching, switched, failure) = (on, nil, nil)
        Task {
            do {
                let done: SiteVPN = try await Helper.call("siteVPN", ["indexer": site, "on": on], timeout: 120)
                switched = done.words
                changed()
                switching = nil
                if !site.isEmpty { check(afterChange: true) }
            } catch {
                failure = error.localizedDescription
                switching = nil
            }
        }
    }
}
