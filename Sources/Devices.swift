import CoreImage.CIFilterBuiltins
import SwiftUI
import UserNotifications

/// The helper's `pairingCode` reply. `link` opens the iPhone app, which pairs with `code`.
nonisolated struct PairingCode: Codable, Identifiable {
    let code, server, link: String
    let expires: Double
    var id: String { code }

    static func qr(_ text: String) -> NSImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage,
              let image = CIContext().createCGImage(output, from: output.extent) else { return nil }
        return NSImage(cgImage: image, size: output.extent.size)
    }
}

/// Settings → Devices: a device asking to connect, with its number, Don't Allow and Allow; the server and every device
/// with a key, each but the server and this Mac with Remove…; and Add with a Code… for an iPhone or iPad. Macs that use
/// their own ssh keys aren't listed.
struct DeviceSettings: View {
    @Environment(Store.self) private var store
    @State private var devices: [Devices.Device]?
    @State private var failure: String?
    @State private var code: PairingCode?
    @State private var removing: Devices.Device?
    @State private var isWorking = false

    private var asking: [JoinRequest] { (store.list?.joining ?? []).filter(\.isCurrent) }

    var body: some View {
        Section("Devices") {
            if let words = store.away ?? failure { Outcome(words) }
            ForEach(asking) { request in
                AskingRow(request: request, isWorking: store.isChanging) { allow in
                    Task { await store.change(allow ? "allow" : "deny", ["id": request.id]) }
                }
                .listRowBackground(Color.accentColor.opacity(0.08))
            }
            ForEach(devices ?? []) { device in
                let isThisMac = device.id == Helper.pairing?.id
                HStack(spacing: 12) {
                    Image(systemName: device.symbol)
                        .font(.system(size: 15))
                        .foregroundStyle(.secondary)
                        .frame(width: 32, height: 32)
                        .background(.fill.tertiary, in: .rect(cornerRadius: 8, style: .continuous))
                    VStack(alignment: .leading, spacing: 2) {
                        Text(device.name)
                        Text(Self.line(device, isThisMac: isThisMac)).font(.callout).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if device.kind != "server" && !isThisMac {
                        Button("Remove…") { removing = device }.disabled(isWorking)
                    }
                }
            }
            HStack {
                Spacer()
                if isWorking { ProgressView().controlSize(.small) }
                Button("Add with a Code…") { add() }.disabled(isWorking)
            }
        }
        .sheet(item: $code, onDismiss: { Task { await load() } }) { PairingSheet(code: $0) }
        .confirmationDialog("Remove “\(removing?.name ?? "")”?", item: $removing) { device in
            Button("Remove", role: .destructive) { remove(device) }
        } message: { _ in
            Text("It can’t reach \(Helper.serverName) until it connects again and is allowed.")
        }
        .whileOnShow(id: store.reloads) {
            await load()
            if code == nil, Preview.word("pair") != nil { add() }     // For tests/screens.
        }
        // A device allowed here or elsewhere joins the list.
        .onChange(of: asking.map(\.id)) { Task { await load() } }
    }

    /// "The server · always allowed", "This Mac · added Dec 1", "Added Dec 7 · seen 1 hr. ago".
    private static func line(_ device: Devices.Device, isThisMac: Bool) -> String {
        if device.kind == "server" { return "The server · always allowed" }
        let added = device.added.map { Date(timeIntervalSince1970: $0).formatted(.dateTime.month(.abbreviated).day()) }
        let seen = device.seen.map { "seen " + Date(timeIntervalSince1970: $0).formatted(.relative(presentation: .numeric, unitsStyle: .abbreviated)) }
        return ([isThisMac ? "This Mac" : nil, added.map { isThisMac ? "added \($0)" : "Added \($0)" }, isThisMac ? nil : seen]
            .compactMap { $0 }).joined(separator: " · ")
    }

    private func load() async {
        do {
            let read: Devices = try await Helper.call("devices")
            (devices, failure) = (read.devices, nil)
        } catch {
            failure = error.localizedDescription
        }
    }

    private func add() {
        isWorking = true
        Task {
            do {
                code = try await Helper.call("pairingCode")
            } catch {
                store.alert = changeProblem(error)
            }
            isWorking = false
        }
    }

    private func remove(_ device: Devices.Device) {
        isWorking = true
        Task {
            do {
                let read: Devices = try await Helper.call("removeDevice", ["id": device.id])
                devices = read.devices
            } catch {
                store.alert = changeProblem(error)
            }
            isWorking = false
        }
    }
}

/// A device asking to connect, in Settings → Devices: what it is, its number, Don't Allow and Allow.
private struct AskingRow: View {
    let request: JoinRequest
    let isWorking: Bool
    let answer: (Bool) -> Void

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: request.symbol)
                .font(.system(size: 17))
                .foregroundStyle(.tint)
                .frame(width: 36, height: 36)
                .background(.tint.opacity(0.14), in: .rect(cornerRadius: 9, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                // One sentence, so a long name wraps as words do in a window this narrow.
                Text("\(Text(request.name).fontWeight(.semibold))  \(Text("wants to connect").foregroundStyle(.tint))")
                Text(([request.model, request.fromWhere].compactMap { $0 } + ["asked \(Date(timeIntervalSince1970: request.asked).formatted(.relative(presentation: .numeric, unitsStyle: .abbreviated)))"]).joined(separator: " · "))
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Text(request.number)
                .font(.system(size: 24, weight: .bold, design: .rounded))
                .monospacedDigit()
                .tracking(3)
                .accessibilityLabel(request.number.map(String.init).joined(separator: " "))
            Button("Don’t Allow") { answer(false) }.disabled(isWorking)
            Button("Allow") { answer(true) }.buttonStyle(.borderedProminent).disabled(isWorking)
        }
        .padding(.vertical, 4)
    }
}

