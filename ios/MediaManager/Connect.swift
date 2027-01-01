import dnssd
import Network
import SwiftUI
import VisionKit

/// Before this phone has a key: find the server, ask it to connect, and wait while a device already connected allows
/// it. A Mac's code still pairs at once, scanned, typed, or from a link the Camera app opens.
struct ConnectFlow: View {
    /// A request to connect, waiting for its answer.
    struct Waiting {
        let server: URL
        let hello: Helper.Hello?
        let asking: Helper.Asking
    }

    @State private var connection = Connection.shared
    @State private var waiting: Waiting?
    @State private var name = UIDevice.current.name
    @State private var isScanning = false
    @State private var isTyping = false
    @State private var isAddressing = false
    @State private var isPairing = false
    @State private var failure: String?

    // "scan:1" is a phone whose camera reads codes, which the simulator's never does.
    private var canScan: Bool {
        Preview.word("scan") != nil || DataScannerViewController.isSupported && DataScannerViewController.isAvailable
    }

    /// Find, with the server picked pushed over it: back is the system's own, and going back forgets the notice.
    private var path: Binding<[URL]> {
        Binding(get: { connection.server.map { [$0] } ?? [] }, set: { path in
            if path.isEmpty { connection.notice = nil }
            connection.server = path.last
        })
    }

    var body: some View {
        NavigationStack(path: path) {
            FindScreen(scan: canScan ? { isScanning = true } : nil) { isAddressing = true }
                .navigationDestination(for: URL.self) { server in
                    Group {
                        if let waiting, waiting.server == server {
                            WaitingScreen(waiting: waiting, useCode: useCode) { self.waiting = nil }
                        } else {
                            ConnectScreen(server: server, useCode: useCode) { waiting = $0 }
                        }
                    }
                    .animation(Motion.layout, value: waiting?.asking)
                }
        }
        .overlay {
            if isPairing {
                ProgressView().controlSize(.large)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(.ultraThinMaterial)
            }
        }
        .alert("Couldn’t Connect", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
            Button("OK") {}
        } message: {
            Text(failure ?? "")
        }
        .sheet(isPresented: $isTyping) {
            EnterCode(name: $name, server: connection.server) { server, code in pair(server, code) }
        }
        .sheet(isPresented: $isAddressing) {
            EnterAddress { connection.server = $0 }
        }
        .fullScreenCover(isPresented: $isScanning) {
            ScanCode(name: $name, server: connection.server) { server, code in
                isScanning = false
                pair(server, code)
            }
        }
        .task {
            switch Preview.word("find") {
            case "address": isAddressing = true
            case "scan": isScanning = true
            default: break
            }
        }
        .task(id: connection.link?.code) {
            if let link = connection.link {
                connection.link = nil
                pair(link.server, link.code)
            }
        }
    }

    private func useCode() {
        if canScan { isScanning = true } else { isTyping = true }
    }

    private func pair(_ server: URL, _ code: String) {
        isTyping = false
        isPairing = true
        Task {
            do {
                try await Helper.pair(server: server, code: code, name: name.isEmpty ? Helper.device : name)
                connection.paired(welcome: true)
            } catch {
                failure = error.localizedDescription
            }
            isPairing = false
        }
    }
}

/// No server yet: the ones that say where they are on this network, a Mac's code, or an address typed.
private struct FindScreen: View {
    /// Nil where the camera can't read codes.
    let scan: (() -> Void)?
    let enterAddress: () -> Void
    @Environment(\.dynamicTypeSize) private var size
    @Environment(\.scenePhase) private var phase
    @State private var nearby = Nearby()
    /// Long enough that a server on this network would have answered.
    @State private var hasLooked = false

