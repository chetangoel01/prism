import ServiceManagement
import SwiftUI

/// The Settings window (⌘,), in tabs along its toolbar as macOS apps lay theirs out: General (the app's own switches,
/// its appearance and notifications), Playback, Downloads (the server's queue and finished downloads, then this Mac's),
/// Books (on a server with them), Discover and Devices. Playback, Books and Discover are kept on the server for every
/// device (Preferences). The VPN and the speed limits are in Server Details.
struct SettingsView: View {
    enum Page: String { case general, playback, downloads, books, discover, devices }

    /// The tab on show. tests/screens.py: "settings:playback" opens on that tab. A device asking's notification sets
    /// Devices (Notifier.showDevices).
    @Observable final class Shown {
        static let shared = Shown()
        var page = Page(rawValue: Preview.word("settings") ?? "") ?? .general
    }

    @State private var shown = Shown.shared

    var body: some View {
        TabView(selection: $shown.page) {
            SwiftUI.Tab("General", systemImage: "gearshape", value: Page.general) { GeneralSettings() }
            SwiftUI.Tab("Playback", systemImage: "play", value: Page.playback) { PlaybackSettings() }
            SwiftUI.Tab("Downloads", systemImage: "arrow.down", value: Page.downloads) { DownloadSettings() }
            if ServerParts.shared.has("books") {
                SwiftUI.Tab("Books", systemImage: "book", value: Page.books) { BookSettings() }
            }
            if ServerParts.shared.offersVideo {
                SwiftUI.Tab("Discover", systemImage: "sparkles", value: Page.discover) { DiscoverSettings() }
            }
            SwiftUI.Tab("Devices", systemImage: "laptopcomputer.and.iphone", value: Page.devices) {
                Form { DeviceSettings() }.settingsPage()
            }
        }
        // One height for every tab, with room for Devices' pairing sheet, that fits even a small screen: a taller tab
        // scrolls.
        .frame(width: 600, height: 620)
        .task { await Preferences.shared.load() }
        .onAppear {
            NSApp.setActivationPolicy(.regular)
            NSApp.activate()
        }
        .onDisappear { Dock.update() }
    }
}

extension View {
    /// A tab of Settings: grouped, scrolling when it holds more than the window's height.
    func settingsPage() -> some View {
        formStyle(.grouped)
    }
}

/// The app's own switches, its light or dark, and what it tells the person about. Kept on this Mac, so they show even
/// while the server is down.
private struct GeneralSettings: View {
    @AppStorage("appearance") private var appearance = "automatic"
    private var notifier: Notifier { .shared }

    var body: some View {
        Form {
            AppSettings()
            Section {
                Picker("Appearance", selection: $appearance) {
                    Text("Automatic").tag("automatic")
                    Text("Light").tag("light")
                    Text("Dark").tag("dark")
                }
                .onChange(of: appearance) { Appearance.apply() }
            }
            Section("Notifications") {
                ForEach(Notify.allCases) { kind in
                    Toggle(isOn: Binding { notifier.switches[kind] ?? true } set: { notifier.set(kind, $0) }) {
                        Text(kind.title)
                        Text(kind.detail)
                    }
                }
            }
        }
        .settingsPage()
    }
}

/// The app's light or dark for all its windows: Automatic follows the Mac.
enum Appearance {
    static func apply() {
        guard Preview.word("look") == nil else { return }     // tests/screens.py picks its own.
        NSApp.appearance = switch UserDefaults.standard.string(forKey: "appearance") {
        case "light": NSAppearance(named: .aqua)
        case "dark": NSAppearance(named: .darkAqua)
        default: nil
        }
    }
}

/// The quality the server downloads at, its queue, what happens when a download finishes and when finished ones leave
/// the list; then this Mac's own downloads.
private struct DownloadSettings: View {
    @Environment(Store.self) private var store
    @State private var failure: String?

