import SwiftUI

/// The server's own settings, the same on every device: its VPN, how it downloads and when finished downloads leave the
/// list, its services and its name. Parts the server lacks leave theirs out: no VPN, no downloads.
struct ServerSettings: View {
    @Environment(Store.self) private var store
    @State private var settings: Settings?

    var body: some View {
        List {
            if Reach.shared.isOnline {
                if ServerParts.shared.has("vpn") {     // qBittorrent runs only behind the VPN.
                    VPNSection()
                    if let settings {
                        DownloadingSection(settings: settings) { self.settings = $0 }
                    }
                }
                Section {
                    NavigationLink(value: SettingsPage.services) {
                        LabeledContent("Services") { ServicesSummary() }
                    }
                    name
                } footer: {
                    Text("Renamed on a Mac.")
                }
            } else {
                Section {
                    LabeledContent {
                        if let since = Reach.shared.since { Text(lastAnswered(since)) }
                    } label: {
                        Label("Offline", systemImage: "icloud.slash")
                    }
                }
                Section { name }
            }
        }
        .navigationTitle(Helper.serverName)
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await store.pulled { await load() } }
        .task { await load() }
    }

    /// Read-only here: the server is renamed on a Mac.
    private var name: some View { LabeledContent("Name", value: Helper.serverName) }

    private func load() async {
        async let services: Void = store.loadServices()
        if ServerParts.shared.has("vpn"), let read: Settings = try? await Helper.call("settings") { settings = read }
        await services
    }
}

/// "All 9 Running", "2 Stopped" or "1 Needs Attention", with a dot of its colour.
private struct ServicesSummary: View {
    @Environment(Store.self) private var store

    var body: some View {
        if let rows = store.services?.services {
            let stopped = rows.count { $0.running == false }
            let troubled = rows.count { $0.running == true && $0.problem != nil }
            let (words, tint): (String, Color) = stopped > 0 ? ("\(stopped) Stopped", .red)
                : troubled > 0 ? ("\(troubled) Need\(troubled == 1 ? "s" : "") Attention", .orange)
                : ("All \(rows.count) Running", .green)
            HStack(spacing: 6) {
                Circle().fill(tint).frame(width: 8, height: 8)
                Text(words)
            }
        } else {
            ProgressView()
        }
    }
}

/// The services on a page of their own, with the indexers Prowlarr has turned off.
struct ServicesSettings: View {
    @Environment(Store.self) private var store

    var body: some View {
        List { ServicesSection() }
            .navigationTitle("Services")
            .navigationBarTitleDisplayMode(.inline)
            .refreshable { await store.pulled { await store.loadServices() } }
            .task { await store.loadServices() }
    }
}

/// Whether the VPN is connected and only downloads go through it, its country, and Reconnect.
private struct VPNSection: View {
    private enum Action { case reconnect, country }

    @Environment(Store.self) private var store
    @State private var vpn: VPN?
    @State private var failure: String?
    @State private var country = ""
    @State private var confirming: Action?
    @State private var isSending = false

    private var isChanging: Bool { isSending || vpn?.change?.state == .running }

