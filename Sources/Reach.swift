import Network
import SwiftUI

/// Whether the server can be reached, so the screens open straight into what is on this device instead of waiting on
/// calls nobody will answer. A `ping` decides, which the front door answers itself: when the network changes, when a
/// call goes unanswered, when the app comes to the front or a Mac's window into view, and every 15 seconds while
/// offline (on a Mac, with a window on show or a download waiting, which goes on by itself once the server answers,
/// window or not).
///
/// A connection that drops for a moment moves nobody off a page: the server is taken for away only once nothing has
/// answered for four seconds, whether or not there is a network (`doubt`). At launch the first ping decides alone, as
/// there is no page to lose yet. While offline the helper isn't run at all (Helper.call), but for the ping: the pages
/// under the offline screen keep what they had, and what they were still waiting for comes once the server is back
/// (`cameBack`).
@Observable final class Reach {
    static let shared = Reach()

    /// At launch, as the last check left it: a device closed while away opens on the offline screen, not on tabs that
    /// would wait on the first ping to give way to it.
    private(set) var isOnline = !UserDefaults.standard.bool(forKey: "reachAway") {
        didSet { UserDefaults.standard.set(!isOnline, forKey: "reachAway") }
    }
    /// When the server last answered, kept for the next launch. Nothing on a device that has never reached a server.
    private(set) var since = UserDefaults.standard.object(forKey: "reachSince") as? Date {
        didSet { UserDefaults.standard.set(since, forKey: "reachSince") }
    }
    /// The ping on its way, and when it was sent.
    private var asking: Task<Void, Never>?
    @ObservationIgnored private var asked = Date.distantPast
    var isChecking: Bool { asking != nil }
    /// Whether a ping has come back, answered or not, since launch: the Mac's Connect waits for it, so one whose ssh
    /// works never shows Connect while the first is on its way.
    private(set) var hasChecked = false
    /// The server has answered since launch.
    @ObservationIgnored private var hasAnswered = false
    /// Asks again for a few seconds, before the server is taken for away.
    @ObservationIgnored private var leaving: Task<Void, Never>?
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
                if !isOnline, hasNetwork, Self.isAwaited { await check() }
            }
        }
        #if os(macOS)
        // Out of sight nothing asks, so a window coming into view does at once, rather than up to 15 seconds later.
        NotificationCenter.default.addObserver(forName: NSWindow.didChangeOcclusionStateNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                if !Reach.shared.isOnline, Store.isOnShow { Task { await Reach.shared.check() } }
            }
        }
        #endif
    }

    /// Whether anything here waits for the server to come back.
    private static var isAwaited: Bool {
        #if os(macOS)
        Store.isOnShow || !Downloaded.shared.waiting.isEmpty
        #else
        true
        #endif
    }

    /// Asks the server whether it is there. Helper.call notes what came of it. One ping at a time: a second check takes
    /// the first's answer, unless that one was sent well before it, as by a phone put away since.
    func check() async {
        while let asking {
            let isFresh = asked.timeIntervalSinceNow > -2
            await asking.value
            if isFresh { return }
        }
        guard hasNetwork else { return doubt() }     // A call failed, and there is no network to ask over.
        asked = .now
        let ping = Task {
            let _: Nothing? = try? await Helper.call("ping", timeout: Self.patience)
            (asking, hasChecked) = (nil, true)
        }
        asking = ping
        await ping.value
    }

    /// How long a ping waits: longer over ssh, which itself gives up connecting after 5 seconds.
    private static var patience: TimeInterval {
        #if os(macOS)
        Helper.usesFrontDoor ? 4 : 10
        #else
        4
        #endif
    }

    /// For a call that was cut off: whether the server is there after all.
    func isThere() async -> Bool {
        await check()
        await leaving?.value
        return isOnline
    }

    /// For what a page shows, once its call went unanswered: waits while the server is away, however long that is. False
    /// at once when it isn't, and the call failed on its own. Throws when the page goes away first.
    func cameBack() async throws -> Bool {
        if isOnline, await isThere() { return false }
        for await isBack in Observations({ self.isOnline }) where isBack { return true }
        throw CancellationError()
    }

    /// A reply came: any reply, a refusal too (a helper older than `ping` refuses it).
    func answered() {
        (since, hasAnswered) = (.now, true)
        Pictures.shared.retry()
        guard !isOnline else { return }
        isOnline = true
        #if !os(macOS)
        // Back: everything is read again, and places go to Jellyfin. The Mac's Store sees to both itself (followReach).
        Task { await Store.shared.refreshEverything() }
        Downloaded.shared.appeared()
        #endif
        Task { await Preferences.shared.load() }     // Then what changed here meanwhile goes up.
        Downloaded.shared.reachable()     // A download cut off by the server going away starts again.
    }

    /// A call asked then went unanswered. The ping's own puts the server in doubt; another's is checked first, as one
    /// call can take too long on its own. Nothing, if the server has answered since it was asked.
    func unanswered(_ action: String, asked: Date) {
        guard !heard(since: asked) else { return }
        if action == "ping" {
            doubt()
        } else if isOnline {
            Task { await check() }
        }
    }

    /// The server doesn't seem to be there. It is taken for away once nothing has answered for four seconds more, so a
    /// phone between two networks, or a Mac just woken, stays where it was. The seconds stand still while the device
    /// sleeps. With no answer since launch there is nothing to stay on.
    private func doubt() {
        guard isOnline, leaving == nil else { return }
        guard hasAnswered else { return isOnline = false }
        let began = Date.now, start = SuspendingClock.now
        leaving = Task {
            repeat {
                try? await Task.sleep(for: .milliseconds(500))
                await check()
            } while !Task.isCancelled && !heard(since: began) && SuspendingClock.now - start < .seconds(4)
            guard !Task.isCancelled else { return }
            leaving = nil
            guard heard(since: began) else { return isOnline = false }
            // Gone for a moment only. A choice made or a place left meanwhile wasn't taken, so they go up again: by
            // themselves, as pages wait on this one for their answer (isThere).
            Task {
                await Preferences.shared.load()
                await Downloaded.shared.sendPlaces()
            }
        }
    }

    private func heard(since date: Date) -> Bool { since.map { $0 > date } ?? false }

    #if os(macOS)
    /// Another device removed this Mac: as if it had never reached the server, so the window opens on Connect.
    func forget() {
        leaving?.cancel()
        (leaving, since, hasAnswered, isOnline) = (nil, nil, false, false)
    }
    #endif

    private func networkChanged(_ has: Bool) {
        hasNetwork = has
        if has { Task { await check() } } else { doubt() }
    }
}
