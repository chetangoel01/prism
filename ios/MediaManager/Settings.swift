import SwiftUI

/// The pages Settings opens, one view each, so another page or group can be added beside them.
enum SettingsPage: String, Hashable {
    case server, services, devices, playback, remembered, downloads, books, typeface, bookPlaces, discover, notifications
    case movieQuality, showQuality, about

    /// The pages under this one, from Settings' own: Services is in the server's page, and so on.
    var path: [SettingsPage] {
        switch self {
        case .services, .movieQuality, .showQuality: [.server, self]
        case .remembered: [.playback, .remembered]
        case .typeface: [.books, .typeface]
        case .bookPlaces: [.books, .bookPlaces]
        default: [self]
        }
    }
}

/// Settings, behind Home's gear (on an iPad, the server popover's Settings…): the server and its own settings, what is
/// kept on the server for every device (playback, books, Discover), and what is this phone's own: downloads,
/// notifications, the appearance and its connection; then About Prism, with the privacy policy and credits.
struct SettingsScreen: View {
    @Environment(Store.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var path: [SettingsPage]
    @State private var devices: [Devices.Device]?
    /// The server's download quality, read on its page and changed there or on each kind's own.
    @State private var quality: DownloadQuality?
    @State private var isForgetting = false
    @AppStorage("appearance") private var appearance = Appearance.automatic

    /// "settings:<page>" opens that page, for tests/phone-screens.py.
    init(opening: [SettingsPage]? = nil) {
        _path = State(initialValue: opening ?? Preview.word("settings").flatMap(SettingsPage.init)?.path ?? [])
    }

    var body: some View {
        NavigationStack(path: $path) {
            List {
                Section { NavigationLink(value: SettingsPage.server) { ServerCard() } }
                Section {
                    let prefs = Preferences.shared.values
                    row(.playback, "Playback", "play.fill", .red, value: Preferences.languageName(prefs.audioLanguage) + " · "
                        + (prefs.subtitles == "off" ? "Off" : Preferences.languageName(prefs.subtitleLanguage)))
                    row(.downloads, "Downloads", "arrow.down", .blue,
                        value: Downloaded.shared.overCellular ? "Cellular Too" : "Wi-Fi Only")
                    if ServerParts.shared.has("books") { row(.books, "Books", "book.fill", .orange) }
                    if ServerParts.shared.offersVideo { row(.discover, "Discover", "sparkles", .purple) }
                }
                Section {
                    row(.notifications, "Notifications", "bell.fill", .pink, value: Notify.summary)
                    Picker(selection: $appearance) {
                        ForEach(Appearance.allCases) { Text($0.name).tag($0) }
                    } label: {
                        Label { Text("Appearance") } icon: { SettingsIcon(symbol: "circle.lefthalf.filled", color: .indigo) }
                    }
                }
                Section {
                    row(.devices, "Devices", "laptopcomputer.and.iphone", .green, value: devices.map { "\($0.count)" })
                    LabeledContent("Connected As", value: Helper.pairing?.name ?? "")
                    Button("Disconnect…", role: .destructive) { isForgetting = true }
                        .confirmationDialog("Disconnect from \(Helper.serverName)?", isPresented: $isForgetting, titleVisibility: .visible) {
                            Button("Disconnect", role: .destructive) { Task { await disconnect() } }
                        } message: {
                            Text(Reach.shared.isOnline
                                 ? "This \(Helper.device) forgets its key, and \(Helper.serverName) stops listing it. To use it again, connect it and allow it on another device."
                                 : "This \(Helper.device) forgets its key. \(Helper.serverName) isn’t answering, so it keeps listing this \(Helper.device) until it’s removed in Settings → Devices on another device.")
                        }
                } header: {
                    Text("This " + Helper.device)
                } footer: {
                    Text("Playback, Books and Discover are kept on \(Helper.serverName), so your \(Helper.device == "iPad" ? "iPhone" : "iPad") and Macs use the same. The rest is just for this \(Helper.device).")
                }
                Section { row(.about, "About Prism", "info", .gray) }
            }
            // A solid bar, so a row going under the title doesn't show through it. The title is inline, as on the
            // iPad's sheet: a solid bar hides a large one.
            .toolbarBackground(Color(.systemGroupedBackground), for: .navigationBar)
            .toolbarBackgroundVisibility(.visible, for: .navigationBar)
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done", systemImage: "checkmark") { dismiss() } }
            }
            .navigationDestination(for: SettingsPage.self) { page in
                switch page {
                case .server: ServerSettings(quality: $quality)
                case .movieQuality: QualityPage(kind: "movies", quality: $quality)
                case .showQuality: QualityPage(kind: "shows", quality: $quality)
                case .services: ServicesSettings()
                case .devices: DeviceSettings(devices: $devices)
                case .playback: PlaybackSettings()
                case .remembered: RememberedPicks()
                case .downloads: DownloadSettings()
                case .books: BookSettings()
                case .typeface: TypefaceList()
                case .bookPlaces: BookPlaces()
                case .discover: DiscoverSettings()
                case .notifications: NotificationSettings()
                case .about: AboutPage()
                }
            }
            .task {
                async let preferences: Void = Preferences.shared.load()
                async let vpn: Void = store.loadVPN()
                async let read: Void = loadDevices()
                _ = await (preferences, vpn, read)
            }
        }
        // Over Settings and its pages, rather than closing it to show over the tabs.
        .modifier(AllowsRequests())
    }