    var body: some View {
        Section("VPN") {
            if let vpn {
                status(vpn)
                if let change = vpn.change, change.state != .done || Date.now.timeIntervalSince1970 - change.time < 600 {
                    Label {
                        Text(change.message)
                    } icon: {
                        if change.state == .running { ProgressView() } else if change.state == .failed {
                            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.red)
                        } else {
                            Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                        }
                    }
                    .foregroundStyle(change.state == .failed ? .red : .primary)
                }
                if vpn.country.isEmpty, !vpn.location.isEmpty { LabeledContent("Location", value: vpn.location) }
                if !vpn.country.isEmpty {     // A WireGuard tunnel is one server, with no country to pick.
                    Picker("Country", selection: $country) {
                        if !vpn.countries.contains(country) { Text(country).tag(country) }
                        ForEach(vpn.countries, id: \.self) { Text($0).tag($0) }
                    }
                    .disabled(isChanging)
                    .onChange(of: country) { if country != vpn.country, !country.isEmpty, vpn.countries.contains(country) { confirming = .country } }
                }
                Button("Reconnect…") { confirming = .reconnect }.disabled(isChanging)
            } else if let failure {
                Label(failure, systemImage: "exclamationmark.shield.fill").foregroundStyle(.secondary)
            } else {
                ProgressView().frame(maxWidth: .infinity)
            }
        }
        .task {
            while !Task.isCancelled {
                await load()
                try? await Task.sleep(for: .seconds(isChanging ? 5 : 20))
            }
        }
        // The choice and the country are kept as the dialog opens: closing it puts the picker back before a button acts.
        .confirmationDialog(confirming == .country ? "Change the VPN to \(country)?" : "Reconnect the VPN?",
                            isPresented: Binding(get: { confirming != nil }, set: { if !$0 { cancel() } }),
                            titleVisibility: .visible, presenting: confirming.map { ($0, country) }) { action, wanted in
            Button(action == .country ? "Change Country" : "Reconnect") { send(action, country: wanted) }
        } message: { action, wanted in
            Text(action == .country
                 ? "Downloads stop for a few minutes while the VPN changes. If \(wanted) doesn’t connect, it goes back to \(vpn?.country ?? "the old country")."
                 : "Downloads stop for a few minutes while the VPN reconnects.")
        }
    }

    /// Gray while the last read failed or a change runs, so an old green shield never looks current.
    private func status(_ vpn: VPN) -> some View {
        let (symbol, tint): (String, Color) = !vpn.healthy ? ("xmark.shield.fill", .red)
            : vpn.protected ? ("checkmark.shield.fill", .green) : ("exclamationmark.shield.fill", .orange)
        let shown = failure != nil || isChanging ? Color.secondary : tint
        return HStack(spacing: 14) {
            Image(systemName: symbol)
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(shown)
                .frame(width: 42, height: 42)
                .background(shown.opacity(0.15), in: .circle)
            VStack(alignment: .leading, spacing: 2) {
                Text(vpn.healthy ? "Connected" : "Not connected").font(.headline)
                Text(vpn.protected ? "Only downloads go through the VPN" : "VPN protection needs checking")
                    .font(.subheadline)
                    .foregroundStyle(vpn.protected || isChanging ? AnyShapeStyle(.secondary) : AnyShapeStyle(.orange))
            }
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }

    private func cancel() {
        if confirming == .country, let vpn { country = vpn.country }
        confirming = nil
    }

    private func load() async {
        do {
            let new: VPN = try await Helper.call("vpn", timeout: 40)
            if country.isEmpty || country == vpn?.country { country = new.country }
            (vpn, failure) = (new, nil)
        } catch {
            failure = error.localizedDescription
        }
    }

    private func send(_ action: Action, country wanted: String) {
        isSending = true
        Task {
            do {
                let _: VPN.Change = action == .country
                    ? try await Helper.call("setCountry", ["country": wanted], timeout: 40)
                    : try await Helper.call("reconnect")
            } catch {
                store.alert = changeProblem(error)
            }
            await load()
            isSending = false
        }
    }
}

/// How the server downloads: the speed limits and how many at once (Apply appears once one is changed), what happens
/// when one finishes (always applied by hand, as on the Mac: a change once cleaned up finished downloads), and when
/// finished ones leave the list.
private struct DownloadingSection: View {
    let settings: Settings
    let saved: (Settings) -> Void
    @Environment(Store.self) private var store
    @State private var download = 0
    @State private var upload = 0
    @State private var count = 1
    @State private var sharing = false
    @State private var usesRatio = false
    @State private var ratio = 1.0
    @State private var usesHours = false
    @State private var hours = 24.0
    /// The clearing choice waiting for the person's yes, fixed with the count it was asked with.
    @State private var asking: (days: Int, count: Int)?
    @State private var isSaving = false

    private var limitsChanged: Bool {
        (download, upload, count) != (settings.downloadLimit, settings.uploadLimit, settings.activeDownloads)
    }

    private var finishChanged: Bool {
        sharing != settings.sharing || (sharing && ((usesRatio ? ratio : nil) != settings.ratio || (usesHours ? hours : nil) != settings.hours))
    }