    var body: some View {
        List {
            Section {
                Header(subtitle: "Watch, download and request from your own media server.")
                    .frame(maxWidth: .infinity)
                    .listRowBackground(Color.clear)
            }
            Section {
                ForEach(nearby.servers) { server in
                    NavigationLink(value: server.url) {
                        Label {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(server.name)
                                // Its address when another has its name, else its Mac's model.
                                let detail = nearby.servers.count(where: { $0.name == server.name }) > 1 ? server.address : server.model
                                if !detail.isEmpty { Text(detail).font(.subheadline).foregroundStyle(.secondary) }
                            }
                        } icon: {
                            SettingsIcon(symbol: "server.rack", color: .blue)
                        }
                    }
                    // Grey, as the page is white over its glow.
                    .listRowBackground(Color(.secondarySystemBackground))
                }
                if nearby.servers.isEmpty {
                    looking.listRowBackground(Color(.secondarySystemBackground))
                }
            } header: {
                Text("Nearby")
            } footer: {
                // The server can only be a Mac or a Linux computer, so the phone points there. README's own address,
                // which local/scan.sh allows.
                Text("No server yet? Prism on a Mac sets one up, or [one line in Terminal](https://github.com/chetangoel01/prism/blob/main/README.md#a-server-of-your-own) on a Mac or a Linux computer.")
            }
        }
        .scrollContentBackground(.hidden)
        .scrollBounceBehavior(.basedOnSize)
        .frame(maxWidth: 560)
        .frame(maxWidth: .infinity)
        .background(alignment: .top) {
            Glow().containerRelativeFrame(.vertical) { height, _ in height * 0.56 }.ignoresSafeArea()
        }
        // A line over the buttons once the text is so large that the page scrolls under them.
        .scrollEdgeEffectStyle(size.isAccessibilitySize ? .hard : .soft, for: .bottom)
        .safeAreaBar(edge: .bottom) {
            VStack(spacing: 14) {
                if let scan {
                    Button(action: scan) { Label("Scan Code", systemImage: "qrcode.viewfinder").frame(maxWidth: .infinity) }
                        .buttonStyle(.glassProminent)
                    Button("Enter Address", action: enterAddress).buttonStyle(.borderless)
                } else {
                    Button(action: enterAddress) { Text("Enter Address").frame(maxWidth: .infinity) }.buttonStyle(.glassProminent)
                }
            }
            .controlSize(.large)
            .fontWeight(.semibold)
            .padding(.horizontal, 24)
            .padding(.bottom, 16)
            .frame(maxWidth: 480)
        }
        // Its name, for the back button's menu on the server picked; the page's own title is the header.
        .navigationTitle("Servers")
        .toolbar(.hidden, for: .navigationBar)
        .onAppear { nearby.start() }
        .onDisappear { nearby.stop() }
        // Back from Settings, where Local Network may be on now.
        .onChange(of: phase) {
            if phase == .active, nearby.isBlocked {
                nearby.stop()
                nearby.start()
            }
        }
        .task {
            try? await Task.sleep(for: .seconds(Preview.isOn ? 3 : 8))
            hasLooked = true
        }
    }

    /// In place of the servers while there are none: that it's looking, after a while what to check, or that the system
    /// keeps them from it.
    @ViewBuilder private var looking: some View {
        if nearby.isBlocked {
            VStack(alignment: .leading, spacing: 3) {
                Text("Local Network is off")
                Text("Prism can’t see the servers near you until you turn it on in Settings.")
                    .font(.subheadline).foregroundStyle(.secondary)
                Button("Open Settings") { UIApplication.shared.open(URL(string: UIApplication.openSettingsURLString)!) }
                    .font(.subheadline.weight(.semibold))
                    .buttonStyle(.borderless)
                    .padding(.top, 4)
            }
        } else {
            HStack(spacing: 14) {
                ProgressView()
                VStack(alignment: .leading, spacing: 3) {
                    Text("Looking for servers")
                    if hasLooked {
                        Text("None yet. Check that yours is on, and on the same network as this \(Helper.device), or enter its address.")
                            .font(.subheadline).foregroundStyle(.secondary)
                    }
                }
            }
            .animation(Motion.layout, value: hasLooked)
        }
    }
}

/// Prism servers on this network, as their front doors say with Bonjour: each one's name, its Mac's model, and the
/// address the phone connects to. The tailnet's door says its tailnet address (_mediamanager._tcp); the door on the home
/// network, for TVs and for a phone without Tailscale, its address on this network (_prism-tv._tcp). A server with both
/// is listed once: at its tailnet address while Tailscale is on, else at its home network's.
@Observable private final class Nearby {
    struct Server: Identifiable, Hashable {
        let name, model: String
        let url: URL
        var id: URL { url }
        /// "100.64.0.9:4172", to tell apart two servers with one name.
        var address: String { [url.host() ?? "", url.port.map(String.init) ?? ""].filter { !$0.isEmpty }.joined(separator: ":") }
    }

    private(set) var servers: [Server] = []
    /// Local Network is off for Prism, so the system tells it of none.
    private(set) var isBlocked = false
    @ObservationIgnored private var browsers: [NWBrowser] = []
    /// What each service last found.
    @ObservationIgnored private var results: [String: Set<NWBrowser.Result>] = [:]
    private static let tailnet = "_mediamanager._tcp", home = "_prism-tv._tcp"

    func start() {
        // "find:none" and "find:blocked" show the page with no server near it, and with Local Network off.
        let shown = Preview.word("find")
        isBlocked = shown == "blocked"
        guard browsers.isEmpty, shown != "none", shown != "blocked" else { return }
        for type in [Self.tailnet, Self.home] {
            let browser = NWBrowser(for: .bonjourWithTXTRecord(type: type, domain: nil), using: .tcp)
            browser.browseResultsChangedHandler = { results, _ in
                Task { @MainActor in
                    self.results[type] = results
                    self.found()
                }
            }
            browser.stateUpdateHandler = { state in
                let isBlocked = if case .waiting(.dns(let code)) = state { Int(code) == kDNSServiceErr_PolicyDenied } else { false }
                Task { @MainActor in self.isBlocked = isBlocked }
            }
            browser.start(queue: .main)
            browsers.append(browser)
        }
    }

    func stop() {
        browsers.forEach { $0.cancel() }
        browsers = []
        results = [:]
    }

    /// One row for each server, however many times it is advertised: Bonjour names a second advertisement under a name
    /// already taken "Studio (2)", whether it is the same server again or another.
    private func found() {
        var byAddress: [URL: Server] = [:]
        for (type, found) in results {
            for result in found {
                // The address goes through the same parsing as one typed, and must be a tailnet address in plain http, or an
                // address on this network in https: never a name, which anyone on this network could advertise as a public
                // address. The stand-in's are on 127.0.0.1.
                guard case .service(let name, _, _, _) = result.endpoint, case .bonjour(let record) = result.metadata,
                      let ip = record["ip"], Helper.Pins.isAddress(ip), !ip.contains(":"),
                      let url = Connection.serverAddress(type == Self.home ? "https://\(ip):\(record["port"] ?? "4173")"
                                                                           : "\(ip):\(record["port"] ?? "4172")"),
                      type == Self.home ? Helper.isHome(url) : url.scheme == "http" && Helper.needsTailscale(url) else { continue }
                byAddress[url] = Server(name: name.replacing(/\ \(\d+\)$/, with: ""), model: record["model"] ?? "", url: url)
            }
        }
        // A server on both, by its name and model: the way this phone can reach it now.
        let shown = Dictionary(grouping: byAddress.values) { [$0.name, $0.model] }.values.flatMap { same -> [Server] in
            let tailnet = same.filter { !Helper.isHome($0.url) }, home = same.filter { Helper.isHome($0.url) }
            guard let first = tailnet.first, !home.isEmpty else { return same }
            return Tailscale.isOn(for: first.url) ? tailnet : home
        }
        servers = shown.sorted { ($0.name, $0.address) < ($1.name, $1.address) }
        for server in servers { Connection.shared.heard[server.url] = server.name }
    }
}

