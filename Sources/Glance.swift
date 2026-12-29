import SwiftUI

// The server at a glance, as the Mac's capsule and the iPad's server button show it: what needs attention and the last
// ten minutes of downloading; how quickly things move; things side by side that run onto the next line; and a page's
// picture: the shade under its words, how it turns into the page at its foot, and how it stretches when the page is
// pulled down past its top. Compiled into the Mac app and the phone app alike, so nothing here uses AppKit or UIKit.

/// How the server answers, which the status, Home, the server button, Server Details and each screen's failure all go
/// by. With Docker stopped the helper still answers, refusing every container's calls: that's not the server away. Out
/// of reach altogether (Reach), the tabs keep the state they had, under the offline screen, which says the rest.
enum ServerState {
    case answering, dockerDown, notAnswering

    /// From the downloads list's last failure and the stack's parts. A refusal is an answer, and so is a reply that this
    /// app can't read.
    init(downloads failure: (any Error)?, services: ServiceStatus?) {
        guard let failure else {
            self = .answering
            return
        }
        self = switch failure {
        case Helper.Failure.refused: services?.docker == false ? .dockerDown : .answering
        case Helper.Failure.unreadable: .answering
        default: .notAnswering
        }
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

/// How far a download coming to this device has got, as a ring round an arrow, for its title's page.
struct DownloadRing: View {
    let fraction: Double

    var body: some View {
        Image(systemName: "arrow.down")
            .font(.system(size: 9, weight: .bold))
            .frame(width: 21, height: 21)
            .background { Circle().stroke(.quaternary, lineWidth: 2.5) }
            .overlay {
                Circle().trim(from: 0, to: fraction).stroke(style: StrokeStyle(lineWidth: 2.5, lineCap: .round)).rotationEffect(.degrees(-90))
            }
            .animation(.linear(duration: 0.3), value: fraction)
    }
}

extension ServiceStatus {
    /// What stops with Docker. On a Mac, Jellyfin runs beside it and plays on.
    @MainActor var withoutDocker: String {
        (ServerParts.shared.has("books") ? "Downloads, requests and books are stopped." : "Downloads and requests are stopped.")
            + (services.contains { $0.id == "jellyfin" && $0.running == true } ? " Movies and shows still play." : "")
    }
}

extension Library {
    /// Over the posters while Radarr or Sonarr doesn't answer: they are from its last answer, and still play as long as
    /// Jellyfin answers. Nil when it does.
    func lastListNote(_ product: String) -> String? {
        guard errors.contains(product.lowercased()) else { return nil }
        return "\(product) isn’t answering. These are from its last list" + (errors.contains("jellyfin") ? "." : ", and still play.")
    }
}

/// Something that needs the person, and where it gets sorted out.
struct Problem: Identifiable {
    enum Place { case downloads, server }
    let id: String
    /// Short, for the popover's rows: "Indexers" and "1 failing", "Movies (Radarr)" and "Stopped".
    let name, state: String
    /// Longer, for Home: why, or which.
    let detail: String
    let symbol: String
    let place: Place
    /// Marked on the Downloads tab: a download that didn't import, a warning, or a part of the stack that stopped.
    var badges = true
    /// The title it is about, where the selector stopped looking for one: its page says why, and what can be done.
    var title: SearchResults.Title?

    /// "Didn’t import. Radarr found no movie in what was downloaded.": the iPhone's second line, under the name.
    var line: String { detail.isEmpty ? state : "\(state). \(detail)" + (detail.hasSuffix(".") ? "" : ".") }

    /// Downloads that didn't import, titles the selector stopped looking for and the list's warnings, then the stack's
    /// parts and indexers. Pass no list while its last read failed: old states would look current.
    static func all(downloads: DownloadList?, services: ServiceStatus?) -> [Problem] {
        var found: [Problem] = []
        for download in downloads?.downloads ?? [] where download.group == .problem {
            found.append(Problem(id: download.hash, name: download.title, state: "Didn’t import", detail: download.why ?? "",
                                 symbol: "exclamationmark.triangle.fill", place: .downloads))
        }
        for title in downloads?.stoppedLooking ?? [] {
            found.append(Problem(id: "finding:" + title.id, name: title.title, state: "Stopped looking",
                                 detail: [title.facts, title.reason].filter { !$0.isEmpty }.joined(separator: " · "),
                                 symbol: "exclamationmark.triangle.fill", place: .downloads, title: title.listed))
        }
        for warning in downloads?.warnings ?? [] {
            found.append(Problem(id: warning, name: "Downloads", state: "Needs attention", detail: warning,
                                 symbol: "exclamationmark.triangle.fill", place: .downloads))
        }
        guard let services else { return found }
        if !services.docker {
            found.append(Problem(id: "docker", name: "Docker", state: "Not running", detail: services.withoutDocker,
                                 symbol: "shippingbox", place: .server))
        }
        for service in services.services where service.running == false || service.health == "unhealthy" || service.problem != nil {
            let part = Part.named(service.id), stopped = service.running == false
            let state = service.restarting ? "Restarting" : stopped ? "Stopped" : "Needs attention"
            // Nothing more, when its problem only says what the state does ("Stopped").
            let detail = service.problem.flatMap { ["Stopped", "Not running"].contains($0) ? nil : $0 } ?? ""
            found.append(Problem(id: service.id, name: part.product.isEmpty ? part.name : "\(part.name) (\(part.product))",
                                 state: state, detail: detail, symbol: part.symbol, place: .server, badges: stopped))
        }
        let failing = (services.indexers ?? []).filter(\.isFailing)
        if !failing.isEmpty {
            found.append(Problem(id: "indexers", name: "Indexers", state: "\(failing.count) failing",
                                 detail: failing.map(\.name).formatted(.list(type: .and)), symbol: "magnifyingglass",
                                 place: .server, badges: false))
        }
        // What setup left to do, or what went missing since: Server Details says how to put each right.
        for missing in services.missing ?? [] {
            found.append(Problem(id: "missing:" + missing.id, name: missing.name, state: missing.state, detail: missing.words,
                                 symbol: missing.symbol, place: .server, badges: false))
        }
        return found
    }
}

/// What went wrong, beside an orange sign, or what was done, beside a green tick: the words in the ordinary colour, as
/// orange or green ones are too faint on a light page. So is the yellow the system gives the sign.
struct Outcome: View {
    let words: String
    let isDone: Bool

    init(_ words: String, isDone: Bool = false) { (self.words, self.isDone) = (words, isDone) }

    var body: some View {
        Label { Text(words) } icon: {
            Image(systemName: isDone ? "checkmark.circle.fill" : "exclamationmark.triangle.fill").foregroundStyle(isDone ? .green : .orange)
        }
    }
}

/// A part of Settings that the server hasn't sent: still being read, or why it couldn't be, with Try Again.
struct NotLoaded: View {
    let what: String
    let failure: String?
    let load: () async -> Void

    init(_ what: String, because failure: String?, load: @escaping () async -> Void) {
        (self.what, self.failure, self.load) = (what, failure, load)
    }

    var body: some View {
        // Out of reach, a call may wait for the server to be back: this says so meanwhile.
        if let failure = failure ?? (Reach.shared.isOnline ? nil : Helper.Failure.noAnswer.localizedDescription) {
            #if os(macOS)
            LabeledContent { tryAgain } label: { Outcome("Couldn’t load \(what). \(failure)") }
            #else
            Outcome("Couldn’t load \(what). \(failure)")
            tryAgain
            #endif
        } else {
            #if os(macOS)
            ProgressView().controlSize(.small).frame(maxWidth: .infinity)
            #else
            ProgressView().frame(maxWidth: .infinity)
            #endif
        }
    }

    private var tryAgain: some View { Button("Try Again") { Task { await load() } } }
}

/// Where a notification leads, kept with it, so a press finds the way even when the press opens the app: a title's page,
/// a download's, or the server's parts. The app's Store takes the person there (`follow`).
nonisolated enum NoticeLink: Codable, Hashable {
    /// A movie or a show as Discover lists it: its page in the library.
    case title(SearchResults.Title)
    /// The show with this poster, which an episode on this device was downloaded with.
    case show(picture: String)
    /// A book, by its audiobook's ID in Audiobookshelf.
    case audiobook(String)
    case download(String)
    /// The server's parts, the VPN among them.
    case server

    private static let key = "leads"

    /// What a download on this device plays. Nothing for an episode downloaded without its show's poster.
    init?(_ playable: Playable, title: String) {
        switch playable.kind {
        case .movie:
            guard let id = Int(playable.id) else { return nil }
            self = .title(SearchResults.Title(id: id, type: "movie", title: title, year: "", summary: "", status: 5, picture: playable.picture))
        case .episode:
            guard let picture = playable.picture else { return nil }
            self = .show(picture: picture)
        case .book: self = .audiobook(playable.id)
        case .video: return nil     // Never downloaded to a device.
        }
    }

    /// From a notification's `userInfo`. Nothing from one that leads nowhere, or an app before Dec 23, 2026 posted.
    init?(_ info: [AnyHashable: Any]) {
        guard let kept = info[Self.key] as? Data, let link = try? JSONDecoder().decode(Self.self, from: kept) else { return nil }
        self = link
    }

    /// For a notification's `userInfo`, which holds plain values only.
    var info: [AnyHashable: Any] { (try? JSONEncoder().encode(self)).map { [Self.key: $0] } ?? [:] }
}

extension RequestList.Request {
    /// As Discover lists it, for its page. Nothing when Seerr has no TMDB number for it.
    var listed: SearchResults.Title? {
        tmdbId.map { SearchResults.Title(id: $0, type: type, title: title, year: year, summary: "", status: 5, picture: picture) }
    }
}

extension Finding {
    /// As Discover lists it, for its page. Nothing for one the selector couldn't name.
    var listed: SearchResults.Title? {
        tmdbId.map { SearchResults.Title(id: $0, type: kind, title: title, year: "", summary: "", status: 2, picture: picture) }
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

/// Motion is quick and never bounces. Scale and movement stop under Reduce Motion; fades stay.
/// Nothing animates in answer to a key press.
enum Motion {
    static let press = Animation.easeOut(duration: 0.12)
    static let hover = Animation.smooth(duration: 0.2)
    static let layout = Animation.smooth(duration: 0.3)
    static let appear = Animation.easeOut(duration: 0.2)
    static let progress = Animation.linear(duration: 0.4)
}

extension AnyTransition {
    /// For what comes up over a film: it fades in as it rises a little, and only fades under Reduce Motion.
    static func rising(_ reduceMotion: Bool) -> AnyTransition {
        reduceMotion ? .opacity : .opacity.combined(with: .offset(y: 12))
    }

    /// For a line that others make room for as it comes: it fades in once they are out of its place, and is gone before
    /// they are back.
    static var onceThereIsRoom: AnyTransition {
        .asymmetric(insertion: .opacity.animation(Motion.appear.delay(0.15)), removal: .opacity.animation(Motion.press))
    }
}

/// Views side by side, running onto the next line where the width runs out, as words do. One wider than a whole line gets
/// the line to itself and wraps inside it.
struct Flow: Layout {
    var spacing: CGFloat = 22
    var lineSpacing: CGFloat = 8
    /// Where a line stands that is shorter than the longest.
    var alignment: HorizontalAlignment = .leading

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let lines = lines(subviews, width: proposal.width ?? .infinity)
        return CGSize(width: lines.map(\.width).max() ?? 0,
                      height: lines.map(\.height).reduce(0, +) + lineSpacing * CGFloat(max(lines.count - 1, 0)))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for line in lines(subviews, width: bounds.width) {
            var x = alignment == .center ? bounds.midX - line.width / 2 : bounds.minX
            for view in line.views {
                subviews[view.index].place(at: CGPoint(x: x, y: y + line.height / 2), anchor: .leading,
                                           proposal: ProposedViewSize(view.size))
                x += view.size.width + spacing
            }
            y += line.height + lineSpacing
        }
    }

    private struct Line {
        var views: [(index: Int, size: CGSize)] = []
        var width: CGFloat = 0
        var height: CGFloat = 0
    }

    private func lines(_ subviews: Subviews, width: CGFloat) -> [Line] {
        var lines: [Line] = []
        for (index, subview) in subviews.enumerated() {
            var size = subview.sizeThatFits(.unspecified)
            if size.width > width { size = subview.sizeThatFits(ProposedViewSize(width: width, height: nil)) }
            // Half a point of give, as the width placed in can be the measured one rounded.
            if let last = lines.last, last.width + spacing + size.width <= width + 0.5 {
                lines[lines.count - 1].views.append((index, size))
                lines[lines.count - 1].width += spacing + size.width
                lines[lines.count - 1].height = max(last.height, size.height)
            } else {
                lines.append(Line(views: [(index, size)], width: size.width, height: size.height))
            }
        }
        return lines
    }
}

/// Over the picture at the top of a page: dark at the lower left, where its white words stand, and turning into the page
/// at its foot.
struct HeroShade: View {
    let page: Color
    /// From the foot of the words to the foot of the picture.
    let foot: CGFloat
    /// How tall the words are, where the picture can go on far above them, as on an iPad held upright: up there it is no
    /// darker than the status bar's own white words need.
    var words: CGFloat?
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        ZStack {
            if let words {
                side(middle: 0.25, end: 1).mask(alignment: .bottom) { part(above: .black, behind: .clear, words) }
                behindWords.mask(alignment: .bottom) { part(above: .clear, behind: .black, words) }
            } else {
                behindWords
            }
            PageFade(page: page, start: 0.6, foot: foot)
        }
    }

    private var behindWords: some View {
        ZStack {
            // The words are as wide in every window, so on a narrow picture the dark reaches as far across it as on a wide one.
            GeometryReader { picture in side(middle: 0.4, end: max(1400 / max(picture.size.width, 1), 1)) }
            if scheme == .light {
                RadialGradient(colors: [.black.opacity(0.8), .clear], center: .bottomLeading, startRadius: 0, endRadius: 900)
            }
        }
    }

    /// Dark at the left edge and clear towards the right one, or towards `end` of the picture's widths.
    private func side(middle: Double, end: CGFloat) -> LinearGradient {
        LinearGradient(stops: [.init(color: .black.opacity(0.6), location: 0), .init(color: .black.opacity(middle), location: 0.42),
                               .init(color: .clear, location: 0.7)],
                       startPoint: .leading, endPoint: UnitPoint(x: end, y: 0.5))
    }

    /// A mask that is `above` over the words and `behind` where they stand, with a soft change between the two.
    private func part(above: Color, behind: Color, _ words: CGFloat) -> some View {
        VStack(spacing: 0) {
            above
            LinearGradient(colors: [above, behind], startPoint: .top, endPoint: .bottom).frame(height: 240)
            behind.frame(height: foot + words)
        }
    }
}

/// Why a title came as a lesser copy, as the helper says it: "Only a small 1080p copy was available; still looking for a
/// better one". White over a page's picture; on the page itself, and under a season's name, in the page's own colours.
struct LesserNote: View {
    let text: String
    var onPicture = false

    var body: some View {
        let label = Label(text, systemImage: "info.circle")
            #if os(macOS)
            .font(.system(size: 13))
            #else
            .font(.subheadline)
            #endif
            .fixedSize(horizontal: false, vertical: true)     // On two lines with larger text, rather than cut.
        if onPicture {
            label.foregroundStyle(.white.opacity(0.75)).readableOnPicture()
        } else {
            label.foregroundStyle(.secondary)
        }
    }
}

extension View {
    /// White words on a page's picture. HeroShade darkens it under them; this keeps them readable where it is still pale
    /// there, as snow or a sky is.
    func readableOnPicture() -> some View { shadow(color: .black.opacity(0.65), radius: 4) }
}

extension View {
    /// Sets `settled` once a title's name may stand in for its logo: at once where it has none, and else when the logo
    /// has loaded or a second has gone by, whichever comes first, so the name doesn't flash before a logo that is there.
    /// One that comes later takes the name's place. `asking`: whether it has a logo isn't known yet.
    func waitsForLogo(_ logo: String?, asking: Bool, of title: String, settled: Binding<Bool>) -> some View {
        onChange(of: title) { settled.wrappedValue = false }
            .task(id: title) {
                try? await Task.sleep(for: .seconds(1))
                if !Task.isCancelled { settled.wrappedValue = true }
            }
            .task(id: [title, logo ?? "", String(asking)]) {
                guard !asking else { return }
                if let logo { await Pictures.shared.load(logo) }
                if !Task.isCancelled { settled.wrappedValue = true }
            }
    }
}

/// Where a picture with white words on it turns into the page. A dark page comes in behind the words, from `start` of
/// the way down the picture. A light one would wash them out, so it comes in below them, over the last `foot` points.
struct PageFade: View {
    let page: Color
    let start: Double
    let foot: CGFloat
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        if scheme == .light {
            LinearGradient(stops: [.init(color: page.opacity(0), location: 0), .init(color: page.opacity(0.6), location: 0.45),
                                   .init(color: page.opacity(0.9), location: 0.75), .init(color: page, location: 1)],
                           startPoint: .top, endPoint: .bottom)
                .frame(height: foot)
                .frame(maxHeight: .infinity, alignment: .bottom)
        } else {
            LinearGradient(stops: [.init(color: page.opacity(0), location: start), .init(color: page, location: 1)],
                           startPoint: .top, endPoint: .bottom)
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

/// A Downloads page with nothing on it: what comes there, and the way to Discover, where it starts, or to Books on a
/// server for books alone. A server without a VPN can't download at all, and says so instead.
struct NothingDownloading: View {
    let openDiscover: () -> Void
    let openBooks: () -> Void

    var body: some View {
        let canDownload = ServerParts.shared.has("vpn")
        ContentUnavailableView {
            Label(canDownload ? "Nothing Downloading" : "Can’t Download Yet",
                  systemImage: canDownload ? "arrow.down.circle" : "lock.shield")
        } description: {
            Text(!canDownload ? ServerParts.shared.cannotDownload
                 : "\(ServerParts.shared.requestable) you ask for download here, then go to your library.")
        } actions: {
            if canDownload, ServerParts.shared.offersVideo {
                Button("Go to Discover", action: openDiscover)
            } else if canDownload, ServerParts.shared.has("books") {
                Button("Go to Books", action: openBooks)
                #if os(iOS)
                    .buttonStyle(.glass)
                #endif
            }
        }
    }
}