    var body: some View {
        Form {
            if ServerParts.shared.release >= 17 { QualitySettings() }
            if ServerParts.shared.has("vpn") {     // qBittorrent runs only behind the VPN: without one, nothing downloads.
                if let away = store.away {     // Nothing here can change now, and what it last was would look as if it could.
                    Section("Downloads") { Outcome(away) }
                } else if let settings = store.settings {
                    QueueSettings(settings: settings)
                    FinishSettings(settings: settings)
                    ClearFinishedSettings(settings: settings)
                } else if let failure {
                    Section("Downloads") { Outcome(failure) }
                } else {
                    // Section titles with a progress row, so the tab has its shape before the values arrive.
                    ForEach(["Queue", "When a Download Finishes", "Finished Downloads"], id: \.self) { title in
                        Section(title) { ProgressView().controlSize(.small).frame(maxWidth: .infinity) }
                    }
                }
            }
            OnThisMacSettings()
        }
        .settingsPage()
        .task(id: store.reloads) {
            guard ServerParts.shared.has("vpn") else { return }
            do {
                store.noteSettings(try await Helper.call("settings"))
                failure = nil
            } catch {
                failure = error.localizedDescription
            }
        }
    }
}

/// The quality the server downloads movies and shows at, which Radarr and Sonarr take from the profile Seerr requests
/// with: the same on every device. "Custom" stands for a profile set up some other way, until a choice is made. Left out
/// on a server that downloads neither.
private struct QualitySettings: View {
    @Environment(Store.self) private var store
    @State private var quality: DownloadQuality?
    @State private var failure: String?
    /// The kind shown, where the server has both ("kind:shows" for tests/screens.py).
    @State private var shown = Preview.word("kind") == "shows" ? "shows" : "movies"
    /// The change on its way, shown at once: the kind, "choice", "size", "hdr" or "remux", and its value.
    @State private var asked: (kind: String, option: String, value: String)?

    var body: some View {
        Group {
            if let away = store.away {
                Section("Download Quality") { Outcome(away) }
            } else if let quality {
                if quality.hasAny {
                    Section("Download Quality") {
                        if quality.movies != nil, quality.shows != nil {
                            Picker("Kind", selection: $shown) {
                                Text("Movies").tag("movies")
                                Text("TV Shows").tag("shows")
                            }
                            .pickerStyle(.segmented)
                            .labelsHidden()
                        }
                        let kind = quality.movies == nil ? "shows" : quality.shows == nil ? "movies" : shown
                        if let now = quality.kind(kind) { rows(kind, now) }
                    }
                }
            } else if let failure {
                Section("Download Quality") { Outcome(failure) }
            } else {
                Section("Download Quality") { ProgressView().controlSize(.small).frame(maxWidth: .infinity) }
            }
        }
        .task(id: store.reloads) {
            do {
                quality = try await Helper.call("quality", timeout: 20)
                failure = nil
            } catch {
                failure = error.localizedDescription
            }
        }
    }

    /// The quality, then File Size, HDR and Remux within it (from a helper of release 19 on), each saying what it does
    /// under its name.
    @ViewBuilder private func rows(_ kind: String, _ now: DownloadQuality.Kind) -> some View {
        if let choice = now.choice {
            Picker(selection: binding(kind, "choice", String(choice))) {
                if choice == 0 { Text(DownloadQuality.name(0)).tag("0") }
                ForEach(DownloadQuality.choices, id: \.self) { Text(DownloadQuality.name($0)).tag(String($0)) }
            } label: {
                Text("Quality")
                Text(now.explanation)
            }
            .disabled(asked != nil)
            if let size = now.size {
                Picker(selection: binding(kind, "size", size)) {
                    if !DownloadQuality.sizes.contains(size) { Text(DownloadQuality.name(size: size)).tag(size) }
                    ForEach(DownloadQuality.sizes, id: \.self) { Text(DownloadQuality.name(size: $0)).tag($0) }
                } label: {
                    Text("File Size")
                    Text((now.sizeHint(asked.flatMap { $0.kind == kind && $0.option == "size" ? $0.value : nil } ?? size)
                        .map { $0 + ". " } ?? "") + now.sizeExplanation)
                }
                .disabled(asked != nil)
            }
            if let hdr = now.hdr {
                Picker(selection: binding(kind, "hdr", hdr)) {
                    if !DownloadQuality.hdrs.contains(hdr) { Text(DownloadQuality.name(hdr: hdr)).tag(hdr) }
                    ForEach(DownloadQuality.hdrs, id: \.self) { Text(DownloadQuality.name(hdr: $0)).tag($0) }
                } label: {
                    Text("HDR")
                    Text(now.hdrExplanation)
                }
                .disabled(asked != nil)
            }
            if let remux = now.remux, choice != 0 {     // A profile set up by hand has its own remuxes, if any.
                Toggle(isOn: Binding(get: { remuxAsked(kind) ?? remux }, set: { save(kind, "remux", $0 ? "true" : "false") })) {
                    Text("Remux")
                    Text(now.remuxExplanation)
                }
                .disabled(asked != nil || ![2160, 1080].contains(choice))
            }
        } else {
            LabeledContent("Quality", value: "Unknown")
            if let problem = now.problem { Outcome(problem) }
        }
    }

