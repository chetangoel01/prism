import Network
import SwiftUI

/// Before this TV has a key: the server, found on the home network or its address typed once with the remote, then
/// Connect, which asks the server and waits while an iPhone, iPad or Mac already connected allows it by its number, as
/// the iPhone's Connect does. A Mac's pairing code still connects at once.
struct ConnectFlow: View {
    enum Step: Equatable {
        case address, server(URL), waiting(URL, Helper.Asking), code(URL)
    }

    @State private var connection = Connection.shared
    @State private var step: Step

    init() {
        _step = State(initialValue: Connection.shared.server.map { .server($0) } ?? .address)
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            switch step {
            case .address:
                AddressScreen(server: connection.server) { server in
                    connection.server = server
                    step = .server(server)
                }
            case .server(let server):
                ServerScreen(server: server, asked: { step = .waiting(server, $0) }, useCode: { step = .code(server) },
                             change: { step = .address })
            case .waiting(let server, let asking):
                WaitingScreen(server: server, asking: asking) { step = .server(server) }
            case .code(let server):
                CodeScreen(server: server) { step = .server(server) }
            }
        }
        .animation(.smooth, value: step)
    }
}

/// Where the server is: found on the home network, or its address there typed (or its tailnet address and port, or its
/// ts.net name).
private struct AddressScreen: View {
    let server: URL?
    let picked: (URL) -> Void
    @State private var text = ""
    @State private var isRefused = false
    @State private var nearby = Nearby()
    /// The address it opened with, so a server found later takes the focus only while nothing else is typed.
    @State private var opened = ""
    @FocusState private var focus: Spot?

    private enum Spot: Hashable { case found(String), address }

    var body: some View {
        VStack(spacing: 40) {
            Header(title: "Connect to Your Server", line: "Choose your server, or type its address on your home network.")
            Group {
                if nearby.servers.isEmpty {
                    HStack(spacing: 16) {
                        ProgressView()
                        Text("Looking for servers on this network…").foregroundStyle(.secondary)
                    }
                } else {
                    VStack(spacing: 20) {
                        ForEach(nearby.servers) { found in
                            Button { picked(found.address) } label: {
                                Text(found.name).frame(width: 800)
                            }
                            .focused($focus, equals: .found(found.id))
                        }
                    }
                }
            }
            .frame(minHeight: 90)
            TextField("192.168.1.20", text: $text)
                .keyboardType(.URL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .onSubmit(done)
                .onChange(of: text) { isRefused = false }
                .focused($focus, equals: .address)
                .frame(width: 900)
            if isRefused {
                Text("That isn’t an address Prism can use. Type the server’s address on your home network, such as 192.168.1.20.")
                    .font(.callout).foregroundStyle(.orange).multilineTextAlignment(.center).frame(width: 900)
            }
            Button("Continue", action: done).buttonStyle(.borderedProminent).disabled(text.isEmpty)
        }
        .onAppear {
            if text.isEmpty, let server { text = server.host().map { host in server.port.map { "\(host):\($0)" } ?? host } ?? "" }
            opened = text
            nearby.start()
        }
        // The server found takes the focus from the address, which the focus starts on while it looks.
        .onChange(of: nearby.servers.first?.id) {
            if let first = nearby.servers.first?.id, text == opened { focus = .found(first) }
        }
        .onDisappear { nearby.stop() }
    }

    private func done() {
        if let address = Connection.serverAddress(text) { picked(address) } else { isRefused = true }
    }
}

/// The servers that say on this network where their door for TVs is (Bonjour's _prism-tv._tcp, with the server's
/// address and port in its text), while Connect looks. As the Google TV's.
@Observable private final class Nearby {
    struct Server: Identifiable, Hashable {
        let name: String
        let address: URL
        var id: String { name }
    }

    private(set) var servers: [Server] = []
    private var browser: NWBrowser?

    func start() {
        guard browser == nil else { return }
        let browser = NWBrowser(for: .bonjourWithTXTRecord(type: "_prism-tv._tcp", domain: nil), using: .tcp)
        browser.browseResultsChangedHandler = { [weak self] results, _ in
            MainActor.assumeIsolated {     // Its queue is the main one.
                self?.servers = results.compactMap(Nearby.server).sorted { $0.name < $1.name }
            }
        }
        browser.start(queue: .main)
        self.browser = browser
    }

    /// A server as Bonjour says it: its name, and the address and port of its door for TVs.
    private static func server(_ result: NWBrowser.Result) -> Server? {
        guard case .service(let name, _, _, _) = result.endpoint, case .bonjour(let text) = result.metadata,
              let ip = text["ip"], let port = text["port"], Helper.Pins.isAddress(ip), !ip.contains(":"),
              let address = Connection.serverAddress("https://\(ip):\(port)") else { return nil }
        return Server(name: name, address: address)
    }