    private func row(_ page: SettingsPage, _ title: String, _ symbol: String, _ color: Color, value: String? = nil) -> some View {
        NavigationLink(value: page) {
            LabeledContent {
                if let value { Text(value) }
            } label: {
                Label { Text(title) } icon: { SettingsIcon(symbol: symbol, color: color) }
            }
        }
    }

    private func loadDevices() async {
        if let read: Devices = try? await Helper.call("devices") { devices = read.devices }
    }

    /// The server takes its key away too, where it can be reached: offline, this phone forgets it all the same, and
    /// Connect says the server still lists it.
    private func disconnect() async {
        let server = Helper.serverName
        await Downloaded.shared.sendPlaces()     // While its key still works: another server couldn't take them.
        var told = false
        if let id = Helper.pairing?.id {
            let removed: Nothing? = try? await Helper.call("removeDevice", ["id": id], timeout: 8)
            told = removed != nil
        }
        Connection.shared.forget()
        // A poll can meet the removed key first and say another device removed it; the person did it themselves.
        Connection.shared.notice = told ? nil
            : Connection.Notice(symbol: "exclamationmark.triangle", title: "\(server) still lists this \(Helper.device)",
                                message: "It didn’t answer. Remove this \(Helper.device) in Settings → Devices on another device.")
    }
}

/// Light or dark for the whole app, or as the phone is: this phone's own.
enum Appearance: String, CaseIterable, Identifiable {
    case automatic, light, dark
    var id: Self { self }
    var name: String { rawValue.capitalized }
    var scheme: ColorScheme? { self == .light ? .light : self == .dark ? .dark : nil }
}

/// A white symbol on a coloured rounded square, as iOS Settings draws its rows' icons.
struct SettingsIcon: View {
    let symbol: String
    let color: Color

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: 15, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: 30, height: 30)
            .background(color.gradient, in: .rect(cornerRadius: 7, style: .continuous))
    }
}

/// A section's title, marked as one kept on the server for every device.
struct AllDevicesHeader: View {
    let title: String
    init(_ title: String) { self.title = title }

    var body: some View {
        HStack(spacing: 8) {
            Text(title)
            Text("All Devices")
                .font(.caption.weight(.medium))
                .foregroundStyle(Color.secondary)     // Not the header's own grey made fainter still.
                .padding(.horizontal, 8)
                .padding(.vertical, 2)
                .background(.fill.tertiary, in: .capsule)
        }
    }
}

/// The server at the top of Settings: whether it answers, how fast it downloads and where its VPN comes out, or when it
/// last answered.
private struct ServerCard: View {
    @Environment(Store.self) private var store
    @Environment(\.dynamicTypeSize) private var size
    /// Half the height of a letter: how far the dot's middle is above the line.
    @ScaledMetric(relativeTo: .subheadline) private var rise: CGFloat = 5

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: "server.rack")
                .font(.system(size: 26, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 60, height: 60)
                .background(Color.blue.gradient, in: .rect(cornerRadius: 14, style: .continuous))
            VStack(alignment: .leading, spacing: 3) {
                Text(Helper.serverName).font(.title2.weight(.semibold)).foregroundStyle(Color.primary)
                    .lineLimit(size.isAccessibilitySize ? 2 : 1)
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Circle().fill(Reach.shared.isOnline ? Color.green : .secondary).frame(width: 8, height: 8)
                        .alignmentGuide(.firstTextBaseline) { [rise] in $0[VerticalAlignment.center] + rise }
                    // Its numbers roll while it has one line. In larger text it breaks between its two parts.
                    if size > .xLarge { Facts(status) } else { Text(status).monospacedDigit().contentTransition(.numericText()) }
                }
                if !Reach.shared.isOnline {
                    if let since = Reach.shared.since { Text(lastAnswered(since)) }
                } else if let vpn = store.vpn, !store.vpnIsUnknown, ServerParts.shared.has("vpn") {
                    if vpn.isChanging {
                        Text("VPN: " + vpn.place)
                    } else if !vpn.healthy {
                        Text("VPN not connected").foregroundStyle(Color.amber)
                    } else if let place = [vpn.country, vpn.location].first(where: { !$0.isEmpty }) {
                        Text("VPN in " + place)
                    }
                }
            }
            .font(.subheadline)
            .foregroundStyle(.secondary)
        }
        .padding(.vertical, 6)
        .animation(Motion.layout, value: status)
        .accessibilityElement(children: .combine)
    }

    private var status: String {
        guard Reach.shared.isOnline else { return "Offline" }
        if let list = store.downloads, list.downloadSpeed > 0 { return "Connected · ↓ " + speed(list.downloadSpeed) }
        return ServerParts.shared.has("vpn") ? "Connected · Idle" : "Connected"
    }
}