/// What this Mac tells the person about, each a switch of its own in Settings → General,
/// kept on this Mac. As the phone's.
enum Notify: String, CaseIterable, Identifiable {
    case downloaded, readyToWatch, needsAttention, deviceAsking
    var id: Self { self }

    var title: String {
        switch self {
        case .downloaded: "Downloaded to this Mac"
        case .readyToWatch: "Ready to watch"
        case .needsAttention: "Needs attention"
        case .deviceAsking: "Device asking to connect"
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
}

/// Notifications: a download kept on this Mac, a request in the library, a stuck download or the VPN down, and a
/// device asking to connect (with Allow and Don't Allow; the menu bar item's menu and Settings → Devices show it too).
/// Each is noticed as the app reads the server, which it goes on doing from the menu bar, and told once: what was told
/// is kept by ID, and the first time a kind is read, what is there already is only noted. While the app is in front its
/// own screens show the first three, so they aren't posted then. Permission is asked for when this Mac connects, so the
/// first device asking gets its banner, or else at the first one; never at launch. A click on one opens what it is about
/// (`NoticeLink`), and on a device asking's Settings → Devices. None under tests: the test app shares the installed app's
/// permission, and the Mac may be in use. "notify:1",
/// for tests/onboarding-flows.py's picture, posts a request to connect anyway where the Mac already allows them,
/// silently, and takes it away again.
@Observable final class Notifier: NSObject, UNUserNotificationCenterDelegate {
    static let shared = Notifier()

    /// Answers through the store, which then reads the downloads again.
    @ObservationIgnored weak var store: Store?
    private(set) var switches: [Notify: Bool]
    @ObservationIgnored private let isPicture = Preview.word("notify") != nil
    @ObservationIgnored private let isOn: Bool
    /// The requests to connect on show as notifications.
    @ObservationIgnored private var told: Set<String> = []
    @ObservationIgnored private var hasAsked = false

    private override init() {
        let kept = UserDefaults.standard
        switches = Dictionary(uniqueKeysWithValues: Notify.allCases.map { ($0, kept.object(forKey: "notify." + $0.rawValue) as? Bool ?? true) })
        isOn = ProcessInfo.processInfo.environment["MEDIA_MANAGER_SSH"] == nil || isPicture
        super.init()
    }

    /// At launch, so an answer from the notification reaches the app even when it was opened by it.
    func start() {
        guard isOn else { return }
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        center.setNotificationCategories([UNNotificationCategory(identifier: "join", actions: [
            UNNotificationAction(identifier: "deny", title: "Don’t Allow"),
            UNNotificationAction(identifier: "allow", title: "Allow", options: [.authenticationRequired]),
        ], intentIdentifiers: [])])
    }

    /// When this Mac connects with Connect.
    func askPermission() {
        guard isOn, !isPicture, !hasAsked else { return }
        hasAsked = true
        Task { _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) }
    }

    func set(_ kind: Notify, _ on: Bool) {
        switches[kind] = on
        UserDefaults.standard.set(on, forKey: "notify." + kind.rawValue)
    }

    // MARK: Noticing

    /// Every two minutes from the store's loop: what isn't read with the downloads.
    func check() async {
        guard isOn else { return }
        if switches[.readyToWatch] == true, let list: RequestList = try? await Helper.call("requests", timeout: 60) { notice(list) }
        if switches[.needsAttention] == true, ServerParts.shared.has("vpn"), let vpn: VPN = try? await Helper.call("vpn", timeout: 40) {
            notice(vpn)
        }
    }

    /// Downloads in trouble, and the devices asking to connect, which come with the downloads.
    func notice(_ list: DownloadList) {
        tell(.needsAttention, list.downloads.filter { $0.group == .problem }.map {
            Notice(id: $0.hash, title: "\($0.title) needs attention", body: $0.problemWords, link: .download($0.hash))
        })
        update(list.joining)
    }

    func notice(_ list: RequestList) {
        tell(.readyToWatch, list.requests.filter(\.isFulfilled).map {
            Notice(id: "\($0.type)-\($0.id)", title: "\($0.title) is ready to watch", body: "It’s in your library.", link: $0.listed.map(NoticeLink.title))
        })
    }

    /// Down is told once each time it goes down: back up, it can be told again.
    func notice(_ vpn: VPN) {
        if vpn.healthy {
            var told = told(.needsAttention) ?? []
            told.removeAll { $0 == "vpn" }
            UserDefaults.standard.set(told, forKey: "notify.told." + Notify.needsAttention.rawValue)
        } else if !vpn.isChanging {
            tell(.needsAttention, [Notice(id: "vpn", title: "The VPN is down", body: "Downloads wait until it’s back.", link: .server)],
                 baseline: false)
        }
    }

    /// A download kept on this Mac.
    func downloaded(_ title: String, _ playable: Playable) {
        guard isOn, switches[.downloaded] == true, !NSApp.isActive else { return }
        let notice = Notice(id: UUID().uuidString, title: "\(title) downloaded", body: "Ready to play with no connection.",
                            link: NoticeLink(playable, title: title))
        Task { await post(notice) }
    }

    /// Tells of each new request to connect once, and takes away the notification of one that stopped asking.
    private func update(_ joining: [JoinRequest]) {
        guard isOn else { return }
        let current = joining.filter(\.isCurrent)
        let gone = told.subtracting(current.map(\.id))
        if !gone.isEmpty {
            UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: Array(gone))
            told.subtract(gone)
        }
        let new = current.filter { !told.contains($0.id) }
        guard !new.isEmpty, switches[.deviceAsking] == true || isPicture else { return }
        told.formUnion(new.map(\.id))
        Task {
            for request in new {
                await post(Notice(id: request.id, title: "“\(request.name)” wants to connect", body: request.allowLine), category: "join")
            }
            if isPicture { await photographed(new.map(\.id)) }
        }
    }

