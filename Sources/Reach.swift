import Network
import SwiftUI

/// Whether the server can be reached, so the window opens straight into what is on this Mac instead of waiting on
/// calls nobody will answer. Offline at once when there is no network. Otherwise a `ping` decides: when the network
/// changes, when a call goes unanswered, and every 15 seconds while offline with a window on show. While offline the
/// helper isn't run at all (Helper.call), but for the ping. As the iPhone's Reach; Store.refresh reads everything
/// again once it is back.
@Observable final class Reach {
    static let shared = Reach()

    private(set) var isOnline = true
    /// When the server last answered, kept for the next launch. Nothing on a Mac that has never reached a server.
    private(set) var since = UserDefaults.standard.object(forKey: "reachSince") as? Date {
        didSet { UserDefaults.standard.set(since, forKey: "reachSince") }
    }
    private(set) var isChecking = false
    /// Whether a ping has come back, answered or not, since launch: Connect waits for it, so a Mac whose ssh works never
    /// shows Connect while the first one is on its way.
    private(set) var hasChecked = false
    @ObservationIgnored private var hasNetwork = true
    /// Low Data Mode is on: nothing is read ahead that a screen doesn't show (Screens).
    @ObservationIgnored private(set) var isFrugal = false
    @ObservationIgnored private let monitor = NWPathMonitor()

    private init() {
        monitor.pathUpdateHandler = { path in
            let has = path.status == .satisfied, frugal = path.isConstrained
            Task { @MainActor in
                Reach.shared.isFrugal = frugal
                Reach.shared.networkChanged(has)
            }
        }
        monitor.start(queue: .main)
        Task {
            while true {
                try? await Task.sleep(for: .seconds(15))
                if !isOnline, hasNetwork, Store.isOnShow { await check() }
            }
        }
    }

    /// Asks the server whether it is there: ssh gives up after 5 seconds. Helper.call notes what came of it.
    func check() async {
        guard hasNetwork else { return }
        // One at a time: a second waits for the first's answer.
        guard !isChecking else {
            while isChecking { try? await Task.sleep(for: .milliseconds(200)) }
            return
        }
        isChecking = true
        defer { isChecking = false }
        let _: Nothing? = try? await Helper.call("ping", timeout: 10)
        hasChecked = true
    }

    /// A reply came: any reply, a refusal too (a helper older than `ping` refuses it).
    func answered() {
        since = .now
        Pictures.shared.retry()
        guard !isOnline else { return }
        isOnline = true
        Downloaded.shared.reachable()     // A download cut off by the server going away starts again.
        Task { await Preferences.shared.load() }     // Then what changed here meanwhile goes up.
    }

    /// A call asked then went unanswered. The ping's own says the server is away; another's is checked first, as one
    /// call can take too long on its own. Nothing, if the server has answered since it was asked.
    func unanswered(_ action: String, asked: Date) {
        if let since, since > asked { return }
        if action == "ping" {
            isOnline = false
        } else if isOnline {
            Task { await check() }
        }
    }

    /// Another device removed this Mac: as if it had never reached the server, so the window opens on Connect.
    func forget() {
        since = nil
        isOnline = false
    }

    private func networkChanged(_ has: Bool) {
        hasNetwork = has
        if has { Task { await check() } } else { isOnline = false }
    }
}
