import SwiftUI

// The server at a glance, as the Mac's capsule and the iPad's server button show it: what needs attention and the last
// ten minutes of downloading; and how a page's picture stretches when the page is pulled down past its top. Compiled
// into the Mac app and the phone app alike, so nothing here uses AppKit or UIKit.

/// Whether the server answers, which the status, Home, the server button, Server Details and each screen's failure all
/// go by. With Docker stopped the helper still answers, refusing every container's calls: that's not the server away.
enum ServerState {
    case answering, dockerDown, notAnswering

    /// From the ping (Reach), the downloads list's last failure, and the stack's parts. Only a refusal is an answer.
    init(downloads failure: (any Error)?, services: ServiceStatus?) {
        guard Reach.shared.isOnline, let failure else {
            self = Reach.shared.isOnline ? .answering : .notAnswering
            return
        }
        guard case Helper.Failure.refused = failure else {
            self = .notAnswering
            return
        }
        self = services?.docker == false ? .dockerDown : .answering
    }

    /// What a screen says in place of what it couldn't read.
    var title: String {
        switch self {
        case .answering: "Couldn’t Load"
        case .dockerDown: "Docker Isn’t Running"
        case .notAnswering: "\(Helper.serverName) Isn’t Answering"
        }
    }

    /// The server button's words for it, short enough beside the tabs. Nothing while it answers: its speed or Idle.
    var status: String? {
        switch self {
        case .answering: nil
        case .dockerDown: "Docker Stopped"
        case .notAnswering: "Offline"
        }
    }

    /// A failure's words, when they say more than that the server isn't answering.
    static func detail(_ failure: (any Error)?) -> String? {
        if let failure, case Helper.Failure.noAnswer = failure { return nil }
        return failure?.localizedDescription
    }
}

/// Something that needs the person, and where it gets sorted out.
struct Problem: Identifiable {
    enum Place { case downloads, server }
    let id: String
    /// Short, for the popover's rows: "Indexers" and "1 failing", "Radarr" and "Stopped".
    let name, state: String
    /// Longer, for Home: why, or which.
    let detail: String
    let symbol: String
    let place: Place
    /// Counted on the Downloads tab: a download that didn't import, a warning, or a part of the stack that stopped.
    var badges = true

    /// Downloads that didn't import, titles the selector stopped looking for and the list's warnings, then the stack's
    /// parts and indexers. Pass no list while its last read failed, and offline (Reach) there is nothing: old states
    /// would look current.
    static func all(downloads: DownloadList?, services: ServiceStatus?) -> [Problem] {
        guard Reach.shared.isOnline else { return [] }
        var found: [Problem] = []
        for download in downloads?.downloads ?? [] where download.group == .problem {
            found.append(Problem(id: download.hash, name: download.title, state: "Didn’t import",
                                 detail: download.messages.first ?? download.detail, symbol: "exclamationmark.triangle.fill",
                                 place: .downloads))
        }
        for title in downloads?.stoppedLooking ?? [] {
            found.append(Problem(id: "finding:" + title.id, name: title.title, state: "Stopped looking",
                                 detail: [title.facts, title.reason].filter { !$0.isEmpty }.joined(separator: " · "),
                                 symbol: "exclamationmark.triangle.fill", place: .downloads))
        }
        for warning in downloads?.warnings ?? [] {
            found.append(Problem(id: warning, name: "Downloads", state: "Needs attention", detail: warning,
                                 symbol: "exclamationmark.triangle.fill", place: .downloads))
        }
        guard let services else { return found }
        if !services.docker {
            found.append(Problem(id: "docker", name: "Docker", state: "Not running", detail: ServerParts.shared.has("books") ? "Downloads, requests and books are stopped." : "Downloads and requests are stopped.",
                                 symbol: "shippingbox", place: .server))
        }
        for service in services.services where service.running == false || service.health == "unhealthy" || service.problem != nil {
            let part = Part.named(service.id), stopped = service.running == false
            let state = service.restarting ? "Restarting" : stopped ? "Stopped" : "Needs attention"
            // Which part, when its problem only says what the state does ("Stopped").
            let detail = service.problem.flatMap { ["Stopped", "Not running"].contains($0) ? nil : $0 } ?? part.name
            found.append(Problem(id: service.id, name: part.product.isEmpty ? part.name : part.product, state: state,
                                 detail: detail, symbol: part.symbol, place: .server, badges: stopped))
        }
        let failing = (services.indexers ?? []).filter(\.isFailing)
        if !failing.isEmpty {
            found.append(Problem(id: "indexers", name: "Indexers", state: "\(failing.count) failing",
                                 detail: failing.map(\.name).formatted(.list(type: .and)), symbol: "magnifyingglass",
                                 place: .server, badges: false))
        }
        return found
    }
}

/// The download speed over the last ten minutes: a line, and a fade under it.
struct SpeedGraph: View {
    let samples: [(time: Date, speed: Int)]

    var body: some View {
        GeometryReader { space in
            let points = points(in: space.size)
            ZStack {
                if points.count > 1 {
                    Path { path in
                        path.move(to: CGPoint(x: points[0].x, y: space.size.height))
                        points.forEach { path.addLine(to: $0) }
                        path.addLine(to: CGPoint(x: points[points.count - 1].x, y: space.size.height))
                    }
                    .fill(LinearGradient(colors: [.primary.opacity(0.14), .primary.opacity(0)], startPoint: .top, endPoint: .bottom))
                    Path { path in path.addLines(points) }
                        .stroke(.primary.opacity(0.75), style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
                }
                Rectangle().fill(.primary.opacity(0.08)).frame(height: 1).frame(maxHeight: .infinity, alignment: .bottom)
            }
        }
        .accessibilityHidden(true)
    }

    /// Up to ten minutes across, from none at the foot to the fastest reading near the top. Until the app has been
    /// open that long, the readings it has fill the width.
    private func points(in size: CGSize) -> [CGPoint] {
        let top = Double(max(samples.map(\.speed).max() ?? 0, 1))
        let span = min(max(-(samples.first?.time.timeIntervalSinceNow ?? 0), 5), 600)
        return samples.map { sample in
            let age = min(max(-sample.time.timeIntervalSinceNow, 0), span)
            return CGPoint(x: size.width * (1 - age / span), y: size.height - 2 - (size.height - 6) * Double(sample.speed) / top)
        }
    }
}

extension View {
    /// For a picture at the top of a page: pulled down past its top, the page's picture grows from its foot by as much,
    /// so it still reaches the top of the window and nothing shows above it. It follows the finger or the trackpad; the
    /// scroll view's own spring takes it back. A transform only, so the page isn't laid out again as it moves. `bars`
    /// is how far above the scroll view's top the picture starts at rest, for a page that puts it up under bars that
    /// still inset the page, as the iPad's do. Off for a picture lower than the top at rest, as in a list's card.
    func stretchesOnPull(under bars: CGFloat = 0, isEnabled: Bool = true) -> some View {
        visualEffect { content, proxy in
            let pull = isEnabled ? max(proxy.frame(in: .scrollView(axis: .vertical)).minY + bars, 0) : 0
            let height = max(proxy.size.height, 1)
            return content.scaleEffect((height + pull) / height, anchor: .bottom)
        }
    }
}