/// A server picked: who it is, with its newest posters, and Connect. Or why it can't be reached.
private struct ConnectScreen: View {
    enum Trouble: Equatable {
        case tailscaleOff, otherAccount(String), refused(String), old, quiet
    }

    let server: URL
    let useCode: () -> Void
    let asked: (ConnectFlow.Waiting) -> Void
    @State private var connection = Connection.shared
    @State private var hello: Helper.Hello?
    @State private var trouble: Trouble?
    @State private var isAsking = false
    @State private var failure: String?
    @Environment(\.scenePhase) private var phase
    /// A preview's "join:1" asks once, as Connect would.
    private static var hasAsked = false

    private var name: String? { hello?.name ?? connection.name(of: server) }

    var body: some View {
        OnboardingPage(posters: trouble == nil && connection.notice == nil ? hello?.posters ?? [] : []) {
            Header(subtitle: "Your movies, shows and books from \(serverName(name, server)), at home and away.")
            VStack(spacing: 12) {
                if let trouble { TroubleCard(trouble: trouble, name: name, server: server) }
                if let notice = connection.notice {
                    Card(symbol: notice.symbol, title: notice.title, message: notice.message)
                } else if trouble == nil {
                    if let hello { Online(hello: hello) } else { ProgressView().frame(height: 40) }
                }
            }
            .padding(.top, 28)
        } actions: {
            switch trouble {
            case .tailscaleOff, .otherAccount:
                Button(action: Tailscale.open) { Text("Open Tailscale").frame(maxWidth: .infinity) }.buttonStyle(.glassProminent)
            case .quiet:
                Button { Task { await check() } } label: { Text("Try Again").frame(maxWidth: .infinity) }.buttonStyle(.glassProminent)
            case .refused:
                Button { Task { await check() } } label: { Text("Try Again").frame(maxWidth: .infinity) }.buttonStyle(.glassProminent)
                Button(action: useCode) { Label("Use a Code Instead", systemImage: "qrcode") }.buttonStyle(.borderless)
            case .old:
                Button(action: useCode) { Label("Use a Code Instead", systemImage: "qrcode").frame(maxWidth: .infinity) }
                    .buttonStyle(.glassProminent)
                Button("Try Again") { Task { await check() } }.buttonStyle(.borderless)
            case nil:
                Button(action: connect) {
                    Group { if isAsking { ProgressView() } else { Text("Connect") } }.frame(maxWidth: .infinity)
                }
                .buttonStyle(.glassProminent)
                .disabled(hello == nil || isAsking)
                Button(action: useCode) { Label("Use a Code Instead", systemImage: "qrcode") }.buttonStyle(.borderless)
            }
        }
        // Read again now and then while it shows, so a rename or the server stopping shows here too.
        .task(id: server) {
            while !Task.isCancelled {
                await check()
                try? await Task.sleep(for: .seconds(15))
            }
        }
        // Back in the app, it may have been renamed, stopped or started meanwhile.
        .onChange(of: phase) { if phase == .active { Task { await check() } } }
        .alert("Couldn’t Connect", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
            Button("OK") {}
        } message: {
            Text(failure ?? "")
        }
    }

    private func check() async {
        guard !Helper.needsTailscale(server) || Tailscale.isOn(for: server) else {
            trouble = .tailscaleOff
            return
        }
        do {
            let hello = try await Helper.hello(server)
            self.hello = hello
            // A server from before joining has no version, and can't take Connect. On the home network, nor can a door
            // from before it let in phones: it was the TVs' alone.
            guard hello.version != nil, !Helper.isHome(server) || hello.isHome && hello.kinds?.contains(Helper.kind) != false else {
                trouble = .old
                return
            }
            trouble = nil
            if Preview.word("join") != nil, !Self.hasAsked {
                Self.hasAsked = true
                connect()
            }
        } catch Helper.Failure.otherAccount(let message) {
            trouble = Helper.needsTailscale(server) ? .otherAccount(message) : .refused(message)
        } catch Helper.Failure.refused(let message) {
            trouble = .refused(message)
        } catch is Helper.OldServer {
            trouble = .old
        } catch is CancellationError {
        } catch {
            trouble = .quiet
        }
    }

    private func connect() {
        isAsking = true
        connection.notice = nil
        Task {
            do {
                asked(ConnectFlow.Waiting(server: server, hello: hello, asking: try await Helper.join(server, name: UIDevice.current.name, model: Helper.device)))
            } catch Helper.Failure.otherAccount(let message) {
                trouble = Helper.needsTailscale(server) ? .otherAccount(message) : .refused(message)
            } catch Helper.Failure.noAnswer {
                trouble = .quiet
            } catch is Helper.OldServer {
                trouble = .old
            } catch {
                failure = error.localizedDescription
            }
            isAsking = false
        }
    }
}

/// The server answered: its name, and whose tailnet this phone found it on, or that it's on the home network or over the
/// internet.
private struct Online: View {
    let hello: Helper.Hello
    @Environment(\.dynamicTypeSize) private var size

