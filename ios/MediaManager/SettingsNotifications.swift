import BackgroundTasks
import SwiftUI
import UserNotifications

/// What this phone tells the person about, each a switch of its own, kept on this phone.
enum Notify: String, CaseIterable, Identifiable {
    case downloaded, readyToWatch, needsAttention, deviceAsking
    var id: Self { self }

    var isOn: Bool { Notifier.shared.switches[self] ?? true }

    var title: String {
        switch self {
        case .downloaded: "Downloaded to This \(Helper.device)"
        case .readyToWatch: "Ready to Watch"
        case .needsAttention: "Needs Attention"
        case .deviceAsking: "Device Asking to Connect"
        }
    }

    var detail: String {
        switch self {
        case .downloaded: "Ready to play with no connection"
        case .readyToWatch: "Something you asked for has arrived"
        case .needsAttention: "A stuck download, or the VPN is down"
        case .deviceAsking: "Allow it from the notification"
        }
    }

    /// "3 On", or "Off".
    static var summary: String {
        let on = allCases.count(where: \.isOn)
        return on == 0 ? "Off" : "\(on) On"
    }
}

/// Notifications of what the server can't push to a phone: a download kept here, a request in the library, a stuck
/// download or the VPN down, and a device asking to connect. Each is noticed when the app reads the server, and in the
/// background now and then (BGAppRefreshTask, as iOS allows it), and told once: what was told is kept by ID on this
/// phone, and the first time a kind is read, what is there already is only noted. While the app is in front its own
/// screens show these, so nothing is posted then.
@Observable final class Notifier: NSObject, UNUserNotificationCenterDelegate {
    static let shared = Notifier()
    static let refresh = AppID.name + ".check"

    private(set) var switches: [Notify: Bool]
    /// Whether iOS lets the app post them: nil before it has asked.
    private(set) var isAllowed: Bool?

    private override init() {
        let kept = UserDefaults.standard
        switches = Dictionary(uniqueKeysWithValues: Notify.allCases.map { ($0, kept.object(forKey: "notify." + $0.rawValue) as? Bool ?? ($0 != .deviceAsking)) })
        super.init()
    }

    /// At launch, before it ends, as iOS asks: the background check, and a join request's Allow and Don't Allow, which
    /// reach the app even when iOS opens it for them.
    func start() {
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        center.setNotificationCategories([UNNotificationCategory(identifier: "join", actions: [
            UNNotificationAction(identifier: "deny", title: "Don’t Allow"),
            UNNotificationAction(identifier: "allow", title: "Allow"),
        ], intentIdentifiers: [])])
        BGTaskScheduler.shared.register(forTaskWithIdentifier: Self.refresh, using: .main) { task in
            MainActor.assumeIsolated {
                let check = Task {
                    await Notifier.shared.check()
                    task.setTaskCompleted(success: true)
                }
                task.expirationHandler = { check.cancel() }
                Notifier.shared.schedule()
            }
        }
    }

    /// The next background check, in a quarter of an hour at the soonest: iOS picks when.
    func schedule() {
        guard Helper.pairing != nil, switches.values.contains(true) else { return }
        let request = BGAppRefreshTaskRequest(identifier: Self.refresh)
        request.earliestBeginDate = .now.addingTimeInterval(15 * 60)
        BGTaskScheduler.shared.submitTaskRequest(request) { _ in }
    }

    func set(_ kind: Notify, _ on: Bool) {
        switches[kind] = on
        UserDefaults.standard.set(on, forKey: "notify." + kind.rawValue)
        if on { Task { await ask() } }
    }

    /// Asks iOS the first time, then says what it allows. "notify:allowed" or "notify:denied" stands in for iOS's answer
    /// in tests/phone-screens.py, whose simulator would otherwise put the question over the page.
    func ask() async {
        if let word = Preview.word("notify") {
            isAllowed = word == "allowed"
            return
        }
        let center = UNUserNotificationCenter.current()
        if await center.notificationSettings().authorizationStatus == .notDetermined {
            _ = try? await center.requestAuthorization(options: [.alert, .sound])
        }
        isAllowed = await center.notificationSettings().authorizationStatus == .authorized
    }

    // MARK: Noticing