    private func remuxAsked(_ kind: String) -> Bool? {
        asked.flatMap { $0.kind == kind && $0.option == "remux" ? $0.value == "true" : nil }
    }

    /// An option's value, or the change on its way.
    private func binding(_ kind: String, _ option: String, _ value: String) -> Binding<String> {
        Binding(get: { asked.flatMap { $0.kind == kind && $0.option == option ? $0.value : nil } ?? value },
                set: { save(kind, option, $0) })
    }

    private func save(_ kind: String, _ option: String, _ value: String) {
        guard asked == nil else { return }
        asked = (kind, option, value)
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

/// This Mac's downloads: the size Download takes, the next episode, watched ones leaving, and the room they take.
private struct OnThisMacSettings: View {
    @AppStorage("downloadQuality") private var quality = "ask"
    @AppStorage("downloadNextEpisode") private var nextEpisode = false
    @AppStorage("removeWatched") private var removeWatched = "never"
    @State private var space = (movies: 0, shows: 0, books: 0)
    @State private var free: Int64 = 0
    @State private var isRemovingAll = false
    /// A Remove watched rule that would remove some at once, waiting for the person's yes,
    /// with how many it was asked with.
    @State private var asking: (rule: String, count: Int)?
    private var downloads: Downloaded { .shared }

    var body: some View {
        let total = space.movies + space.shows + space.books
        Section {
            SpaceUsed(space: space, free: free)
            Picker(selection: $quality) {
                Text("Ask each time").tag("ask")
                Text("Best for this Mac").tag("best")
                Text("Original").tag("original")
                Text("1080p").tag("1080")
                Text("720p").tag("720")
            } label: {
                let best = DownloadChoice.suited == 0 ? "the original" : "\(DownloadChoice.suited)p"
                Text("Quality")
                Text("Best for this Mac is \(best), HDR kept.")
            }
            Toggle(isOn: $nextEpisode) {
                Text("Download next episode")
                Text("When you finish a downloaded episode")
            }
            Picker(selection: Binding(get: { removeWatched }, set: choose)) {
                Text("Never").tag("never")
                Text("Right away").tag("now")
                Text("After 1 day").tag("1")
                Text("After 7 days").tag("7")
                Text("After 30 days").tag("30")
            } label: {
                Text("Remove watched")
                Text("From this Mac only. Your place stays.")
            }
            HStack {
                Spacer()
                Button("Remove All Downloads…", role: .destructive) { isRemovingAll = true }.disabled(total == 0)
            }
        } header: {
            Text("On This Mac")
        }
        // Read again as downloads come and go.
        .task(id: downloads.titles.map(\.bytes).reduce(0, +)) { measure() }
        .task {
            // tests/screens.py: "remove:now" marks the first download watched once it has come and picks Right away:
            // the question.
            guard let rule = Preview.word("remove") else { return }
            while downloads.titles.isEmpty, !Task.isCancelled { try? await Task.sleep(for: .seconds(1)) }
            for title in downloads.titles { downloads.watched(title.kept.id) }
            choose(rule)
        }
        .confirmationDialog(asking.map { "Remove \($0.count) watched download\($0.count == 1 ? "" : "s")?" } ?? "",
                            isPresented: Binding(get: { asking != nil }, set: { if !$0 { asking = nil } }),
                            presenting: asking) { choice in
            Button("Remove \(choice.count)", role: .destructive) { save(choice.rule) }
        } message: { choice in
            Text("\(choice.count == 1 ? "It leaves" : "They leave") this Mac only. Your place and the library stay.")
        }
        .confirmationDialog("Remove all downloads from this Mac?", isPresented: $isRemovingAll) {
            Button("Remove All", role: .destructive) {
                downloads.removeAll()
                measure()
            }
        } message: {
            Text("\(fileSize(total)) comes off this Mac. Your place and the library stay.")
        }
    }

    /// Saved at once when nothing would go now; else asked first.
    private func choose(_ rule: String) {
        let count = downloads.watched(removedBy: rule).count
        if count == 0 { save(rule) } else { asking = (rule, count) }
    }

    private func save(_ rule: String) {
        removeWatched = rule
        downloads.sweep()
        measure()
    }

    private func measure() {
        (space, free) = (downloads.space(), Downloaded.free)
    }
}

/// How much the downloads take, by kind, against the room left on this Mac, as macOS's own storage bar draws it. A kind
/// that takes none is left out.
private struct SpaceUsed: View {
    let space: (movies: Int, shows: Int, books: Int)
    let free: Int64

    var body: some View {
        let parts = [("Movies", space.movies, Color.blue), ("Shows", space.shows, Color.purple), ("Books", space.books, Color.orange)]
            .filter { $0.1 > 0 }
        let used = parts.reduce(0) { $0 + $1.1 }
        let whole = max(Double(used) + Double(free), 1)
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text(fileSize(used)).font(.title3.weight(.semibold))
                Spacer()
                Text("\(fileSize(Int(free))) free").foregroundStyle(.secondary)
            }
            GeometryReader { proxy in
                HStack(spacing: 2) {
                    ForEach(parts, id: \.0) { part in
                        // A sliver at least, so a kind that takes little still shows.
                        part.2.frame(width: max(proxy.size.width * Double(part.1) / whole, 4))
                    }
                    Spacer(minLength: 0)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(.fill.tertiary)
                .clipShape(.rect(cornerRadius: 4))
            }
            .frame(height: 14)
            if !parts.isEmpty {
                HStack(spacing: 14) {
                    ForEach(parts, id: \.0) { part in
                        HStack(spacing: 5) {
                            Circle().fill(part.2).frame(width: 8, height: 8)
                            Text("\(part.0) \(fileSize(part.1))")
                        }
                    }
                }
                .font(.callout)
                .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }
}

/// Saves one of qBittorrent's settings and shows what it kept, or says why not.
@MainActor private func saveSetting(_ action: String, _ fields: [String: Any], store: Store) async -> Settings? {
    do {
        let saved: Settings = try await Helper.call(action, fields)
        store.noteSettings(saved)
        return saved
    } catch {
        store.alert = changeProblem(error)
        return nil
    }
}

private func applyRow(isSaving: Bool, _ action: @escaping () -> Void) -> some View {
    HStack {
        Spacer()
        Button("Apply", action: action).buttonStyle(.borderedProminent).disabled(isSaving)
    }
}

/// The download and upload limits for everything together. Apply appears once one is edited.
struct LimitSettings: View {
    let settings: Settings
    @Environment(Store.self) private var store
    @State private var download = 0
    @State private var upload = 0
    @State private var isSaving = false

    private var isChanged: Bool { (download, upload) != (settings.downloadLimit, settings.uploadLimit) }

    var body: some View {
        Section("Speed Limits") {
            Group {
                LimitField(title: "Download", bytes: $download)
                LimitField(title: "Upload", bytes: $upload)
            }
            .onSubmit { if isChanged && !isSaving { save() } }
            // Appears only for an edit. No animation: typing causes it.
            if isChanged { applyRow(isSaving: isSaving) { save() } }
        }
        .onChange(of: settings, initial: true) { old, new in
            if old == new || (old.downloadLimit, old.uploadLimit) != (new.downloadLimit, new.uploadLimit) {
                (download, upload) = (new.downloadLimit, new.uploadLimit)
            }
            // For tests/screens: an unsaved edit, so the Apply button can be photographed.
            if old == new, Preview.word("edit") != nil { download = 5_000_000 }
        }
    }

    private func save() {
        isSaving = true
        Task {
            // Shows what qBittorrent kept, which can be a rounded limit.
            if let saved = await saveSetting("setLimits", ["download": download, "upload": upload], store: store) {
                (download, upload) = (saved.downloadLimit, saved.uploadLimit)
            }
            isSaving = false
        }
    }
}

/// How many download at once.
struct QueueSettings: View {
    let settings: Settings
    @Environment(Store.self) private var store
    @State private var count = 1
    @State private var isSaving = false

    var body: some View {
        Section("Queue") {
            LabeledContent("Downloads at once") {
                HStack(spacing: 6) {
                    Text(count, format: .number).monospacedDigit()
                    Stepper("Downloads at once", value: $count, in: 1...20).labelsHidden()
                }
            }
            if count != settings.activeDownloads {
                applyRow(isSaving: isSaving) {
                    isSaving = true
                    Task {
                        _ = await saveSetting("setActive", ["count": count], store: store)
                        isSaving = false
                    }
                }
            }
        }
        .onChange(of: settings.activeDownloads, initial: true) { _, new in
            count = new + (Preview.word("edit") != nil && count == 1 ? 1 : 0)     // tests/screens: an unsaved edit.
        }
    }
}

/// What happens when a download finishes. Always applied by hand: a change once cleaned up finished downloads.
struct FinishSettings: View {
    let settings: Settings
    @Environment(Store.self) private var store
    @State private var sharing = false
    @State private var usesRatio = false
    @State private var ratio = 1.0
    @State private var usesHours = false
    @State private var hours = 24.0
    @State private var isSaving = false

    private var isChanged: Bool {
        sharing != settings.sharing || (sharing && (
            (usesRatio ? ratio : nil) != settings.ratio || (usesHours ? hours : nil) != settings.hours))
    }

    var body: some View {
        Section("When a Download Finishes") {
            Picker("Then", selection: $sharing) {
                Text("Stop right away").tag(false)
                Text("Keep sharing, then stop").tag(true)
            }
            .pickerStyle(.radioGroup)
            if sharing {
                // Each field sits in its toggle's row, so turning one on doesn't move the rows below.
                stopRow("Stop at a ratio", $usesRatio) {
                    TextField("Ratio", value: $ratio, format: .number.precision(.fractionLength(0...2))).frame(width: 60)
                }
                stopRow("Stop after some time", $usesHours) {
                    TextField("Hours", value: $hours, format: .number.precision(.fractionLength(0))).frame(width: 60)
                    Text("hours").foregroundStyle(.secondary)
                }
                if usesRatio && usesHours {
                    Text("Stops at whichever comes first.").foregroundStyle(.secondary)
                }
            }
            if !settings.finishRuleIsSafe {
                Outcome("qBittorrent is set to remove finished downloads. Applying a choice here changes that to stopping them.")
            }
            if !settings.cleanupIsOff {
                Outcome("Radarr and Sonarr remove a download, files and all, once it’s in your library and stopped. Applying a choice here turns that off.")
            }
            applyRow(isSaving: isSaving) {
                isSaving = true
                Task {
                    _ = await saveSetting("setFinish", ["sharing": sharing,
                                                        "ratio": sharing && usesRatio ? min(max(ratio, 0.1), 10) : NSNull(),
                                                        "hours": sharing && usesHours ? min(max(hours.rounded(), 1), 720) : NSNull()],
                                          store: store)
                    isSaving = false
                }
            }
            .disabled(isSaving || (sharing && !usesRatio && !usesHours)
                      || (!isChanged && settings.finishRuleIsSafe && settings.cleanupIsOff))
        }
        .onChange(of: settings, initial: true) { old, new in
            if old == new || (old.sharing, old.ratio, old.hours) != (new.sharing, new.ratio, new.hours) {
                sharing = new.sharing
                (usesRatio, ratio) = (new.ratio != nil, new.ratio ?? 1)
                (usesHours, hours) = (new.hours != nil, new.hours ?? 24)
            }
        }
    }

    private func stopRow(_ title: String, _ isOn: Binding<Bool>, @ViewBuilder field: () -> some View) -> some View {
        LabeledContent(title) {
            HStack {
                if isOn.wrappedValue { field().labelsHidden().multilineTextAlignment(.trailing) }
                Toggle(title, isOn: isOn).labelsHidden().toggleStyle(.switch)
            }
        }
    }
}

/// When finished downloads leave the Finished list, for every app: the server's helper takes them off at its next read.
/// A choice that would clear some at once asks first, with how many.
struct ClearFinishedSettings: View {
    let settings: Settings
    @Environment(Store.self) private var store
    /// The choice waiting for the person's yes, fixed with the count it was asked with.
    @State private var asking: (days: Int, count: Int)?
    @State private var isSaving = false

    var body: some View {
        Section {
            Picker("Clear from the list", selection: Binding(get: { settings.clearFinishedDays ?? 0 }, set: choose)) {
                ForEach(ClearFinished.choices, id: \.self) { Text(ClearFinished.name($0)).tag($0) }
            }
            .disabled(isSaving || settings.clearFinishedDays == nil)
            Text(settings.clearFinishedDays == nil ? "\(Helper.serverName) needs an update for this." : ClearFinished.explanation)
                .font(.callout)
                .foregroundStyle(.secondary)
        } header: {
            Text("Finished Downloads")
        }
        .confirmationDialog(asking.map { ClearFinished.question($0.count) } ?? "",
                            isPresented: Binding(get: { asking != nil }, set: { if !$0 { asking = nil } }),
                            presenting: asking) { choice in
            Button("Clear \(choice.count)") { save(choice.days) }
        } message: { choice in
            Text("From now on, a download leaves the list \(choice.days) days after it finishes. " + ClearFinished.explanation)
        }
        .task {
            // tests/screens.py: "clear:30" picks After 30 Days: the question, with how many it clears now.
            guard let days = Preview.number("clear") else { return }
            try? await Task.sleep(for: .seconds(3))
            choose(days)
        }
    }

    private func choose(_ days: Int) {
        let count = ClearFinished.due(store.list?.downloads ?? [], days: days).count
        if count > 0 { asking = (days, count) } else { save(days) }
    }

    private func save(_ days: Int) {
        isSaving = true
        Task {
            _ = await saveSetting("setClearFinished", ["days": days], store: store)
            isSaving = false
            await store.refresh()     // The list without the ones it took off.
        }
    }
}

struct VPNSettings: View {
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
                if let failure, store.serverNow == .answering { Outcome(failure) }
                if let change = vpn.change, change.state == .failed || change.state == .done && Date.now.timeIntervalSince1970 - change.time < 600 {
                    Outcome(change.message, isDone: change.state == .done)
                }
                if !vpn.location.isEmpty { LabeledContent("Location", value: vpn.location) }
                if vpn.port > 0 {
                    LabeledContent("Incoming port", value: "\(vpn.port)" + (vpn.portMatches ? "" : " (not yet in qBittorrent)"))
                        .monospacedDigit()
                }
                if !vpn.country.isEmpty {     // A WireGuard tunnel is one server, with no country to pick.
                    LabeledContent("Country") {
                        HStack {
                            // Appears once another country is picked; the change itself still needs confirming.
                            if country != vpn.country {
                                Button("Change Country…") { confirming = .country }
                                    .buttonStyle(.borderedProminent)
                                    .disabled(isChanging)
                            }
                            Picker("Country", selection: $country) {
                                if !vpn.countries.contains(country) { Text(country).tag(country) }
                                ForEach(vpn.countries, id: \.self) { Text($0).tag($0) }
                            }
                            .labelsHidden()
                            .fixedSize()
                            .disabled(isChanging)
                        }
                    }
                }
            } else if let failure {
                header(symbol: "exclamationmark.shield.fill", tint: .orange) { Text(failure).foregroundStyle(.secondary) }
            } else {
                header(symbol: nil, tint: .secondary) { EmptyView() }
            }
        }
        .whileOnShow(id: store.reloads) {
            while !Task.isCancelled {
                if vpn == nil || Store.isOnShow { await load() }
                try? await Task.sleep(for: .seconds(isChanging ? 5 : 20))
            }
        }
        .confirmationDialog(confirming == .country ? "Change the VPN to \(country)?" : "Reconnect the VPN?",
                            item: $confirming) { action in
            Button(action == .country ? "Change Country" : "Reconnect") { send(action) }
        } message: { action in
            Text(action == .country
                 ? "Downloads stop for a few minutes while the VPN changes. If \(country) does not connect, it goes back to \(vpn?.country ?? "the old country")."
                 : "Downloads stop for a few minutes while the VPN reconnects.")
        }
    }