    var body: some View {
        // On one line, or at the largest text sizes over several.
        let shape = size.isAccessibilitySize ? AnyShape(.rect(cornerRadius: 20, style: .continuous)) : AnyShape(.capsule)
        HStack(spacing: 6) {
            Circle().fill(.green).frame(width: 8, height: 8)
            let owner = hello.owner ?? ""
            let tailnet = hello.isPublic ? " · over the internet" : hello.isHome ? " · on your home network"
                : owner.isEmpty ? " · on your tailnet" : " · on your tailnet as \(person(owner))"
            Text("\(Text(hello.name).fontWeight(.medium))\(Text(tailnet).foregroundStyle(.secondary))")
        }
        .font(.subheadline)
        .lineLimit(size.isAccessibilitySize ? nil : 1)
        .minimumScaleFactor(size.isAccessibilitySize ? 1 : 0.8)
        .padding(.horizontal, 16)
        .padding(.vertical, 9)
        .background(Color(.secondarySystemGroupedBackground), in: shape)
        .overlay { shape.stroke(.quaternary, lineWidth: 0.5) }
        .shadow(color: .black.opacity(0.06), radius: 8, y: 2)
    }
}

/// What happened and what to do about it, beside a symbol.
private struct Card: View {
    let symbol, title, message: String

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: symbol)
                .font(.title3)
                .keepsToItsRoom()
                .foregroundStyle(.orange)
                .frame(width: 40, height: 40)
                .background(.orange.opacity(0.14), in: .rect(cornerRadius: 10, style: .continuous))
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.headline)
                Text(message).font(.subheadline).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(18)
        .background(Color(.secondarySystemGroupedBackground), in: .rect(cornerRadius: 24, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: 24, style: .continuous).strokeBorder(.quaternary, lineWidth: 0.5) }
        .shadow(color: .black.opacity(0.05), radius: 10, y: 3)
    }
}

/// Why the server can't be reached or won't take this phone.
private struct TroubleCard: View {
    let trouble: ConnectScreen.Trouble
    let name: String?
    let server: URL

    var body: some View { Card(symbol: symbol, title: title, message: message) }

    private var symbol: String {
        switch trouble {
        case .tailscaleOff: "shield.slash"
        case .otherAccount: "person.crop.circle.badge.exclamationmark"
        case .refused: "exclamationmark.triangle"
        case .old: "arrow.up.circle"
        case .quiet: "wifi.exclamationmark"
        }
    }

    private var awake: String {
        Helper.needsTailscale(server) ? "Check that it’s awake and on Tailscale."
            : Helper.isHome(server) ? "Check that it’s awake, and that this \(Helper.device) is on the same Wi-Fi."
            : "Check that it’s awake, and that this \(Helper.device) is online."
    }

    private var title: String {
        switch trouble {
        case .tailscaleOff: "Tailscale is off"
        case .otherAccount: "Another Tailscale account"
        case .refused: "\(serverName(name, server)) can’t connect this \(Helper.device)"
        case .old: "\(serverName(name, server)) runs an older Prism"
        case .quiet: "\(serverName(name, server)) isn’t answering"
        }
    }

    private var message: String {
        switch trouble {
        case .tailscaleOff: "This \(Helper.device) reaches \(serverName(name, server)) through Tailscale. Turn it on, then come back here."
        case .otherAccount(let message), .refused(let message): message
        case .old:
            Helper.isHome(server) ? "On the home network it lets in only TVs. Update it by running setup on it again, or connect with Tailscale."
                : "Update it by running setup on it again, or connect with a code from Prism on a Mac."
        case .quiet:
            // When it last answered, if it is the server this phone was connected to.
            if Connection.last?.server == server, let since = Reach.shared.since {
                "\(lastAnswered(since)). \(awake)"
            } else {
                awake
            }
        }
    }
}

/// Whether this phone is on its tailnet, and the Tailscale app.
enum Tailscale {
    /// An IPv4 address in 100.64.0.0/10 on a tunnel: some carriers use that range on cellular, which isn't one. The
    /// stand-in on 127.0.0.1 needs no tailnet, and a preview's "tailscale:off" says there is none.
    static func isOn(for server: URL) -> Bool {
        if Preview.word("tailscale") == "off" { return false }
        if server.host() == "127.0.0.1" { return true }
        return Interfaces.addresses(prefix: "utun").contains { $0 >> 22 == 0x191 }
    }

    /// The app if it opens, else its App Store page.
    static func open() {
        UIApplication.shared.open(URL(string: "tailscale://")!) { opened in
            if !opened { UIApplication.shared.open(URL(string: "https://apps.apple.com/app/tailscale/id1470499037")!) }
        }
    }
}

/// The IPv4 addresses on this device's network interfaces whose names start as given.
private enum Interfaces {
    static func addresses(prefix: String) -> [UInt32] {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0, let first = list else { return [] }
        defer { freeifaddrs(list) }
        return sequence(first: first) { $0.pointee.ifa_next }.compactMap { item in
            guard String(cString: item.pointee.ifa_name).hasPrefix(prefix), let address = item.pointee.ifa_addr,
                  address.pointee.sa_family == UInt8(AF_INET) else { return nil }
            return address.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { UInt32(bigEndian: $0.pointee.sin_addr.s_addr) }
        }
    }

    /// Whether this device has a cellular connection to download over: always an iPhone, an iPad only with one.
    static var hasCellular: Bool { Helper.device == "iPhone" || !addresses(prefix: "pdp_ip").isEmpty }
}

/// Asked: the number to look for on another device, until one of them answers.
private struct WaitingScreen: View {
    let waiting: ConnectFlow.Waiting
    let useCode: () -> Void
    let done: () -> Void
    @State private var connection = Connection.shared
    /// Polls that got no answer in a row: after two, the server is said not to answer.
    @State private var unanswered = 0
    @Environment(\.dynamicTypeSize) private var size

    private var name: String? { waiting.hello?.name ?? connection.name(of: waiting.server) }

