import SwiftUI

/// The server's own settings, the same on every device: its VPN, how it downloads and when finished downloads leave the
/// list, the quality it downloads at, its services and its name. Parts the server lacks leave theirs out: no VPN, no
/// downloads.
struct ServerSettings: View {
    @Environment(Store.self) private var store
    @State private var settings: Settings?
    /// Settings' own, as each kind's quality has a page of its own (QualityPage).
    @Binding var quality: DownloadQuality?

    var body: some View {
        ScrollViewReader { proxy in
            page
                .task(id: quality != nil) {
                    // "scroll:quality" shows Download Quality, for tests/phone-screens.py.
                    guard quality != nil, Preview.word("scroll") == "quality" else { return }
                    try? await Task.sleep(for: .seconds(1))
                    proxy.scrollTo("quality", anchor: .top)
                }
        }
    }

    private var page: some View {
        List {
            if Reach.shared.isOnline {
                if ServerParts.shared.has("vpn") {     // qBittorrent runs only behind the VPN.
                    VPNSection()
                    if let settings = Binding($settings) { DownloadingSection(settings: settings) }
                }
                if let quality, quality.hasAny { QualitySection(quality: quality).id("quality") }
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
        .scrollDismissesKeyboard(.interactively)
        .navigationTitle(Helper.serverName)
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await store.pulled { await load() } }
        .task { await load() }
    }

    /// Read-only here: the server is renamed on a Mac.
    private var name: some View { LabeledContent("Name", value: Helper.serverName) }

    private func load() async {
        async let services: Void = store.loadServices()
        async let qualities: DownloadQuality? = readQuality()
        if ServerParts.shared.has("vpn"), let read: Settings = try? await Helper.call("settings") { settings = read }
        if let read = await qualities { quality = read }
        await services
    }

}

/// Nil from a helper older than release 17, which has no quality to read.
private func readQuality() async -> DownloadQuality? {
    guard ServerParts.shared.release >= 17 else { return nil }
    return try? await Helper.call("quality", timeout: 20)
}

/// The quality the server downloads movies and shows at, which Radarr and Sonarr take from the profile Seerr requests
/// with: the same on every device. Each kind opens its own page (QualityPage).
private struct QualitySection: View {
    let quality: DownloadQuality

    var body: some View {
        Section {
            if let movies = quality.movies { row("Movies", page: .movieQuality, movies) }
            if let shows = quality.shows { row("TV Shows", page: .showQuality, shows) }
        } header: {
            Text("Download Quality")
        } footer: {
            Text("For new requests and titles still being looked for, on every device.")
        }
    }

    @ViewBuilder private func row(_ title: String, page: SettingsPage, _ now: DownloadQuality.Kind) -> some View {
        if let choice = now.choice {
            NavigationLink(value: page) { LabeledContent(title, value: DownloadQuality.name(choice)) }
        } else {
            LabeledContent(title, value: "Unknown")
            if let problem = now.problem { Outcome(problem).font(.subheadline) }
        }
    }
}

/// One kind's download quality on a page of its own: the quality ("Custom" for a profile set up some other way, until
/// a choice is made), then File Size, HDR and Remux within it. A helper older than release 19 has the quality alone.
struct QualityPage: View {
    /// "movies" or "shows".
    let kind: String
    @Binding var quality: DownloadQuality?
    @Environment(Store.self) private var store
    /// The change on its way, shown at once: "choice", "size", "hdr" or "remux", and its value.
    @State private var asked: (option: String, value: String)?

    var body: some View {
        ScrollViewReader { proxy in
            page
                .task(id: quality != nil) {
                    // "scroll:end" shows Remux and what it says, for tests/phone-screens.py.
                    guard quality != nil, Preview.word("scroll") == "end" else { return }
                    try? await Task.sleep(for: .seconds(1))
                    proxy.scrollTo("end", anchor: .top)
                }
        }
    }