    /// Whether it is connected and whether downloads only go through it, readable at a glance. Grey while a change someone
    /// asked for runs, whose words it then has, and unknown once a read failed or Docker stopped, so an old green shield
    /// never looks current.
    private func status(_ vpn: VPN) -> some View {
        let (symbol, tint): (String, Color) = !vpn.healthy ? ("xmark.shield.fill", .red)
            : vpn.protected ? ("checkmark.shield.fill", .green) : ("exclamationmark.shield.fill", .orange)
        let isUnknown = !vpn.isChanging && (failure != nil || store.serverNow != .answering)
        return header(symbol: vpn.isChanging ? nil : isUnknown ? "questionmark" : symbol, tint: isUnknown || isChanging ? .secondary : tint) {
            VStack(alignment: .leading, spacing: 2) {
                Text(vpn.isChanging ? vpn.place : isUnknown ? "Unknown" : vpn.healthy ? "Connected" : "Not connected")
                    .font(.title3.weight(.semibold))
                if !isUnknown {
                    Text(vpn.isChanging ? "Downloads wait until it’s done" : vpn.protected ? "Only through the VPN" : "VPN protection needs checking")
                        .foregroundStyle(vpn.protected || isChanging ? AnyShapeStyle(.secondary) : AnyShapeStyle(Look.amber))
                }
            }
            Spacer(minLength: 12)
            Button("Reconnect…") { confirming = .reconnect }.disabled(isChanging)
        }
    }