    func stop() {
        browser?.cancel()
        browser = nil
        servers = []
    }
}

/// The server picked: whether it answers, its name, and Connect.
private struct ServerScreen: View {
    let server: URL
    let asked: (Helper.Asking) -> Void
    let useCode: () -> Void
    let change: () -> Void
    @State private var connection = Connection.shared
    @State private var hello: Helper.Hello?
    @State private var trouble: String?
    @State private var isAsking = false
    @State private var failure: String?
    @FocusState private var isConnectFocused: Bool
    /// A preview's "join:1" asks once, as Connect would.
    private static var hasAsked = false

    private var name: String { hello?.name ?? connection.name(of: server) ?? server.host() ?? server.absoluteString }
    /// Its door for TVs on the home network, rather than the tailnet's.
    private var isHome: Bool { Helper.Pins.applies(server) }

    var body: some View {
        ZStack {
            PosterWall(posters: hello?.posters ?? [])
            VStack(spacing: 44) {
                Header(title: "Prism", line: "Your movies and shows from \(name), on this Apple TV.")
                Group {
                    if let trouble {
                        Label(trouble, systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                            .multilineTextAlignment(.center)
                            .frame(maxWidth: 1000)
                    } else if let hello {
                        let owner = hello.owner ?? ""
                        let tailnet = isHome ? " · on this network"
                            : owner.isEmpty ? " · on your tailnet" : " · on your tailnet as \(person(owner))"
                        HStack(spacing: 12) {
                            Circle().fill(.green).frame(width: 14, height: 14)
                            Text("\(Text(hello.name).fontWeight(.semibold))\(Text(tailnet).foregroundStyle(.secondary))")
                        }
                        .padding(.horizontal, 28)
                        .padding(.vertical, 14)
                        .background(.regularMaterial, in: .capsule)
                    } else {
                        ProgressView()
                    }
                }
                .frame(minHeight: 70)
                if let notice = connection.notice {
                    Text(notice).font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
                }
                HStack(spacing: 40) {
                    if trouble == nil {
                        Button(action: connect) {
                            if isAsking { ProgressView() } else { Text("Connect") }
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(hello == nil || isAsking)
                        .focused($isConnectFocused)
                    } else {
                        Button("Try Again") { Task { await check() } }.buttonStyle(.borderedProminent)
                    }
                    Button("Use a Code", action: useCode)
                    Button("Change Server", action: change)
                }
            }
            .padding(80)
        }
        .defaultFocus($isConnectFocused, true)
        .onChange(of: hello != nil) { if hello != nil { isConnectFocused = true } }
        .task(id: server) {
            while !Task.isCancelled {
                await check()
                try? await Task.sleep(for: .seconds(15))
            }
        }
        .alert("Couldn’t Connect", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
            Button("OK") {}
        } message: {
            Text(failure ?? "")
        }
    }

    private func check() async {
        do {
            let hello = try await Helper.hello(server)
            self.hello = hello
            // Before the Apple TV app, the server refused a TV's ask with no reason it could show.
            guard hello.version != nil, hello.kinds?.contains("appletv") == true else {
                trouble = "\(hello.name) runs an older Prism. Update it by running setup on it again, or connect with a code from Prism on a Mac."
                return
            }
            trouble = nil
            if Preview.word("join") != nil, !Self.hasAsked {
                Self.hasAsked = true
                connect()
            }
        } catch Helper.Failure.otherAccount(let message), Helper.Failure.refused(let message) {
            trouble = message
        } catch is Helper.OldServer {
            trouble = "\(name) runs an older Prism. Connect with a code from Prism on a Mac."
        } catch is CancellationError {
        } catch {
            trouble = isHome ? "\(name) isn’t answering. Check that it’s on, and on the same network as this Apple TV."
                : "\(name) isn’t answering. Check that Tailscale is on, on this Apple TV, and on the server."
        }
    }

    private func connect() {
        isAsking = true
        connection.notice = nil
        Task {
            do {
                asked(try await Helper.join(server, name: UIDevice.current.name, model: Helper.device))
            } catch {
                failure = error.localizedDescription
            }
            isAsking = false
        }
    }
}

/// Asked: the number to check on the device that allows it, until it does.
private struct WaitingScreen: View {
    let server: URL
    let asking: Helper.Asking
    let done: () -> Void
    @State private var connection = Connection.shared
    @State private var unanswered = 0

    var body: some View {
        VStack(spacing: 44) {
            Header(title: "Allow This Apple TV",
                   line: "Open Prism on \(devices("or").map { "your " + $0 } ?? "your iPhone, iPad or Mac"). Check it shows this number, then choose Allow.")
            DigitTiles(number: asking.number)
            HStack(spacing: 16) {
                ProgressView()
                Text(unanswered >= 2 ? "The server isn’t answering. Still waiting…" : "Waiting for Allow…")
            }
            .foregroundStyle(.secondary)
            Button("Cancel", role: .cancel) {
                cancel()
                done()
            }
        }
        .onAppear { UIApplication.shared.isIdleTimerDisabled = true }
        .onDisappear { UIApplication.shared.isIdleTimerDisabled = false }
        .task { await wait() }
    }

    /// "iPhone or Mac": each kind of device that has a key.
    private func devices(_ joined: String) -> String? {
        let words = [("mac", "Mac"), ("iphone", "iPhone"), ("ipad", "iPad")].compactMap { kind, word -> String? in
            (asking.devices[kind] ?? 0) > 0 ? word : nil
        }
        guard let last = words.last else { return nil }
        return words.count == 1 ? last : words.dropLast().joined(separator: ", ") + " \(joined) " + last
    }

    private func cancel() {
        let asking = asking, server = server
        Task { await Helper.cancel(server, asking) }
    }

    private func wait() async {
        while !Task.isCancelled {
            let answer: Helper.Answer
            do {
                answer = try await Helper.answer(server, asking)
                unanswered = 0
            } catch is CancellationError {
                return
            } catch {
                unanswered += 1
                if Date.now.timeIntervalSince1970 > asking.expires { return finish("The server stopped answering. Ask again once it’s back.") }
                try? await Task.sleep(for: .seconds(2))
                continue
            }
            switch answer.state {
            case "allowed":
                guard let key = answer.key, let id = answer.id, let device = answer.name else { return finish("That request expired. Ask again.") }
                let hello = try? await Helper.hello(server)
                Helper.keep(Helper.Pairing(server: server, key: key, id: id, name: device, serverName: hello?.name, owner: hello?.owner,
                                           pin: Helper.Pins.shared.seen(server)))
                connection.paired()
                return
            case "denied":
                return finish(answer.by.map { "\($0) didn’t allow this Apple TV." } ?? "This Apple TV wasn’t allowed to connect.")
            case "expired": return finish("That request expired. Ask again.")
            default: continue
            }
        }
    }

    private func finish(_ notice: String) {
        connection.notice = notice
        done()
    }
}

/// A Mac's pairing code (Settings → Devices → Add with a Code), typed with the remote.
private struct CodeScreen: View {
    let server: URL
    let done: () -> Void
    @State private var code = ""
    @State private var isPairing = false
    @State private var failure: String?

    var body: some View {
        VStack(spacing: 40) {
            Header(title: "Use a Code", line: "On a Mac, open Prism’s Settings, then Devices, and choose Add with a Code. Type the code it shows.")
            TextField("ABCD-EFGH", text: $code)
                .textInputAutocapitalization(.characters)
                .autocorrectionDisabled()
                .frame(width: 600)
                .onSubmit(pair)
            if let failure { Text(failure).font(.callout).foregroundStyle(.orange).multilineTextAlignment(.center).frame(width: 900) }
            HStack(spacing: 40) {
                Button(action: pair) { if isPairing { ProgressView() } else { Text("Connect") } }
                    .buttonStyle(.borderedProminent)
                    .disabled(code.isEmpty || isPairing)
                Button("Cancel", role: .cancel, action: done)
            }
        }
    }

    private func pair() {
        isPairing = true
        failure = nil
        Task {
            do {
                try await Helper.pair(server: server, code: code.uppercased(), name: UIDevice.current.name)
                Connection.shared.paired()
            } catch {
                failure = error.localizedDescription
            }
            isPairing = false
        }
    }
}

private struct Header: View {
    let title: String
    let line: String

    var body: some View {
        VStack(spacing: 18) {
            AppMark(size: 120)
            Text(title).font(.title.bold())
            Text(line).font(.headline).fontWeight(.regular).foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 1100)
        }
    }
}

private struct DigitTiles: View {
    let number: String