    var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                HStack(spacing: 16) {
                    Image(systemName: Helper.kind)
                        .font(.system(size: 26))
                        .foregroundStyle(.blue)
                        .frame(width: 58, height: 58)
                        .background(.blue.opacity(0.12), in: .rect(cornerRadius: 16, style: .continuous))
                    HStack(spacing: 5) {
                        ForEach(0 ..< 3, id: \.self) { _ in Circle().fill(.tertiary).frame(width: 5, height: 5) }
                    }
                    Image(systemName: allowing)
                        .font(.system(size: 24))
                        .frame(width: 58, height: 58)
                        .background(.fill.tertiary, in: .rect(cornerRadius: 16, style: .continuous))
                }
                .padding(.bottom, 30)
                Text("Allow This \(Helper.device)").font(.largeTitle.bold()).multilineTextAlignment(.center)
                Text("Open Prism on \(devices("or").map { "your " + $0 } ?? "another device"). Check it shows this number, then choose Allow.")
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.top, 10)
                DigitTiles(number: waiting.asking.number, size: 60).padding(.top, 32)
                HStack(spacing: 8) {
                    ProgressView()
                    Text(unanswered >= 2 ? "\(serverName(name, waiting.server)) isn’t answering. Still waiting…" : "Waiting for Allow…")
                }
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.top, 28)
                Text("Sent to your \(devices("and") ?? "other devices")").font(.subheadline).foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.top, 4)
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 16)
            .frame(maxWidth: 480)
            .frame(maxWidth: .infinity)
        }
        .scrollBounceBehavior(.basedOnSize)
        .defaultScrollAnchor(.center, for: .alignment)
        // A line over the buttons once the text is so large that the page scrolls under them.
        .scrollEdgeEffectStyle(size.isAccessibilitySize ? .hard : .soft, for: .bottom)
        .safeAreaBar(edge: .bottom) {
            Button {
                cancel()
                done()
                useCode()
            } label: {
                Label("Use a Code Instead", systemImage: "qrcode")
            }
            .buttonStyle(.borderless)
            .controlSize(.large)
            .fontWeight(.semibold)
            .padding(.bottom, 16)
        }
        // Leaving always takes the request back: no back button or swipe, only Cancel.
        .navigationBarBackButtonHidden()
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Cancel", role: .cancel) {
                    cancel()
                    done()
                }
            }
        }
        // The key is handed out once: the phone locking while it waits would lose it.
        .onAppear { UIApplication.shared.isIdleTimerDisabled = true }
        .onDisappear { UIApplication.shared.isIdleTimerDisabled = false }
        .task { await wait() }
    }

    /// The devices that can allow it: a Mac, an iPhone or an iPad when they are all of one kind.
    private var allowing: String {
        let kinds = ["mac", "iphone", "ipad"].filter { (waiting.asking.devices[$0] ?? 0) > 0 }
        return kinds == ["mac"] ? "laptopcomputer" : kinds.count == 1 ? kinds[0] : "laptopcomputer.and.iphone"
    }

    /// "Mac, other iPhone and iPad", with "or" for "and" as asked: each kind that has a key, more than one in the plural,
    /// and "other" before this device's own kind. Nothing when none have, as Macs with their own ssh keys aren't counted.
    private func devices(_ joined: String) -> String? {
        let words = [("mac", "Mac"), ("iphone", "iPhone"), ("ipad", "iPad")].compactMap { kind, word -> String? in
            let count = waiting.asking.devices[kind] ?? 0
            guard count > 0 else { return nil }
            return (kind == Helper.kind ? "other " : "") + word + (count > 1 ? "s" : "")
        }
        guard let last = words.last else { return nil }
        return words.count == 1 ? last : words.dropLast().joined(separator: ", ") + " \(joined) " + last
    }

    private func cancel() {
        let (server, asking) = (waiting.server, waiting.asking)
        Task { await Helper.cancel(server, asking) }
    }

    private func wait() async {
        let asking = waiting.asking
        while !Task.isCancelled {
            let answer: Helper.Answer
            do {
                answer = try await Helper.answer(waiting.server, asking)
                unanswered = 0
            } catch is CancellationError {
                return
            } catch {
                // No answer for now, as when the network changes: ask again until the request runs out.
                unanswered += 1
                if Date.now.timeIntervalSince1970 > asking.expires {
                    return finish("wifi.exclamationmark", "\(serverName(name, waiting.server)) stopped answering", "Ask again once it’s back.")
                }
                try? await Task.sleep(for: .seconds(2))
                continue
            }
            switch answer.state {
            case "allowed":
                guard let key = answer.key, let id = answer.id, let device = answer.name else { return ranOut() }
                // On the home network, with the certificate it showed, which it must show from now on (Helper.Pins).
                Helper.keep(Helper.Pairing(server: waiting.server, key: key, id: id, name: device,
                                           serverName: waiting.hello?.name, owner: waiting.hello?.owner,
                                           pin: Helper.Pins.shared.seen(waiting.server)))
                connection.paired(welcome: true)
                return
            case "denied":
                return finish("hand.raised", "This \(Helper.device) wasn’t allowed",
                              "\(answer.by ?? "Another device") turned the request down. Choose Connect to ask again.")
            case "expired": return ranOut()
            default: continue
            }
        }
    }

    private func ranOut() {
        finish("clock.badge.exclamationmark", "The request ran out", "Nobody allowed it in time. Choose Connect to ask again.")
    }

    private func finish(_ symbol: String, _ title: String, _ message: String) {
        connection.notice = Connection.Notice(symbol: symbol, title: title, message: message)
        done()
    }
}

/// Connected: what the app does, whether downloads may use cellular, and Start Watching. Once, right after Connect.
struct WelcomeScreen: View {
    @State private var downloads = Downloaded.shared
    @Environment(\.dynamicTypeSize) private var size