    /// In the background: everything the notifications are about, read for them.
    func check() async {
        guard Helper.pairing != nil else { return }
        if switches[.readyToWatch] == true, let list: RequestList = try? await Helper.call("requests", timeout: 60) { notice(list) }
        if switches[.needsAttention] == true || switches[.deviceAsking] == true,
           let list: DownloadList = try? await Helper.call("downloads") { notice(list) }
        if switches[.needsAttention] == true, ServerParts.shared.has("vpn"), let vpn: VPN = try? await Helper.call("vpn", timeout: 40) {
            notice(vpn)
        }
    }

    func notice(_ list: RequestList) {
        tell(.readyToWatch, list.requests.filter(\.isFulfilled).map { ("\($0.type)-\($0.id)", "\($0.title) is ready to watch", "It’s in your library.") })
    }

    /// Downloads in trouble, and the devices asking to connect, which come with the downloads.
    func notice(_ list: DownloadList) {
        tell(.needsAttention, list.downloads.filter { $0.group == .problem }.map { ($0.hash, "\($0.title) needs attention", $0.messages.first ?? $0.detail) })
        notice(joining: list.joining)
    }

    func notice(joining: [JoinRequest]) {
        tell(.deviceAsking, joining.filter(\.isCurrent).map { ($0.id, "“\($0.name)” wants to connect", "Allow it if it shows \($0.number).") },
             category: "join")
    }

    /// Down is told once each time it goes down: back up, it can be told again.
    func notice(_ vpn: VPN) {
        if vpn.healthy {
            var told = told(.needsAttention) ?? []
            told.removeAll { $0 == "vpn" }
            UserDefaults.standard.set(told, forKey: "notify.told." + Notify.needsAttention.rawValue)
        } else {
            tell(.needsAttention, [("vpn", "The VPN is down", "Downloads wait until it’s back.")], baseline: false)
        }
    }

    /// A download kept on this phone, also when iOS wakes the app for it in the background.
    func downloaded(_ title: String) {
        guard switches[.downloaded] == true, UIApplication.shared.applicationState != .active else { return }
        post(id: UUID().uuidString, title: "\(title) downloaded", body: "Ready to play with no connection.")
    }

    // MARK: Telling

    private func told(_ kind: Notify) -> [String]? { UserDefaults.standard.stringArray(forKey: "notify.told." + kind.rawValue) }

    /// Posts what is new of these, once each. The first read of a kind only notes what is there (`baseline`).
    private func tell(_ kind: Notify, _ found: [(id: String, title: String, body: String)], category: String? = nil, baseline: Bool = true) {
        let before = told(kind)
        let new = found.filter { !(before ?? []).contains($0.id) }
        if before == nil || !new.isEmpty {
            UserDefaults.standard.set(Array(((before ?? []) + new.map(\.id)).suffix(500)), forKey: "notify.told." + kind.rawValue)
        }
        guard !new.isEmpty, switches[kind] == true, before != nil || !baseline, UIApplication.shared.applicationState != .active else { return }
        for item in new { post(id: item.id, title: item.title, body: item.body, category: category) }
    }

    private func post(id: String, title: String, body: String, category: String? = nil) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        if let category { content.categoryIdentifier = category }
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: id, content: content, trigger: nil))
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let (id, action) = (response.notification.request.identifier, response.actionIdentifier)
        guard action == "allow" || action == "deny" else { return }
        let _: Nothing? = try? await Helper.call(action, ["id": id])
    }
}

/// Which of them this phone posts, and whether iOS lets it: if not, the way to its Settings.
struct NotificationSettings: View {
    private var notifier: Notifier { .shared }

    var body: some View {
        List {
            if notifier.isAllowed == false {
                Section {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Notifications Are Off").font(.headline)
                        Text("iOS doesn’t let Prism post them. Turn them on in Settings.").foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 2)
                    Button("Open Settings") {
                        if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                    }
                }
            }
            Section {
                ForEach(Notify.allCases) { kind in
                    Toggle(isOn: Binding { kind.isOn } set: { notifier.set(kind, $0) }) {
                        Text(kind.title)
                        Text(kind.detail)
                    }
                }
            } footer: {
                Text("\(Helper.serverName) can’t push to this \(Helper.device), so it checks now and then: some can come a little late.")
            }
            .disabled(notifier.isAllowed == false)
            .tint(.green)
        }
        .navigationTitle("Notifications")
        .navigationBarTitleDisplayMode(.inline)
        .task { await notifier.ask() }
    }
}