    var body: some View {
        Section {
            LimitField(title: "Download Limit", bytes: $download)
            LimitField(title: "Upload Limit", bytes: $upload)
            LabeledContent("At Once") {
                HStack(spacing: 12) {
                    Text(count, format: .number).monospacedDigit()
                    Stepper("At Once", value: $count, in: 1...20).labelsHidden()
                }
            }
            if limitsChanged { Button("Apply") { saveLimits() }.disabled(isSaving) }
            Picker("When One Finishes", selection: $sharing) {
                Text("Stop").tag(false)
                Text("Keep Sharing").tag(true)
            }
            if sharing {
                Toggle("Stop at a Ratio", isOn: $usesRatio).tint(.green)
                if usesRatio { NumberField(title: "Ratio", value: $ratio, digits: 2) }
                Toggle("Stop After a Time", isOn: $usesHours).tint(.green)
                if usesHours { NumberField(title: "Hours", value: $hours, digits: 0) }
                if usesRatio && usesHours { Text("Stops at whichever comes first.").font(.subheadline).foregroundStyle(.secondary) }
            }
            if !settings.finishRuleIsSafe {
                warning("qBittorrent is set to remove finished downloads. Applying a choice here changes that to stopping them.")
            }
            if !settings.cleanupIsOff {
                warning("Radarr or Sonarr may remove finished downloads. Turn that off there before changing this.")
            }
            if finishChanged || !settings.finishRuleIsSafe {
                Button("Apply") { saveFinish() }
                    .disabled(isSaving || !settings.cleanupIsOff || (sharing && !usesRatio && !usesHours))
            }
            Picker("Clear Finished", selection: Binding(get: { settings.clearFinishedDays ?? 0 }, set: choose)) {
                ForEach(ClearFinished.choices, id: \.self) { Text(ClearFinished.name($0)).tag($0) }
            }
            .disabled(isSaving || settings.clearFinishedDays == nil)
            // On the picker, so the question points at the choice it asks about.
            .confirmationDialog(asking.map { ClearFinished.question($0.count) } ?? "",
                                isPresented: Binding(get: { asking != nil }, set: { if !$0 { asking = nil } }),
                                titleVisibility: .visible, presenting: asking) { choice in
                Button("Clear \(choice.count)", role: .destructive) { saveClearing(choice.days) }
            } message: { choice in
                Text("From now on, a download leaves the list \(choice.days) days after it finishes. " + ClearFinished.explanation)
            }
        } header: {
            Text("Downloads")
        } footer: {
            Text("These are \(Helper.serverName)’s own settings, the same on every device."
                 + (settings.clearFinishedDays == nil ? " Clearing finished downloads needs an update of \(Helper.serverName)." : ""))
        }
        .onChange(of: settings, initial: true) { old, new in
            (download, upload, count) = (new.downloadLimit, new.uploadLimit, new.activeDownloads)
            if old == new || (old.sharing, old.ratio, old.hours) != (new.sharing, new.ratio, new.hours) {
                sharing = new.sharing
                (usesRatio, ratio) = (new.ratio != nil, new.ratio ?? 1)
                (usesHours, hours) = (new.hours != nil, new.hours ?? 24)
            }
        }
        .task {
            // "clear:30" picks After 30 Days, for tests/phone-screens.py: the question, with how many it clears now.
            guard let days = Preview.number("clear") else { return }
            try? await Task.sleep(for: .seconds(3))
            choose(days)
        }
    }

    private func warning(_ text: String) -> some View {
        Label(text, systemImage: "exclamationmark.triangle.fill")
            .symbolRenderingMode(.multicolor)
            .font(.subheadline)
    }

    private func choose(_ days: Int) {
        let count = ClearFinished.due(store.downloads?.downloads ?? [], days: days).count
        if count > 0 { asking = (days, count) } else { saveClearing(days) }
    }

    private func saveLimits() {
        save {
            var latest = settings
            if (download, upload) != (settings.downloadLimit, settings.uploadLimit) {
                latest = try await Helper.call("setLimits", ["download": download, "upload": upload])
            }
            if count != settings.activeDownloads { latest = try await Helper.call("setActive", ["count": count]) }
            // What qBittorrent kept, which can be a rounded limit.
            (download, upload, count) = (latest.downloadLimit, latest.uploadLimit, latest.activeDownloads)
            return latest
        }
    }

    private func saveFinish() {
        save {
            try await Helper.call("setFinish", ["sharing": sharing,
                                                "ratio": sharing && usesRatio ? min(max(ratio, 0.1), 10) : NSNull(),
                                                "hours": sharing && usesHours ? min(max(hours.rounded(), 1), 720) : NSNull()])
        }
    }

    private func saveClearing(_ days: Int) {
        save {
            let latest: Settings = try await Helper.call("setClearFinished", ["days": days])
            await store.loadDownloads()     // The list without the ones it took off.
            return latest
        }
    }

    private func save(_ change: @escaping () async throws -> Settings) {
        isSaving = true
        Task {
            do { saved(try await change()) } catch { store.alert = changeProblem(error) }
            isSaving = false
        }
    }
}

/// A number typed in a row of its own: a sharing ratio or hours.
private struct NumberField: View {
    let title: String
    @Binding var value: Double
    let digits: Int