    private var downloadLine: String {
        let height = DownloadChoice.suited
        return height > 0 ? "Downloads come in \(height)p, best for this \(Helper.device), keep their HDR and play with no connection."
            : "Downloads come as the original, best for this \(Helper.device)’s screen, and play with no connection."
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                AppMark(size: 64).padding(.top, 40).padding(.bottom, 22)
                Text("Connected to \(Helper.serverName)").font(.largeTitle.bold()).multilineTextAlignment(.center)
                VStack(alignment: .leading, spacing: 24) {
                    row("play", "Watch and listen",
                        "Movies and shows from Jellyfin and audiobooks from Audiobookshelf, picking up where you left off.")
                    row("arrow.down.to.line", "Take it with you", downloadLine)
                    row("sparkles", "Ask for more", "Request a movie or show in Discover and \(Helper.serverName) finds a copy.")
                }
                .padding(.top, 36)
                if Interfaces.hasCellular {
                    VStack(alignment: .leading, spacing: 8) {
                        Toggle(isOn: $downloads.overCellular) { Label("Download over Cellular", systemImage: "cellularbars") }
                            .tint(.green)
                            .padding(.horizontal, 18)
                            .padding(.vertical, 12)
                            .background(Color(.secondarySystemBackground), in: .rect(cornerRadius: 26, style: .continuous))
                        Text("Downloads wait for Wi-Fi unless this is on. It’s also in Settings → Downloads.")
                            .font(.footnote).foregroundStyle(.secondary).padding(.horizontal, 18)
                    }
                    .padding(.top, 32)
                }
            }
            .padding(.horizontal, 24)
            .frame(maxWidth: 480)
            .frame(maxWidth: .infinity)
        }
        .scrollBounceBehavior(.basedOnSize)
        .defaultScrollAnchor(.center, for: .alignment)
        // A line over the buttons once the text is so large that the page scrolls under them.
        .scrollEdgeEffectStyle(size.isAccessibilitySize ? .hard : .soft, for: .bottom)
        .safeAreaBar(edge: .bottom) {
            Button { Connection.shared.isWelcoming = false } label: { Text("Start Watching").frame(maxWidth: .infinity) }
                .buttonStyle(.glassProminent)
                .controlSize(.large)
                .fontWeight(.semibold)
                .padding(.horizontal, 24)
                .padding(.bottom, 16)
                .frame(maxWidth: 480)
        }
    }

    private func row(_ symbol: String, _ title: String, _ detail: String) -> some View {
        HStack(alignment: .top, spacing: 16) {
            Image(systemName: symbol)
                .font(.title3)
                .keepsToItsRoom()
                .foregroundStyle(.blue)
                .frame(width: 44, height: 44)
                .background(.blue.opacity(0.12), in: .rect(cornerRadius: 12, style: .continuous))
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.headline)
                Text(detail).font(.subheadline).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
    }
}

/// Another device asks to connect while this one is: Allow it, if it shows the same number. On an iPhone as tall as it
/// needs, on an iPad the form sheet fitted to it, and it scrolls when the text is too large for either.
struct AllowSheet: View {
    let request: JoinRequest
    let answer: (Bool) -> Void
    @State private var height: CGFloat = 420

    private var message: String {
        if request.overInternet == true {
            return "It’s asking to use \(Helper.serverName) over the internet, not from your tailnet or home network. "
                + "Allow it only if it’s yours and shows this number."
        }
        if request.atHome == true {
            return "It’s asking to use \(Helper.serverName) on your home network, where anyone on its Wi-Fi can ask. "
                + "Allow it only if it’s yours and shows this number."
        }
        let owner = Helper.pairing?.owner.map(person) ?? ""
        return owner.isEmpty ? "It’s asking to use \(Helper.serverName) from your tailnet. Allow it only if it shows this number."
            : "It’s asking to use \(Helper.serverName), signed in to Tailscale as \(owner). Allow it only if it shows this number."
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                Image(systemName: request.symbol)
                    .font(.system(size: 28))
                    .frame(width: 64, height: 64)
                    .background(.fill.tertiary, in: .rect(cornerRadius: 16, style: .continuous))
                Text("Allow “\(request.name)”?").font(.title2.bold()).multilineTextAlignment(.center).padding(.top, 18)
                Text(message).font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center).padding(.top, 8)
                DigitTiles(number: request.number, size: 50).padding(.top, 22)
                // Side by side, or stacked when the text is too large for that.
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 12) { buttons }
                    VStack(spacing: 12) { buttons }
                }
                .controlSize(.large)
                .fontWeight(.semibold)
                .padding(.top, 26)
            }
            .padding(.horizontal, 24)
            .padding(.top, 28)
            .padding(.bottom, 12)
            .frame(maxWidth: 480)
            .frame(maxWidth: .infinity)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(idealWidth: 480)
        .presentationDetents(Helper.device == "iPad" ? [.large] : [.height(height)])
        .presentationSizing(.form.fitted(horizontal: false, vertical: true))
        // Opaque, where a sheet this short is glass and the posters under it tint it.
        .presentationBackground(Color(.systemGroupedBackground))
    }

    @ViewBuilder private var buttons: some View {
        Button { answer(false) } label: { Text("Don’t Allow").frame(maxWidth: .infinity) }.buttonStyle(.glass)
        // Blue over Settings too, whose sheet tints its buttons black.
        Button { answer(true) } label: { Text("Allow").frame(maxWidth: .infinity) }.buttonStyle(.glassProminent).tint(.blue)
    }
}

/// The number two devices match, one digit a tile.
private struct DigitTiles: View {
    let number: String
    let size: CGFloat