    /// A round status badge, then the rest of the row. No symbol means loading, or changing.
    private func header(symbol: String?, tint: Color, @ViewBuilder content: () -> some View) -> some View {
        HStack(spacing: 12) {
            ZStack {
                Circle().fill(tint.opacity(0.15))
                if let symbol {
                    Image(systemName: symbol).font(.system(size: 20, weight: .semibold)).foregroundStyle(tint)
                } else {
                    ProgressView().controlSize(.small)
                }
            }
            .frame(width: 40, height: 40)
            content()
        }
        .padding(.vertical, 4)
    }

    private func load() async {
        do {
            let new: VPN = try await Helper.call("vpn", timeout: 40)
            if country.isEmpty || country == vpn?.country { country = new.country }
            if vpn == nil, Preview.word("edit") != nil { country = "Netherlands" }     // For tests/screens.
            (vpn, failure) = (new, nil)
        } catch {
            // A read can fail while it changes, as its parts are made anew.
            if !isChanging, !Task.isCancelled { failure = error.localizedDescription }
        }
    }

    private func send(_ action: Action) {
        let wanted = country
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

/// The app's own settings. They are kept on this Mac, so they show even while the server is down.
struct AppSettings: View {
    /// Only the installed app can open at login. A copy in a build folder would register that folder.
    private static let isInstalled = Bundle.main.bundlePath.contains("/Applications/")

    @Environment(Store.self) private var store
    @AppStorage("showsMenuBarItem") private var showsMenuBarItem = true
    @State private var opensAtLogin = SMAppService.mainApp.status == .enabled
    /// tests/screens.py and tests/vm.py open it with uninstall:.
    @State private var isUninstalling = Preview.word("uninstall") != nil

    var body: some View {
        Section("Prism") {
            Toggle("Show in Menu Bar", isOn: $showsMenuBarItem)
            if Self.isInstalled || Preview.screen != nil {
                Toggle("Open at Login", isOn: Binding(get: { opensAtLogin }, set: { wanted in
                    guard Self.isInstalled else { return }
                    do {
                        try wanted ? SMAppService.mainApp.register() : SMAppService.mainApp.unregister()
                    } catch {
                        store.alert = error.localizedDescription
                    }
                    opensAtLogin = SMAppService.mainApp.status == .enabled
                }))
            }
            if Self.isInstalled || Preview.isOn {
                // Prism, and the server setup made on this Mac, all of it: Uninstall.swift.
                HStack {
                    Spacer()
                    Button("Uninstall Prism…", role: .destructive) { isUninstalling = true }
                        .disabled(Setup.shared.isGoing)
                }
            }
        }
        .sheet(isPresented: $isUninstalling) { UninstallSheet() }
    }
}