    // MARK: Telling

    private struct Notice {
        let id, title, body: String
        /// What a click on it opens. Without one, the app as it was left.
        var link: NoticeLink?
    }

    private func told(_ kind: Notify) -> [String]? { UserDefaults.standard.stringArray(forKey: "notify.told." + kind.rawValue) }

    /// Posts what is new of these, once each. The first read of a kind only notes what is there (`baseline`).
    private func tell(_ kind: Notify, _ found: [Notice], baseline: Bool = true) {
        guard isOn else { return }
        let before = told(kind)
        let new = found.filter { !(before ?? []).contains($0.id) }
        if before == nil || !new.isEmpty {
            UserDefaults.standard.set(Array(((before ?? []) + new.map(\.id)).suffix(500)), forKey: "notify.told." + kind.rawValue)
        }
        guard !new.isEmpty, switches[kind] == true, before != nil || !baseline, !NSApp.isActive else { return }
        Task { for notice in new { await post(notice) } }
    }

    private func post(_ notice: Notice, category: String? = nil) async {
        let center = UNUserNotificationCenter.current()
        if isPicture {
            // Asking is for the person at the Mac, never a test.
            guard await center.notificationSettings().authorizationStatus == .authorized else {
                print("notification not allowed on this Mac")
                fflush(stdout)
                return
            }
        } else if !hasAsked {
            hasAsked = true
            _ = try? await center.requestAuthorization(options: [.alert, .sound])
        }
        let content = UNMutableNotificationContent()
        content.title = notice.title
        content.body = notice.body
        content.userInfo = notice.link?.info ?? [:]
        if let category { content.categoryIdentifier = category }
        content.sound = isPicture ? nil : .default
        try? await center.add(UNNotificationRequest(identifier: notice.id, content: content, trigger: nil))
    }

