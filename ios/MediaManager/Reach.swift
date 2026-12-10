import Network
import SwiftUI

/// Whether the server can be reached, so the screens open straight into what is on this phone instead of waiting on
/// calls nobody will answer. Offline at once when there is no network. Otherwise a `ping` decides, which the front
/// door answers itself: when the network changes, when the app comes to the front, when a call goes unanswered, and
/// every 15 seconds while offline. While offline the helper isn't called at all (Helper.call), but for the ping.
@Observable final class Reach {
    static let shared = Reach()

    private(set) var isOnline = true
    /// When the server last answered, kept for the next launch.
    private(set) var since = UserDefaults.standard.object(forKey: "reachSince") as? Date {
        didSet { UserDefaults.standard.set(since, forKey: "reachSince") }
    }
    private(set) var isChecking = false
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
                if !isOnline, hasNetwork { await check() }
            }
        }
    }

    /// Asks the server whether it is there. Helper.call notes what came of it.
    func check() async {
        guard hasNetwork else { return }
        // One at a time: a second waits for the first's answer.
        guard !isChecking else {
            while isChecking { try? await Task.sleep(for: .milliseconds(200)) }
            return
        }
        isChecking = true
        defer { isChecking = false }
        let _: Nothing? = try? await Helper.call("ping", timeout: 4)
    }

    /// A reply came: any reply, a refusal too (a helper older than `ping` refuses it).
    func answered() {
        since = .now
        Pictures.shared.retry()
        guard !isOnline else { return }
        isOnline = true
        // Back: everything is read again, places go to Jellyfin, and downloads waiting for the server start.
        Task { await Store.shared.refreshEverything() }
        Task { await Preferences.shared.load() }     // Then what changed here meanwhile goes up.
        Downloaded.shared.appeared()
        Downloaded.shared.reachable()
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

    private func networkChanged(_ has: Bool) {
        hasNetwork = has
        if has { Task { await check() } } else { isOnline = false }
    }
}
