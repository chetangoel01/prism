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
        var id: String { name }
        var isFailing: Bool { enabled && disabledUntil != nil }
    }
    let docker, stackOff: Bool
    let services: [Service]
    /// Empty when Prowlarr did not answer.
    let indexers: [Indexer]?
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

    /// Gray, and nothing to restart, while this screen's last read failed, so old states never look current.
    /// Not the downloads list's failure: that fails whenever qBittorrent is down, which this screen shows.
    private var isOld: Bool { failure != nil }

    var body: some View {
        Group {
            if let status {
                Section("Services") {
                    summary(status)
                    if let failure, store.server == .answering { Warning(text: failure) }
                    ForEach(status.services) { row($0, docker: status.docker).id($0.id) }
                }
                Section("Indexers") {
                    if let indexers = status.indexers {
                        ForEach(indexers) { indexer($0) }
                        if indexers.isEmpty { Text("No indexers").foregroundStyle(.secondary) }
                    } else {
                        Warning(text: "Prowlarr isn’t answering.")
                    }
                }
            } else {
                Section("Services") {
                    if let failure { Warning(text: failure) } else { ProgressView().controlSize(.small).frame(maxWidth: .infinity) }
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
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(indexer.name).foregroundStyle(indexer.enabled ? .primary : .secondary)
                if indexer.isFailing, let until = indexer.disabledUntil {
                    Text("Off after failures until \(Date(timeIntervalSince1970: until).formatted(date: .omitted, time: .shortened))")
                        .font(.callout)
                        .foregroundStyle(isOld ? Color.secondary : Look.amber)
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
            show(new)
            failure = nil
            if confirming == nil, let id = Preview.word("confirm") {     // For tests/screens.
                confirming = new.services.first { $0.id == id }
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

private struct Warning: View {
    let text: String

    var body: some View {
        Label(text, systemImage: "exclamationmark.triangle.fill").symbolRenderingMode(.multicolor)
    }
}