    /// Prints the banner's window number for the picture, then takes the notification away once it is taken: it
    /// carries the installed app's identity, so its Allow must not outlive the test.
    private func photographed(_ ids: [String]) async {
        var window = 0
        for _ in 0..<20 where window == 0 {
            try? await Task.sleep(for: .milliseconds(250))
            window = Preview.windowNumber { ($0[kCGWindowOwnerName as String] as? String ?? "").contains("Notification")
                && ($0[kCGWindowLayer as String] as? Int ?? 0) > 0 }
        }
        print("banner-window", window)
        fflush(stdout)
        try? await Task.sleep(for: .seconds(4))
        let center = UNUserNotificationCenter.current()
        center.removeDeliveredNotifications(withIdentifiers: ids)
        try? await Task.sleep(for: .seconds(1))
        let left = await center.deliveredNotifications().filter { ids.contains($0.request.identifier) }
        print(left.isEmpty ? "notification removed" : "notification still delivered")
        fflush(stdout)
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let (id, action) = (response.notification.request.identifier, response.actionIdentifier)
        if action == UNNotificationDefaultActionIdentifier {
            if response.notification.request.content.categoryIdentifier == "join" {
                await Notifier.shared.showDevices()
            } else if let link = NoticeLink(response.notification.request.content.userInfo) {
                await Notifier.shared.store?.follow(link)
            }
        }
        guard action == "allow" || action == "deny" else { return }
        await Notifier.shared.store?.change(action, ["id": id])
    }

    /// Settings → Devices, where the request waits with its number. Through the app menu's Settings…, as ⌘, opens it:
    /// SwiftUI's openSettings is only for views, and no view of the app may be open.
    func showDevices() {
        SettingsView.Shown.shared.page = .devices
        NSApp.activate()
        if let menu = NSApp.mainMenu?.items.first?.submenu, let index = menu.items.firstIndex(where: { $0.keyEquivalent == "," }) {
            menu.performActionForItem(at: index)
        }
    }

    /// Shown while the app is in front too.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .sound]
    }
}

/// The code to scan with the iPhone's Camera, or to type into the app.
private struct PairingSheet: View {
    let code: PairingCode
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 14) {
            Text("Add iPhone or iPad").font(.title2.bold())
            if let image = PairingCode.qr(code.link) {
                Image(nsImage: image)
                    .interpolation(.none)
                    .resizable()
                    .frame(width: 180, height: 180)
                    .padding(12)
                    .background(.white, in: .rect(cornerRadius: 12))
                    .accessibilityLabel("Pairing code")
            }
            VStack(spacing: 4) {
                Text(code.code)
                    .font(.system(size: 34, weight: .semibold, design: .monospaced))
                Text(code.server.replacing(/^[a-z]+:\/\//, with: ""))     // As Enter Code takes it.
                    .font(.body.monospaced())
                    .foregroundStyle(.secondary)
            }
            .textSelection(.enabled)
            Text("Scan it with the Camera on the iPhone or iPad, or open Prism there and choose Enter Code. It works once, until \(Date(timeIntervalSince1970: code.expires).formatted(date: .omitted, time: .shortened)).")
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Button("Done") { dismiss() }
                .keyboardShortcut(.defaultAction)
                .controlSize(.large)
        }
        .padding(24)
        .frame(width: 400)
    }
}