    var body: some View {
        HStack(spacing: 22) {
            ForEach(Array(number.enumerated()), id: \.offset) { _, digit in
                Text(String(digit))
                    .font(.system(size: 92, weight: .bold))
                    .frame(width: 130, height: 165)
                    .background(.regularMaterial, in: .rect(cornerRadius: 34, style: .continuous))
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(number.map(String.init).joined(separator: " "))
    }
}

/// The server's newest posters, dim behind Connect.
private struct PosterWall: View {
    let posters: [String]

    var body: some View {
        GeometryReader { space in
            let width = space.size.width / 9
            VStack(spacing: 16) {
                ForEach(0 ..< 3, id: \.self) { row in
                    HStack(spacing: 16) {
                        ForEach(0 ..< 10, id: \.self) { column in
                            let index = row * 10 + column
                            Artwork(id: posters.isEmpty ? nil : "tmdb:" + posters[index % posters.count], title: "", symbol: "film", radius: 16)
                                .frame(width: width)
                        }
                    }
                    .offset(x: row % 2 == 0 ? -width / 2 : 0)
                }
            }
            .frame(width: space.size.width, height: space.size.height)
        }
        .opacity(posters.isEmpty ? 0 : 0.28)
        .overlay { LinearGradient(colors: [.black.opacity(0.3), .black.opacity(0.9)], startPoint: .top, endPoint: .bottom) }
        .ignoresSafeArea()
        .animation(.easeOut(duration: 0.6), value: posters.isEmpty)
    }
}
