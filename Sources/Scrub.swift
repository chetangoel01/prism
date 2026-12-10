import AVKit
import SwiftUI

/// A picture of the title over Apple's timeline, where the pointer is, as the Apple TV app shows. AVKit shows none
/// for a stream like this one and offers no way in, so the canvas watches the pointer without taking its events and
/// finds the timeline in the player's own controls each time it moves: they come and go, and the person can drag them.
/// If a later macOS draws its controls differently, no picture shows and the player works as before.
final class ScrubCanvas: NSHostingView<ScrubPicture> {
    private var monitor: Any?
    var scrub: Scrub { rootView.scrub }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        monitor.map(NSEvent.removeMonitor)
        monitor = nil
        guard window != nil else { return scrub.hide() }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved, .mouseExited, .leftMouseDown, .leftMouseDragged, .leftMouseUp]) {
            [weak self] event in
            if let self, event.window === self.window { self.follow(event) }
            return event
        }
    }

    /// Apple's timeline in a player view, while it shows.
    static func timeline(in player: NSView) -> NSView? {
        func find(_ view: NSView) -> NSView? {
            if String(describing: type(of: view)).contains("TimelineScrubber") { return view }
            return view.subviews.lazy.compactMap(find).first
        }
        guard let found = find(player), !found.isHiddenOrHasHiddenAncestor,
              sequence(first: found, next: \.superview).allSatisfy({ $0.alphaValue > 0.05 }) else { return nil }
        return found
    }

    private var dragging = false

    private func follow(_ event: NSEvent) {
        var player = superview
        while let view = player, !(view is AVPlayerView) { player = view.superview }
        guard let player, let timeline = Self.timeline(in: player), Player.shared.hasThumbnails else { return scrub.hide() }
        let point = convert(event.locationInWindow, from: nil)
        // Where its knob's middle goes, so the picture is of where a click there would play from.
        let bar = timeline.convert(timeline.bounds, to: self).insetBy(dx: Self.inset, dy: 0)
        let near = bar.insetBy(dx: -Self.inset, dy: -10)
        switch event.type {
        case .leftMouseDown: dragging = near.contains(point)
        case .leftMouseUp: dragging = false
        default: break
        }
        guard dragging || near.contains(point), bar.width > 0 else { return scrub.hide() }
        let fraction = min(max((point.x - bar.minX) / bar.width, 0), 1)
        // Above the controls, which hide what is under them.
        let panel = sequence(first: timeline, next: \.superview).first { String(describing: type(of: $0)).contains("Movable") }
        let top = (panel ?? timeline).convert((panel ?? timeline).bounds, to: self).minY
        scrub.show(fraction: fraction, x: bar.minX + fraction * bar.width, bottom: top - 10, width: bounds.width)
    }

    /// How far in from each end of the timeline its knob's middle stops, measured on macOS 27.
    static let inset: CGFloat = 10.5
}

/// Where the picture is and what it shows.
@Observable
final class Scrub {
    private(set) var isShown = false
    private(set) var time = 0.0
    private(set) var picture: CGImage?
    /// The middle of the picture's bottom edge, and the canvas's width.
    private(set) var x: CGFloat = 0
    private(set) var bottom: CGFloat = 0
    private(set) var width: CGFloat = 0
    /// The title the picture is from: one left from the last title doesn't show.
    @ObservationIgnored private var pictureOf: String?
    @ObservationIgnored private var isHovering = false
    @ObservationIgnored private var wanted: Double?
    @ObservationIgnored private var isLoading = false

    func show(fraction: Double, x: CGFloat, bottom: CGFloat, width: CGFloat) {
        let length = Player.shared.length
        guard length > 0 else { return hide() }
        (time, self.x, self.bottom, self.width, isHovering) = (fraction * length, x, bottom, width, true)
        want(time)
        reveal()
    }

    func hide() {
        (isHovering, wanted) = (false, nil)
        guard isShown else { return }
        withAnimation(.easeOut(duration: 0.15)) { isShown = false }
    }

    /// Shows a picture of this title, while the pointer is on the timeline.
    private func reveal() {
        guard isHovering, !isShown, picture != nil, pictureOf == Player.shared.playback?.id else { return }
        withAnimation(.easeOut(duration: 0.15)) { isShown = true }
    }

    /// Asks for one picture at a time, the latest wanted next, so pictures never arrive out of order.
    private func want(_ time: Double) {
        wanted = time
        guard !isLoading else { return }
        isLoading = true
        Task {
            while let time = wanted {
                wanted = nil
                let title = Player.shared.playback?.id
                guard let image = await Player.shared.thumbnail(at: time), title == Player.shared.playback?.id else { continue }
                (picture, pictureOf) = (image, title)
                reveal()
            }
            isLoading = false
        }
    }

    /// The time as the player's own controls write it.
    var clock: String {
        let whole = Int(time), rest = String(format: "%02d:%02d", whole / 60 % 60, whole % 60)
        return Player.shared.length >= 3600 ? String(format: "%02d:", whole / 3600) + rest : rest
    }

    var shows: Bool { isShown && pictureOf != nil && pictureOf == Player.shared.playback?.id }
}

struct ScrubPicture: View {
    let scrub: Scrub

    var body: some View {
        if let picture = scrub.picture {
            let wide = min(max(scrub.width * 0.16, 160), 260)
            let size = CGSize(width: wide, height: wide * CGFloat(picture.height) / CGFloat(max(picture.width, 1)))
            VStack(spacing: 0) {
                Color.clear.frame(height: max(scrub.bottom, 0)).overlay(alignment: .bottomLeading) {
                    VStack(spacing: 6) {
                        Image(decorative: picture, scale: 1)
                            .resizable()
                            .frame(width: size.width, height: size.height)
                            .clipShape(.rect(cornerRadius: 8))
                        Text(scrub.clock)
                            .font(.callout.weight(.semibold))
                            .monospacedDigit()
                            .foregroundStyle(.white)
                    }
                    .padding(6)
                    .background(.black.opacity(0.35), in: .rect(cornerRadius: 14))
                    .glassEffect(.regular, in: .rect(cornerRadius: 14))
                    .environment(\.colorScheme, .dark)
                    .offset(x: min(max(scrub.x - size.width / 2 - 6, 12), scrub.width - size.width - 24))
                }
                Spacer(minLength: 0)
            }
            .opacity(scrub.shows ? 1 : 0)
            .allowsHitTesting(false)
        }
    }
}