    var body: some View {
        HStack(spacing: size * 0.17) {
            ForEach(Array(number.enumerated()), id: \.offset) { _, digit in
                Text(String(digit))
                    .font(.system(size: size * 0.72, weight: .bold))
                    .frame(width: size, height: size * 1.27)
                    .background(Color(.secondarySystemGroupedBackground), in: .rect(cornerRadius: size * 0.27, style: .continuous))
                    .overlay { RoundedRectangle(cornerRadius: size * 0.27, style: .continuous).strokeBorder(.quaternary, lineWidth: 0.5) }
                    .shadow(color: .black.opacity(0.07), radius: 10, y: 4)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(number.map(String.init).joined(separator: " "))
    }
}

/// Connect: the app's mark, its name and a line, over a glow or the server's posters, low on the page, and the buttons
/// below. It scrolls when the text is too large for it.
private struct OnboardingPage<Content: View, Actions: View>: View {
    var posters: [String] = []
    @ViewBuilder var content: Content
    @ViewBuilder var actions: Actions
    @Environment(\.dynamicTypeSize) private var size

    var body: some View {
        ScrollView {
            VStack(spacing: 0) { content }
                .padding(.horizontal, 24)
                .padding(.bottom, 8)
                .frame(maxWidth: 480)
                .frame(maxWidth: .infinity)
        }
        .scrollBounceBehavior(.basedOnSize)
        .defaultScrollAnchor(.bottom, for: .alignment)
        // A line over the buttons once the text is so large that the page scrolls under them.
        .scrollEdgeEffectStyle(size.isAccessibilitySize ? .hard : .soft, for: .bottom)
        .safeAreaBar(edge: .bottom) {
            VStack(spacing: 14) { actions }
                .controlSize(.large)
                .fontWeight(.semibold)
                .padding(.horizontal, 24)
                .padding(.top, 16)
                .padding(.bottom, 16)
                .frame(maxWidth: 480)
        }
        .background(alignment: .top) {
            ZStack(alignment: .top) {
                // At the largest text sizes the page fills the screen, and the posters would sit under its words.
                let posters = size.isAccessibilitySize ? [] : posters
                Glow().opacity(posters.isEmpty ? 1 : 0)
                PosterWall(posters: posters)
            }
            .containerRelativeFrame(.vertical) { height, _ in height * 0.56 }
            .ignoresSafeArea()
        }
    }
}

private struct Header: View {
    let subtitle: String

    var body: some View {
        VStack(spacing: 0) {
            AppMark().padding(.bottom, 22)
            Text("Prism").font(.largeTitle.bold())
            // A server's name isn't broken at its hyphen.
            // Narrower than the page, so on an iPad its two lines are about as long as each other.
            Text(subtitle.replacing("-", with: "\u{2011}")).foregroundStyle(.secondary).multilineTextAlignment(.center)
                .frame(maxWidth: 360).padding(.top, 8)
        }
    }
}

/// Soft blue and violet light behind Find and the trouble cards, where there are no posters.
private struct Glow: View {
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        GeometryReader { space in
            let width = space.size.width
            ZStack {
                Circle().fill(.blue.opacity(scheme == .dark ? 0.32 : 0.28))
                    .frame(width: width * 1.1)
                    .offset(x: -width * 0.3, y: space.size.height * 0.1)
                Circle().fill(.purple.opacity(scheme == .dark ? 0.26 : 0.2))
                    .frame(width: width * 0.9)
                    .offset(x: width * 0.4, y: space.size.height * 0.3)
            }
            .frame(width: width, height: space.size.height)
            .blur(radius: 80)
        }
        .mask(LinearGradient(stops: [.init(color: .black, location: 0.5), .init(color: .clear, location: 1)],
                             startPoint: .top, endPoint: .bottom))
        .allowsHitTesting(false)
    }
}

/// The server's newest posters, tilted, fading into the page. Shown once twelve have loaded, so it comes in whole.
private struct PosterWall: View {
    let posters: [String]
    @State private var pictures = Pictures.shared
    /// The posters loaded when the wall first showed: later ones would pop in.
    @State private var shown: [String] = []

    private var ids: [String] { posters.prefix(24).map { "small:tmdb:" + $0 } }
    private var loaded: [String] { ids.filter { pictures[$0] != nil } }

    var body: some View {
        GeometryReader { space in
            let columns = space.size.width > 600 ? 8 : 5
            let gap: CGFloat = 12
            let width = (space.size.width * 1.3 - gap * CGFloat(columns)) / CGFloat(columns)
            let rows = Int(space.size.height * 1.4 / (width * 1.5 + gap)) + 1
            VStack(spacing: gap) {
                ForEach(0 ..< rows, id: \.self) { row in
                    HStack(spacing: gap) {
                        ForEach(0 ... columns, id: \.self) { column in
                            if !shown.isEmpty, let image = pictures[shown[(row * (columns + 1) + column) % shown.count]] {
                                Image(uiImage: image).resizable().scaledToFill()
                                    .frame(width: width, height: width * 1.5)
                                    .clipShape(.rect(cornerRadius: 12, style: .continuous))
                                    .shadow(color: .black.opacity(0.18), radius: 8, y: 4)
                            }
                        }
                    }
                    .offset(x: row.isMultiple(of: 2) ? 0 : -(width + gap) / 2)
                }
            }
            .rotationEffect(.degrees(-12))
            .frame(width: space.size.width, height: space.size.height)
        }
        .clipped()
        .mask(LinearGradient(stops: [.init(color: .black, location: 0.55), .init(color: .clear, location: 1)],
                             startPoint: .top, endPoint: .bottom))
        // The status bar reads over the posters, light or dark.
        .overlay(alignment: .top) {
            LinearGradient(stops: [.init(color: Color(.systemBackground).opacity(0.9), location: 0),
                                   .init(color: Color(.systemBackground).opacity(0.7), location: 0.45),
                                   .init(color: Color(.systemBackground).opacity(0), location: 1)],
                           startPoint: .top, endPoint: .bottom)
                .frame(height: 120)
        }
        .opacity(shown.isEmpty ? 0 : 1)
        .animation(Motion.appear, value: shown.isEmpty)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .task(id: posters) {
            await withTaskGroup(of: Void.self) { group in
                for id in ids { group.addTask { await Pictures.shared.load(id) } }
                // Counted as each arrives: they can all come at once from the cache.
                for await _ in group where shown.isEmpty && loaded.count >= min(12, ids.count) { shown = loaded }
            }
        }
    }
}

/// A server's name in a sentence, or before it has said one the address it was found at. Kept on one line.
private func serverName(_ name: String?, _ server: URL) -> String {
    (name ?? server.host() ?? server.absoluteString).replacing(" ", with: "\u{00A0}")
}

/// A server's address typed: its tailnet address and port, its ts.net name, or its public address.
private struct EnterAddress: View {
    let picked: (URL) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    /// Connect pressed on an address that can't be one: the footer says what can.
    @State private var isRefused = false