    var body: some View {
        LabeledContent(title) {
            TextField(title, value: $value, format: .number.precision(.fractionLength(0...digits)))
                .keyboardType(.decimalPad)
                .multilineTextAlignment(.trailing)
        }
    }
}

/// A limit in MB/s; empty is no limit.
private struct LimitField: View {
    let title: String
    @Binding var bytes: Int

    var body: some View {
        LabeledContent(title) {
            HStack(spacing: 4) {
                TextField(title, value: Binding(
                    get: { bytes > 0 ? Double(bytes) / 1_000_000 : nil },
                    set: { bytes = Int(min(max($0 ?? 0, 0), 1000) * 1_000_000) }
                ), format: .number.precision(.fractionLength(0...2)), prompt: Text("No Limit"))
                .keyboardType(.decimalPad)
                .multilineTextAlignment(.trailing)
                if bytes > 0 { Text("MB/s").foregroundStyle(.secondary) }
            }
        }
    }
}

/// Each part of the stack and whether it runs, with Restart where it can, and indexers Prowlarr has turned off.
private struct ServicesSection: View {
    @Environment(Store.self) private var store
    @State private var confirming: ServiceStatus.Service?
    /// The part a restart was asked for, until it is back.
    @State private var restarting: String?

    var body: some View {
        Section("Services") {
            if let status = store.services {
                ForEach(status.services) { row($0) }
            } else {
                ProgressView().frame(maxWidth: .infinity)
            }
        }
        .task(id: restarting) {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(restarting == nil ? 15 : 3))
                await store.loadServices()
                if let id = restarting, let row = store.services?.services.first(where: { $0.id == id }),
                   row.running == true, row.health != "starting", !row.restarting { restarting = nil }
            }
        }
        let failing = store.services?.indexers?.filter(\.isFailing) ?? []
        if !failing.isEmpty {
            Section("Failing Indexers") {
                ForEach(failing) { indexer in
                    LabeledContent(indexer.name, value: indexer.disabledUntil.map {
                        "Off until " + Date(timeIntervalSince1970: $0).formatted(date: .omitted, time: .shortened)
                    } ?? "")
                }
            }
        }
    }

    private func row(_ service: ServiceStatus.Service) -> some View {
        let part = Part.named(service.id)
        let isRestarting = service.restarting || service.id == restarting
        let (state, tint): (String, Color) =
            isRestarting ? ("Restarting", .secondary)
            : service.running == nil ? ("Unknown", .secondary)
            : service.running == false ? ("Stopped", .red)
            : service.health == "starting" ? ("Starting", .secondary)
            : service.problem != nil ? ("Running", .orange)
            : ("Running", .green)
        let reason = isRestarting ? nil : service.problem.flatMap { ["Stopped", "Not running"].contains($0) ? nil : $0 }
        return HStack(spacing: 12) {
            Image(systemName: part.symbol).foregroundStyle(.secondary).frame(width: 24)
            VStack(alignment: .leading, spacing: 2) {
                Text(part.name)
                Text(reason ?? part.product).font(.caption).foregroundStyle(reason == nil ? .secondary : tint)
            }
            Spacer(minLength: 8)
            if isRestarting || state == "Starting" {
                ProgressView()
            } else {
                HStack(spacing: 6) {
                    Text(state).font(.subheadline).foregroundStyle(.secondary)
                    Circle().fill(tint).frame(width: 8, height: 8)
                }
            }
        }
        .accessibilityElement(children: .combine)
        .swipeActions {
            if service.canRestart {
                Button("Restart", systemImage: "arrow.clockwise") { confirming = service }
                    .tint(.orange)
                    .disabled(restarting != nil)
            }
        }
        .contextMenu {
            if service.canRestart {
                Button("Restart \(part.name)…", systemImage: "arrow.clockwise") { confirming = service }.disabled(restarting != nil)
            }
        }
        .confirmationDialog("Restart \(part.name)?", isPresented: Binding(get: { confirming?.id == service.id },
                                                                         set: { if !$0 { confirming = nil } }),
                            titleVisibility: .visible) {
            Button("Restart") { restart(service) }
        } message: {
            if !part.whileRestarting.isEmpty { Text(part.whileRestarting) }
        }
    }

    private func restart(_ service: ServiceStatus.Service) {
        restarting = service.id
        Task {
            do {
                let _: ServiceStatus = try await Helper.call("restart", ["service": service.id], timeout: 150)
                await store.loadServices()
            } catch {
                store.alert = changeProblem(error)
                restarting = nil
            }
        }
    }
}