    private var page: some View {
        List {
            if let now = quality?.kind(kind) {
                if let choice = now.choice {
                    sections(now, choice)
                } else {
                    Section {
                        LabeledContent("Quality", value: "Unknown")
                        if let problem = now.problem { Outcome(problem).font(.subheadline) }
                    }
                }
            } else if quality == nil {
                ProgressView().frame(maxWidth: .infinity)
            }
        }
        .navigationTitle(kind == "movies" ? "Movies" : "TV Shows")
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await store.pulled { if let read = await readQuality() { quality = read } } }
        .task { if quality == nil, let read = await readQuality() { quality = read } }     // Opened straight here.
    }

    @ViewBuilder private func sections(_ now: DownloadQuality.Kind, _ choice: Int) -> some View {
        Section {
            Picker("Quality", selection: binding("choice", String(choice))) {
                if choice == 0 { Text(DownloadQuality.name(0)).tag("0") }
                ForEach(DownloadQuality.choices, id: \.self) { Text(DownloadQuality.name($0)).tag(String($0)) }
            }
            .pickerStyle(.inline)
            .labelsHidden()
            .disabled(asked != nil)
        } header: {
            Text("Quality")
        } footer: {
            Text(now.explanation)
        }
        if let size = now.size {
            Section {
                Picker("File Size", selection: binding("size", size)) {
                    if !DownloadQuality.sizes.contains(size) { Text(DownloadQuality.name(size: size)).tag(size) }
                    ForEach(DownloadQuality.sizes, id: \.self) { option in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(DownloadQuality.name(size: option))
                            if let hint = now.sizeHint(option) { Text(hint).font(.subheadline).foregroundStyle(.secondary) }
                        }
                        .tag(option)
                    }
                }
                .pickerStyle(.inline)
                .labelsHidden()
                .disabled(asked != nil)
            } header: {
                Text("File Size")
            } footer: {
                Text(now.sizeExplanation)
            }
        }
        if let hdr = now.hdr {
            Section {
                Picker("HDR", selection: binding("hdr", hdr)) {
                    if !DownloadQuality.hdrs.contains(hdr) { Text(DownloadQuality.name(hdr: hdr)).tag(hdr) }
                    ForEach(DownloadQuality.hdrs, id: \.self) { Text(DownloadQuality.name(hdr: $0)).tag($0) }
                }
                .pickerStyle(.inline)
                .labelsHidden()
                .disabled(asked != nil)
            } header: {
                Text("HDR")
            } footer: {
                Text(now.hdrExplanation)
            }
        }
        if let remux = now.remux, choice != 0 {     // A profile set up by hand has its own remuxes, if any.
            Section {
                Toggle("Remux", isOn: Binding(get: { asked?.option == "remux" ? asked?.value == "true" : remux },
                                              set: { save("remux", $0 ? "true" : "false") }))
                    .disabled(asked != nil || ![2160, 1080].contains(choice))
                    .id("end")
            } footer: {
                Text(now.remuxExplanation)
            }
        }
    }

    /// An option's value, or the change on its way.
    private func binding(_ option: String, _ value: String) -> Binding<String> {
        Binding(get: { asked?.option == option ? asked?.value ?? value : value }, set: { save(option, $0) })
    }

    private func save(_ option: String, _ value: String) {
        guard asked == nil else { return }
        asked = (option, value)
        let sent = option == "remux" ? (value == "true") as Any : value as Any
        Task {
            do {
                quality = option == "choice"
                    ? try await Helper.call("setQuality", ["kind": kind, "choice": Int(value) ?? 0], timeout: 30)
                    : try await Helper.call("setQualityOption", ["kind": kind, "option": option, "value": sent], timeout: 30)
            } catch {
                store.alert = changeProblem(error)
            }
            asked = nil
        }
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

/// The services on a page of their own, with the indexers Prowlarr has turned off or reaches through the VPN.
struct ServicesSettings: View {
    @Environment(Store.self) private var store
    /// For tests/phone-screens.py: "check:TV+Tracker" opens Check a Site on that site, "check:" on one to type.
    @State private var checking = Preview.word("check")?.replacingOccurrences(of: "+", with: " ")

    var body: some View {
        ScrollViewReader { proxy in
            List { ServicesSection() }
                .navigationTitle("Services")
                .navigationBarTitleDisplayMode(.inline)
                .refreshable { await store.pulled { await store.loadServices() } }
                .task {
                    await store.loadServices()
                    // "scroll:end" shows the indexers, for tests/phone-screens.py.
                    guard Preview.word("scroll") == "end" else { return }
                    try? await Task.sleep(for: .seconds(1))
                    proxy.scrollTo("indexers", anchor: .bottom)
                }
                .navigationDestination(item: $checking) { SiteCheckPage(indexer: $0) }
        }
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

    private var isChanging: Bool { isSending || vpn?.isChanging == true }

    var body: some View {
        Section("VPN") {
            if let vpn {
                status(vpn)
                if let change = vpn.change, change.state == .failed || change.state == .done && Date.now.timeIntervalSince1970 - change.time < 600 {
                    Outcome(change.message, isDone: change.state == .done)
                }
                if vpn.country.isEmpty, !vpn.location.isEmpty { LabeledContent("Location", value: vpn.location) }
                if !vpn.country.isEmpty {     // A WireGuard tunnel is one server, with no country to pick.
                    Picker("Country", selection: $country) {
                        if !vpn.countries.contains(country) { Text(country).tag(country) }
                        ForEach(vpn.countries, id: \.self) { Text($0).tag($0) }
                    }
                    .disabled(isChanging)
                    .onChange(of: country) { if country != vpn.country, !country.isEmpty, vpn.countries.contains(country) { confirming = .country } }
                    // The country is kept as the question opens: closing it puts the picker back before a button acts.
                    .confirmationDialog("Change the VPN to \(country)?", isPresented: asks(.country), titleVisibility: .visible,
                                        presenting: confirming == .country ? country : nil) { wanted in
                        Button("Change Country") { send(.country, country: wanted) }
                    } message: { wanted in
                        Text("Downloads stop for a few minutes while the VPN changes. If \(wanted) doesn’t connect, it goes back to \(vpn.country).")
                    }
                }
                Button("Reconnect…") { confirming = .reconnect }.disabled(isChanging)
                    .confirmationDialog("Reconnect the VPN?", isPresented: asks(.reconnect), titleVisibility: .visible) {
                        Button("Reconnect") { send(.reconnect, country: vpn.country) }
                    } message: {
                        Text("Downloads stop for a few minutes while the VPN reconnects.")
                    }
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
    }

    /// Grey while a change runs, whose words it then has, and unknown once a read failed, so an old green shield never
    /// looks current.
    private func status(_ vpn: VPN) -> some View {
        let (symbol, tint): (String, Color) = !vpn.healthy ? ("xmark.shield.fill", .red)
            : vpn.protected ? ("checkmark.shield.fill", .green) : ("exclamationmark.shield.fill", .orange)
        let isKnown = failure == nil && !isChanging
        let shown = isKnown ? tint : Color.secondary
        return HStack(spacing: 14) {
            Group {
                if vpn.isChanging { ProgressView() } else { Image(systemName: failure == nil ? symbol : "questionmark") }
            }
            .font(.system(size: 20, weight: .semibold))
            .foregroundStyle(shown)
            .frame(width: 42, height: 42)
            .background(shown.opacity(0.15), in: .circle)
            VStack(alignment: .leading, spacing: 2) {
                Text(vpn.isChanging ? vpn.place : failure != nil ? "Unknown" : vpn.healthy ? "Connected" : "Not connected").font(.headline)
                Text(vpn.isChanging ? "Downloads wait until it’s done"
                     : failure ?? (vpn.protected ? "Only downloads go through the VPN" : "VPN protection needs checking"))
                    .font(.subheadline)
                    .foregroundStyle(vpn.protected || !isKnown ? AnyShapeStyle(.secondary) : AnyShapeStyle(Color.amber))
            }
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }

    /// Whether `action` is being asked about, for its question on its own row. Closing it leaves everything as it was.
    private func asks(_ action: Action) -> Binding<Bool> {
        Binding(get: { confirming == action }, set: { if !$0 { cancel() } })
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
            // A read can fail while it changes, as its parts are made anew.
            if !isChanging, !Task.isCancelled { failure = error.localizedDescription }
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
    /// As the server last said they are.
    @Binding var settings: Settings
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
    /// The last change on its way to the server, which the next one waits for, and how many are on their way.
    @State private var sending: Task<Void, Never>?
    @State private var waiting = 0
    /// The limits and the number at once last asked for, until the server has answered.
    @State private var limitsAsked: [Int]?
    @State private var countAsked: Int?
    /// The number being typed.
    @FocusState private var typing: TypedNumber?

    private var isSaving: Bool { waiting > 0 }

    private var finishChanged: Bool {
        sharing != settings.sharing || (sharing && ((usesRatio ? ratio : nil) != settings.ratio || (usesHours ? hours : nil) != settings.hours))
    }

    var body: some View {
        Section {
            // Set once the number pad closes: by Done, by going on to something else, or by leaving the page.
            LimitField(title: "Download Limit", bytes: $download, field: .download, typing: $typing)
                .onDisappear { setLimits() }
            LimitField(title: "Upload Limit", bytes: $upload, field: .upload, typing: $typing)
                .onDisappear { setLimits() }
            // Set a moment after the last press, or on leaving the page.
            LabeledContent("At Once") {
                HStack(spacing: 12) {
                    Text(count, format: .number).monospacedDigit()
                    Stepper("At Once", value: $count, in: 1...20).labelsHidden()
                }
            }
            .task(id: count) {
                try? await Task.sleep(for: .seconds(1))
                if !Task.isCancelled { setCount() }
            }
            .onDisappear { setCount() }
            Picker("When One Finishes", selection: $sharing) {
                Text("Stop").tag(false)
                Text("Keep Sharing").tag(true)
            }
            if sharing {
                Toggle("Stop at a Ratio", isOn: $usesRatio).tint(.green)
                if usesRatio { NumberField(title: "Ratio", value: $ratio, digits: 2, field: .ratio, typing: $typing) }
                Toggle("Stop After a Time", isOn: $usesHours).tint(.green)
                if usesHours { NumberField(title: "Hours", value: $hours, digits: 0, field: .hours, typing: $typing) }
                if usesRatio && usesHours { Text("Stops at whichever comes first.").font(.subheadline).foregroundStyle(.secondary) }
            }
            if !settings.finishRuleIsSafe {
                warning("qBittorrent is set to remove finished downloads. Applying a choice here changes that to stopping them.")
            }
            if !settings.cleanupIsOff {
                warning("Radarr and Sonarr remove a download, files and all, once it’s in your library and stopped. Applying a choice here turns that off.")
            }
            if finishChanged || !settings.finishRuleIsSafe || !settings.cleanupIsOff {
                Button("Apply") { saveFinish() }
                    .disabled(isSaving || (sharing && !usesRatio && !usesHours))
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
            // A number the person has changed stays, as it is being typed or is on its way.
            if old == new || download == old.downloadLimit { download = new.downloadLimit }
            if old == new || upload == old.uploadLimit { upload = new.uploadLimit }
            if old == new || count == old.activeDownloads { count = new.activeDownloads }
            if old == new || (old.sharing, old.ratio, old.hours) != (new.sharing, new.ratio, new.hours) {
                sharing = new.sharing
                (usesRatio, ratio) = (new.ratio != nil, new.ratio ?? 1)
                (usesHours, hours) = (new.hours != nil, new.hours ?? 24)
            }
        }
        .onChange(of: typing) { setLimits() }
        // A field can hand over its number only once the number pad has closed.
        .onChange(of: [download, upload]) { if typing == nil { setLimits() } }
        .task {
            // For tests/phone-screens.py: "clear:30" picks After 30 Days, which asks with how many it clears now, and
            // "limit:5" types that in Download Limit, with the number pad up.
            guard Preview.number("clear") != nil || Preview.number("limit") != nil else { return }
            try? await Task.sleep(for: .seconds(3))
            if let days = Preview.number("clear") { choose(days) }
            if let limit = Preview.number("limit") { (typing, download) = (.download, limit * 1_000_000) }
        }
    }

    private func warning(_ text: String) -> some View {
        Outcome(text)
            .font(.subheadline)
    }

    private func choose(_ days: Int) {
        let count = ClearFinished.due(store.downloads?.downloads ?? [], days: days).count
        if count > 0 { asking = (days, count) } else { saveClearing(days) }
    }

    private func setLimits() {
        let wanted = [download, upload]
        guard wanted != limitsAsked ?? [settings.downloadLimit, settings.uploadLimit] else { return }
        limitsAsked = wanted
        save("setLimits", ["download": download, "upload": upload]) {
            if limitsAsked == wanted { limitsAsked = nil }
            // What qBittorrent kept, which can be a rounded limit, or what it was if this didn't go through. Not over
            // another number typed meanwhile.
            if [download, upload] == wanted { (download, upload) = (settings.downloadLimit, settings.uploadLimit) }
        }
    }

    private func setCount() {
        let wanted = count
        guard wanted != countAsked ?? settings.activeDownloads else { return }
        countAsked = wanted
        save("setActive", ["count": wanted]) {
            if countAsked == wanted { countAsked = nil }
            if count == wanted { count = settings.activeDownloads }
        }
    }

    private func saveFinish() {
        save("setFinish", ["sharing": sharing,
                           "ratio": sharing && usesRatio ? min(max(ratio, 0.1), 10) : NSNull(),
                           "hours": sharing && usesHours ? min(max(hours.rounded(), 1), 720) : NSNull()])
    }

    private func saveClearing(_ days: Int) {
        save("setClearFinished", ["days": days]) { await store.loadDownloads() }     // The list without the ones it took off.
    }

    /// Changes go one after another. One made while another is on its way waits for it, so it is neither lost nor
    /// overtaken, also when the page has been left. `done` runs whether or not the server took it.
    private func save(_ action: String, _ fields: [String: Any], done: @escaping () async -> Void = {}) {
        let before = sending
        waiting += 1
        sending = Task {
            await before?.value
            do { settings = try await Helper.call(action, fields) } catch { store.alert = changeProblem(error) }
            await done()
            waiting -= 1
        }
    }
}

private enum TypedNumber: Hashable { case download, upload, ratio, hours }

private extension View {
    /// The number pad, which has no key of its own to close it, with Done above it. On an iPad that pad is a popover over
    /// the full keyboard, and the first press outside it only closes it, also one on Done: there it is the keyboard's
    /// page of numbers.
    func numberPad(_ field: TypedNumber, _ typing: FocusState<TypedNumber?>.Binding) -> some View {
        keyboardType(UIDevice.current.userInterfaceIdiom == .pad ? .numbersAndPunctuation : .decimalPad)
            .autocorrectionDisabled()     // Else the iPad's keyboard offers words over a number.
            .multilineTextAlignment(.trailing)
            .focused(typing, equals: field)
            // What is typed takes the number's place. A press beside it put the cursor in front, and a 5 made 51 of a 1.
            .onChange(of: typing.wrappedValue == field) { _, isTyping in
                if isTyping { UIApplication.shared.sendAction(#selector(UIResponder.selectAll(_:)), to: nil, from: nil, for: nil) }
            }
            .toolbar {
                if typing.wrappedValue == field {
                    ToolbarItemGroup(placement: .keyboard) {
                        Spacer()
                        Button("Done") { typing.wrappedValue = nil }.fontWeight(.semibold)
                    }
                }
            }
    }
}

/// A number typed in a row of its own: a sharing ratio or hours.
private struct NumberField: View {
    let title: String
    @Binding var value: Double
    let digits: Int
    let field: TypedNumber
    let typing: FocusState<TypedNumber?>.Binding

    var body: some View {
        LabeledContent(title) {
            TextField(title, value: $value, format: .number.precision(.fractionLength(0...digits))).numberPad(field, typing)
        }
    }
}

/// A limit in MB/s; empty is no limit.
private struct LimitField: View {
    let title: String
    @Binding var bytes: Int
    let field: TypedNumber
    let typing: FocusState<TypedNumber?>.Binding

    var body: some View {
        LabeledContent(title) {
            HStack(spacing: 4) {
                TextField(title, value: Binding(
                    get: { bytes > 0 ? Double(bytes) / 1_000_000 : nil },
                    set: { bytes = Int(min(max($0 ?? 0, 0), 1000) * 1_000_000) }
                ), format: .number.precision(.fractionLength(0...2)), prompt: Text("Unlimited"))
                .numberPad(field, typing)
                if bytes > 0 { Text("MB/s").foregroundStyle(.secondary) }
            }
        }
    }
}

/// Each part of the stack and whether it runs, with Restart where it can, and the indexers Prowlarr has turned off or
/// reaches through the VPN.
private struct ServicesSection: View {
    @Environment(Store.self) private var store
    @Environment(\.dynamicTypeSize) private var size
    @State private var confirming: ServiceStatus.Service?
    /// The part a restart was asked for, until it is back.
    @State private var restarting: String?
    @State private var isSyncing = false

    var body: some View {
        if let missing = store.services?.missing, !missing.isEmpty {
            Section {
                ForEach(missing) { lack($0) }
            } header: {
                Text("What’s Missing")
            } footer: {
                if missing.contains(where: { $0.fix != "sync" }) {
                    Text("Repair and the VPN file are in Server Details on the server’s Mac.")
                }
            }
        }
        Section {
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
        // Those Prowlarr has turned off, and those that go through the VPN.
        let listed = store.services?.indexers?.filter { $0.isFailing || $0.vpn == true } ?? []
        Section {
            ForEach(listed) { indexer in
                NavigationLink {
                    SiteCheckPage(indexer: indexer.name)
                } label: {
                    LabeledContent(indexer.name, value: [
                        indexer.isFailing ? indexer.disabledUntil.map {
                            "Off until " + Date(timeIntervalSince1970: $0).formatted(date: .omitted, time: .shortened)
                        } : nil,
                        indexer.vpn == true ? "Through the VPN" : nil,
                    ].compactMap { $0 }.joined(separator: " · "))
                }
            }
            NavigationLink("Check a Site") { SiteCheckPage(indexer: "") }.id("indexers")
        } header: {
            Text(listed.isEmpty || listed.contains { !$0.isFailing } ? "Indexers" : "Failing Indexers")
        } footer: {
            Text("When Prowlarr can’t reach a site, the server checks it from its own network and says why.")
        }
    }

    /// Something setup left to do, or that went missing since. Only Sync Again works away from the server's Mac.
    private func lack(_ missing: ServiceStatus.Missing) -> some View {
        HStack(spacing: 12) {
            Image(systemName: missing.symbol).font(.body).keepsToItsRoom().foregroundStyle(.secondary).frame(width: 24)
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(missing.name)
                    Text(missing.state).font(.subheadline).foregroundStyle(Color.amber)
                }
                Text(missing.words).font(.caption).foregroundStyle(.secondary)
                if missing.fix == "sync" {
                    Button(isSyncing ? "Syncing…" : "Sync Again") { syncAgain() }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(isSyncing)
                        .padding(.top, 4)
                }
            }
        }
        .padding(.vertical, 2)
    }

    private func syncAgain() {
        isSyncing = true
        Task {
            do {
                let _: ServiceStatus = try await Helper.call("syncSites", timeout: 90)
                await store.loadServices()
            } catch {
                store.alert = changeProblem(error)
            }
            isSyncing = false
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
        // Under the name on an iPhone at the largest sizes: beside each other, both broke in the middle of a word.
        let under = size.isAccessibilitySize && UIDevice.current.userInterfaceIdiom == .phone
        let line = under ? AnyLayout(VStackLayout(alignment: .leading, spacing: 0)) : AnyLayout(HStackLayout(spacing: 12))
        return HStack(spacing: 12) {
            // With a font of its own: the form's comes already sized, and outgrows the room.
            Image(systemName: part.symbol).font(.body).keepsToItsRoom().foregroundStyle(.secondary).frame(width: 24)
            line {
                VStack(alignment: .leading, spacing: 2) {
                    Text(part.name)
                    Text(reason ?? part.product).font(.caption).foregroundStyle(reason == nil ? .secondary : tint == .orange ? .amber : tint)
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
        .confirmationDialog("Restart \(part.name)?", isPresented: $confirming.holds(service), titleVisibility: .visible) {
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

/// Check a Site: the server reaches for a search site from its own network, step by step, and says why Prowlarr can't,
/// where Prowlarr's own test calls every failure a DNS or SSL problem. A Prowlarr site is checked at its own address, at once.
struct SiteCheckPage: View {
    let indexer: String
    @Environment(Store.self) private var store
    @State private var address = ""
    @State private var found: SiteCheck?
    @State private var failure: String?
    @State private var isChecking = false
    /// On or off, while the server makes that change.
    @State private var switching: Bool?
    /// What the last change did.
    @State private var switched: String?

    var body: some View {
        Form {
            if indexer.isEmpty {
                Section {
                    TextField("Address", text: $address, prompt: Text("example.org"))
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .submitLabel(.go)
                        .onSubmit { check() }
                    Button("Check") { check() }
                        .disabled(address.trimmingCharacters(in: .whitespaces).isEmpty || isChecking || switching != nil)
                } footer: {
                    Text("The server reaches for the site from its own network, as Prowlarr does, and says what stops it.")
                }
            }
            if let switching {
                Section {
                    HStack {
                        ProgressView()
                        Text(switching ? "Trying it through the VPN…" : "Putting it back on the server’s own connection…")
                            .foregroundStyle(.secondary)
                    }
                }
            } else if isChecking {
                Section { HStack { ProgressView(); Text("Checking…").foregroundStyle(.secondary) } }
            }
            if let switched { Section { Outcome(switched, isDone: true) } }
            if let failure { Section { Outcome(failure) } }
            if let found {
                Section { Outcome(found.words, isDone: found.isFine) }
                if let vpn = found.vpn, vpn.can, vpn.on || vpn.offer, vpn.site != nil || switched == nil {
                    Section {
                        Button(vpn.on ? "Stop Using the VPN" : vpn.site == nil ? "Add the VPN Tag to Prowlarr"
                                                                               : "Use the VPN for This Site") {
                            use(!vpn.on, for: vpn.site ?? "")
                        }
                        .disabled(switching != nil || isChecking)
                    } footer: {
                        if !vpn.on, vpn.site != nil {
                            Text("Prowlarr tries the site through the VPN first, and nothing changes if that fails too.")
                        }
                    }
                }
                Section(found.host) {
                    ForEach(found.steps) { step in
                        Label {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(step.name)
                                Text(step.words).font(.caption).foregroundStyle(.secondary)
                            }
                        } icon: {
                            Image(systemName: step.ok ? "checkmark.circle.fill" : "xmark.circle.fill")
                                .foregroundStyle(step.ok ? .green : .red)
                        }
                    }
                }
            }
        }
        .navigationTitle(indexer.isEmpty ? "Check a Site" : indexer)
        .navigationBarTitleDisplayMode(.inline)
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
                switching = nil
                await store.loadServices()
                if !site.isEmpty { check(afterChange: true) }
            } catch {
                failure = error.localizedDescription
                switching = nil
            }
        }
    }
}