    private var address: URL? { Connection.serverAddress(text) }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("100.64.0.1:4172", text: $text)
                        .textContentType(.URL)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .onSubmit(done)
                        .onChange(of: text) { isRefused = false }
                } footer: {
                    if isRefused {
                        Outcome("Use the server’s Tailscale address and port, like 100.64.0.1:4172, its ts.net name, its public address, like server.example.ts.net:8443, or at home its address on your Wi-Fi, like 192.168.1.20.")
                    } else {
                        Text("The server’s tailnet address and port or its ts.net name. Without Tailscale, its public address, or at home its address on your Wi-Fi, which works only at home.")
                    }
                }
            }
            .navigationTitle("Enter Address")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel", role: .cancel) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Connect", role: .confirm, action: done).disabled(text.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
        }
        .presentationDetents([.medium])
        // Opaque, where a sheet this short is glass by default and Find's title and rows read through it.
        .presentationBackground(Color(.systemGroupedBackground))
    }

    private func done() {
        guard let address else {
            isRefused = !text.trimmingCharacters(in: .whitespaces).isEmpty
            return
        }
        picked(address)
        dismiss()
    }
}

/// The server's address and a Mac's code, typed.
private struct EnterCode: View {
    @Binding var name: String
    let pair: (URL, String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var server: String
    @State private var code = ""

    /// Opened from a server's Connect page, with that server's address.
    init(name: Binding<String>, server: URL?, pair: @escaping (URL, String) -> Void) {
        _name = name
        _server = State(initialValue: server.map { [$0.host() ?? "", $0.port.map { ":\($0)" } ?? ""].joined() } ?? "")
        self.pair = pair
    }

    private var address: URL? { Connection.serverAddress(server) }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("100.64.0.1:4172", text: $server)
                        .textContentType(.URL)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                } header: {
                    Text("Server")
                } footer: {
                    Text("As shown under the code.")
                }
                Section("Code") {
                    TextField("ABCD-EFGH", text: $code)
                        .textInputAutocapitalization(.characters)
                        .autocorrectionDisabled()
                        .font(.body.monospaced())
                }
                Section {
                    TextField(Helper.device, text: $name)
                } header: {
                    Text("Name")
                } footer: {
                    Text("How this \(Helper.device) is listed on your other devices and in Jellyfin.")
                }
            }
            .navigationTitle("Enter Code")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel", role: .cancel) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Connect", role: .confirm) { if let address { pair(address, code) } }
                        .disabled(address == nil || code.filter(\.isLetter).count + code.filter(\.isNumber).count < 8)
                }
            }
        }
    }
}

/// The camera, looking for a Mac's pairing code, or Enter Code for one to type: a code given without a picture, such as
/// App Review's (README, "A code for App Review").
private struct ScanCode: View {
    @Binding var name: String
    let server: URL?
    let found: (URL, String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var isTyping = false

    var body: some View {
        NavigationStack {
            Scanner { found($0.server, $0.code) }
                .ignoresSafeArea()
                .navigationTitle("Scan Code")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Cancel", role: .cancel) { dismiss() } }
                    ToolbarItem(placement: .primaryAction) { Button("Enter Code") { isTyping = true } }
                }
        }
        .sheet(isPresented: $isTyping) {
            EnterCode(name: $name, server: server) { server, code in
                isTyping = false
                found(server, code)
            }
        }
    }
}

private struct Scanner: UIViewControllerRepresentable {
    let found: ((server: URL, code: String)) -> Void

    func makeUIViewController(context: Context) -> DataScannerViewController {
        let scanner = DataScannerViewController(recognizedDataTypes: [.barcode(symbologies: [.qr])],
                                                isHighlightingEnabled: true)
        scanner.delegate = context.coordinator
        try? scanner.startScanning()
        return scanner
    }

    func updateUIViewController(_ scanner: DataScannerViewController, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(found: found) }

    final class Coordinator: NSObject, DataScannerViewControllerDelegate {
        let found: ((server: URL, code: String)) -> Void
        private var done = false

        init(found: @escaping ((server: URL, code: String)) -> Void) { self.found = found }

        func dataScanner(_ scanner: DataScannerViewController, didAdd items: [RecognizedItem], allItems: [RecognizedItem]) {
            for case .barcode(let code) in items {
                guard !done, let text = code.payloadStringValue, let link = Connection.pairingLink(text) else { continue }
                done = true
                scanner.stopScanning()
                found(link)
            }
        }
    }
}
