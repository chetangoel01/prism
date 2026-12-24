import AVKit
import SwiftUI

/// Apple's player, full screen, with Picture in Picture and AirPlay, and over it what Apple's has no place for on
/// iPhone: Skip Intro, Up Next, and a menu for the audio, picture-based subtitles and quality.
final class VideoController: AVPlayerViewController, AVPlayerViewControllerDelegate, UIGestureRecognizerDelegate {
    /// The one on screen, or in Picture in Picture.
    private static weak var current: VideoController?
    /// Full screen, or about to be: on iPhone the rest of the app stays upright (AppDelegate). Set before it is
    /// presented, since UIKit asks then, and a mask without landscape would have nothing in common with the player's.
    private(set) static var isOnScreen = false
    private static var isPhone: Bool { UIDevice.current.userInterfaceIdiom == .phone }

    // On iPhone it plays in landscape, as the TV app does, and the app turns back upright when it closes.
    override var supportedInterfaceOrientations: UIInterfaceOrientationMask { Self.isPhone ? .landscape : .all }
    override var preferredInterfaceOrientationForPresentation: UIInterfaceOrientation {
        Self.isPhone ? .landscapeRight : super.preferredInterfaceOrientationForPresentation
    }

    private let chrome = Chrome()
    private let overlay = Passthrough()
    private var isInPicture = false

    /// Shows the player, unless it is already showing.
    static func present() {
        if let current, current.presentingViewController != nil || current.isInPicture { return }
        let controller = VideoController()
        controller.player = Player.shared.player
        controller.delegate = controller
        controller.allowsPictureInPicturePlayback = true
        controller.canStartPictureInPictureAutomaticallyFromInline = true
        controller.updatesNowPlayingInfoCenter = false     // The Player publishes what plays, for books and video alike.
        controller.modalPresentationStyle = .fullScreen
        current = controller
        isOnScreen = true
        top()?.present(controller, animated: true)
    }

    /// Closes the player, which ends what plays.
    static func close() {
        if let current, current.presentingViewController != nil {
            current.dismiss(animated: true)
        } else {
            Player.shared.stop()
        }
    }

    private static func top() -> UIViewController? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let scene = scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
        var top = scene?.keyWindow?.rootViewController
        while let next = top?.presentedViewController { top = next }
        return top
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        let host = UIHostingController(rootView: VideoOverlay(chrome: chrome, areas: overlay))
        host.view.backgroundColor = .clear
        host.view.frame = overlay.bounds
        host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        addChild(host)
        overlay.addSubview(host.view)
        host.didMove(toParent: self)
        overlay.frame = view.bounds
        overlay.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(overlay)
        // Apple's player shows and hides its controls on a tap, and keeps them while its slider is dragged; the overlay's
        // menu follows.
        let tap = UITapGestureRecognizer(target: self, action: #selector(tapped))
        let touch = UILongPressGestureRecognizer(target: self, action: #selector(touched))
        touch.minimumPressDuration = 0
        for gesture in [tap, touch] {
            gesture.cancelsTouchesInView = false
            gesture.delegate = self
            view.addGestureRecognizer(gesture)
        }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        view.bringSubviewToFront(overlay)     // Apple's player adds its controls after this view loads.
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        chrome.show()     // Apple's controls show as it opens, then hide.
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        guard isBeingDismissed else { return }
        if !isInPicture { Player.shared.stop() }
        Self.isOnScreen = false
        Self.top()?.setNeedsUpdateOfSupportedInterfaceOrientations()
    }

    @objc private func tapped(_ tap: UITapGestureRecognizer) {
        guard !overlay.point(inside: tap.location(in: overlay), with: nil) else { return }
        // A tap on one of Apple's buttons leaves its controls up; anywhere else shows or hides them.
        if isAppleButton(at: tap.location(in: view)) { chrome.show() } else { chrome.toggle() }
    }

    /// From a finger's first touch until it is lifted, wherever it goes.
    @objc private func touched(_ touch: UILongPressGestureRecognizer) {
        guard chrome.isShown else { return }
        if touch.state == .began { chrome.stay() } else if touch.state != .changed { chrome.hideSoon() }
    }

    private func isAppleButton(at spot: CGPoint) -> Bool {
        var hit = view.hitTest(spot, with: nil)
        while let one = hit, one !== view {
            if one is UIControl || one.accessibilityTraits.contains(.button) { return true }
            hit = one.superview
        }
        return false
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }

    // MARK: Picture in Picture

    func playerViewControllerWillStartPictureInPicture(_ controller: AVPlayerViewController) {
        isInPicture = true
    }

    func playerViewControllerDidStopPictureInPicture(_ controller: AVPlayerViewController) {
        isInPicture = false
        // Closed in its own window rather than brought back full screen.
        if presentingViewController == nil { Player.shared.stop() }
    }

    func playerViewController(_ controller: AVPlayerViewController,
                              restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completion: @escaping (Bool) -> Void) {
        if presentingViewController == nil, let top = Self.top() {
            Self.isOnScreen = true
            top.present(self, animated: true) { completion(true) }
        } else {
            completion(true)
        }
    }
}

/// Whether Apple's controls are likely on show, so the overlay's menu comes and goes with them: shown on a tap, kept
/// while paused or touched, and hidden a little under three seconds later, as theirs are.
@Observable final class Chrome {
    private(set) var isShown = true
    @ObservationIgnored private var hiding: Task<Void, Never>?

    func toggle() {
        isShown.toggle()
        if isShown { hideSoon() }
    }

    func show() {
        isShown = true
        hideSoon()
    }

    func stay() { hiding?.cancel() }

    /// VoiceOver can take longer than that to get to the menu, so for it the menu stays.
    func hideSoon() {
        hiding?.cancel()
        hiding = Task {
            try? await Task.sleep(for: .seconds(2.9))
            if !Task.isCancelled, !Player.shared.isPaused, !UIAccessibility.isVoiceOverRunning { isShown = false }
        }
    }
}

/// Lets touches through to Apple's player, except on the overlay's own buttons, whose frames the overlay reports in the
/// window's coordinates: the overlay's own start at the safe area's edge, 62 points in from this view's in landscape.
final class Passthrough: UIView {
    var frames: [String: CGRect] = [:]

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        let spot = convert(point, to: nil)
        return frames.values.contains { $0.contains(spot) }
    }
}

private struct VideoOverlay: View {
    let chrome: Chrome
    let areas: Passthrough
    private let player = Player.shared
    /// The next episode's picture, asked for as this one starts, so Up Next has it when it comes.
    @State private var still: String?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            if player.playback == nil, player.failure == nil {
                ProgressView().controlSize(.large).tint(.white)
            }
            if let failure = player.failure {
                failed(failure)
            }
            if !player.line.isEmpty { subtitleLine }
            if let playback = player.playback, hasOptions(playback) {
                // Hidden rather than taken away, which would close the menu if it is open. On iPhone, in line under
                // Apple's top-right button, which sits at the safe area's edge 24 points down. On iPad the status bar comes
                // and goes with Apple's controls, and the safe area with it: there the distance is from the screen's edge.
                OptionsMenu(chrome: chrome)
                    .accessibilityHidden(!chrome.isShown)
                    .overlay { if chrome.isShown { Color.clear.area("options", areas) } }
                    .padding(.top, isPhone ? 80 : 96)
                    .padding(.trailing, isPhone ? 0 : 20)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                    .ignoresSafeArea(edges: isPhone ? [] : .top)
            }
            VStack(alignment: .trailing, spacing: 12) {
                Spacer()
                if !player.notice.isEmpty {
                    Text(player.notice).font(.callout.weight(.medium)).padding(.horizontal, 14).padding(.vertical, 8)
                        .glassEffect()
                }
                if let next = player.playback?.next, let seconds = player.upNext {
                    UpNextCard(next: next, seconds: seconds, still: still)
                        .area("upNext", areas)
                        .transition(.rising(reduceMotion))
                } else if let segment = player.skippable {
                    Button(segment.kind == "recap" ? "Skip Recap" : "Skip Intro") { player.skip() }
                        .font(.headline)
                        .buttonStyle(.glass)
                        .controlSize(.large)
                        .area("skip", areas)
                        .transition(.rising(reduceMotion))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .trailing)
            .padding(.top, 64)
            .padding(.bottom, 120)
            .padding(.horizontal, 20)
        }
        .environment(\.colorScheme, .dark)
        .animation(Motion.appear, value: player.skippable == nil)
        .animation(Motion.appear, value: player.upNext == nil)
        // Paused from the lock screen or AirPods, Apple's controls stay as they were; once it plays, they hide soon.
        .onChange(of: player.isPaused) { if !player.isPaused, chrome.isShown { chrome.hideSoon() } }
        .task(id: player.playback?.next?.id) {
            struct Reply: Decodable { let picture: String? }
            still = nil
            guard let id = player.playback?.next?.id,
                  let reply: Reply = try? await Helper.call("episodeStill", ["id": id], timeout: 15), let picture = reply.picture else { return }
            still = picture
            await Pictures.shared.load(picture)
        }
    }

    private func failed(_ failure: String) -> some View {
        VStack(spacing: 14) {
            Image(systemName: "exclamationmark.triangle").font(.largeTitle).foregroundStyle(.secondary)
            Text("Couldn’t Play This").font(.title3.bold())
            Text(failure).font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
            HStack(spacing: 12) {
                Button("Close") { VideoController.close() }.buttonStyle(.glass)
                Button("Try Again") { Task { await player.retry() } }.buttonStyle(.glassProminent)
            }
            .controlSize(.large)
        }
        .padding(24)
        .frame(maxWidth: 360)
        .glassEffect(in: .rect(cornerRadius: 28))
        .area("failure", areas)
    }

    /// A download's subtitles, drawn as Apple's player draws them, above its controls while they show.
    private var subtitleLine: some View {
        VStack {
            Spacer()
            Text(player.line)
                .font(.title3.weight(.medium))
                .multilineTextAlignment(.center)
                .foregroundStyle(.white)
                .padding(.horizontal, 8)
                .padding(.vertical, 2)
                .background(.black.opacity(0.6), in: .rect(cornerRadius: 4))
                .frame(maxWidth: 720)
        }
        .padding(.bottom, chrome.isShown ? 110 : 28)
        .padding(.horizontal, 40)
        .animation(Motion.appear, value: chrome.isShown)
        .allowsHitTesting(false)
    }

    private var isPhone: Bool { UIDevice.current.userInterfaceIdiom == .phone }

    private func hasOptions(_ playback: Playback) -> Bool {
        !playback.isKept || !playback.subtitles.isEmpty
    }
}

/// The round button over a movie: the audio, the picture-based subtitles Jellyfin burns in, and the quality. Text subtitles
/// are in Apple's menu, but for a download's, which are drawn over the picture and picked here. A view of its own, so that
/// its menu isn't built again under the finger as a subtitle changes or Apple's controls go.
private struct OptionsMenu: View {
    let chrome: Chrome
    private let player = Player.shared

    var body: some View {
        Menu {
            if let playback = player.playback {
                if playback.audio.count > 1 {
                    Picker("Audio", selection: Binding(get: { playback.audioIndex ?? -1 }, set: { index in
                        if let audio = playback.audio.first(where: { $0.index == index }) { Task { await player.choose(audio) } }
                    })) {
                        ForEach(playback.audio, id: \.index) { Text($0.title).tag($0.index) }
                    }
                    .pickerStyle(.menu)
                }
                if playback.isKept {
                    Picker("Subtitles", selection: Binding(get: { player.drawn?.index ?? -1 }, set: { index in
                        player.pick(playback.subtitles.first { $0.index == index })
                    })) {
                        Text("Off").tag(-1)
                        ForEach(playback.subtitles, id: \.index) { Text($0.title).tag($0.index) }
                    }
                    .pickerStyle(.menu)
                }
                let pictures = playback.subtitles.filter(\.burnIn)
                if !pictures.isEmpty {
                    Picker("Picture Subtitles", selection: Binding(get: { player.burn }, set: { index in
                        Task { await player.burnIn(pictures.first { $0.index == index }) }
                    })) {
                        Text("Off").tag(-1)
                        ForEach(pictures, id: \.index) { Text($0.title).tag($0.index) }
                    }
                    .pickerStyle(.menu)
                }
                if !playback.isKept {
                    Picker("Quality", selection: Binding(get: { player.quality }, set: { quality in
                        Task { await player.choose(quality) }
                    })) {
                        ForEach(Player.Quality.allCases) { Text($0 == .automatic ? player.automaticName : $0.name).tag($0) }
                    }
                    .pickerStyle(.menu)
                }
            }
        } label: {
            OptionsLabel(chrome: chrome)
        }
        .accessibilityLabel(player.playback?.isKept == true ? "Subtitles" : "Audio and Quality")
    }
}

/// It fades by itself: on iPad, the open menu of a button that is faded as a whole closes on a press on Quality.
private struct OptionsLabel: View {
    let chrome: Chrome
    private let player = Player.shared

    var body: some View {
        Group {
            if player.isSwitching {
                ProgressView()
            } else {
                Image(systemName: "slider.horizontal.3").font(.title3).keepsToItsRoom()
            }
        }
        .foregroundStyle(.white)     // As Apple's own buttons beside it.
        .frame(width: 44, height: 44)
        .glassEffect(.regular.interactive(), in: .circle)
        .opacity(chrome.isShown ? 1 : 0)
        .animation(Motion.appear, value: chrome.isShown)
    }
}

/// The next episode's still, its name and how soon it plays, with Play. Its colours are its own: glass takes them from
/// what is behind, and credits are mostly black, which turned the button dark grey.
private struct UpNextCard: View {
    let next: Playback.Next
    let seconds: Double
    let still: String?
    @Environment(\.dynamicTypeSize) private var size
    private let player = Player.shared

    var body: some View {
        HStack(spacing: 12) {
            // The largest text has the still's room.
            if !size.isAccessibilitySize {
                Color.clear
                    .aspectRatio(16.0 / 9, contentMode: .fit)
                    .frame(width: 112)
                    .overlay {
                        if let image = still.flatMap({ Pictures.shared[$0] }) {
                            Image(uiImage: image).resizable().scaledToFill()
                        }
                    }
                    .background(.white.opacity(0.12))
                    .clipShape(.rect(cornerRadius: 10))
            }
            VStack(alignment: .leading, spacing: 2) {
                Text("Up Next · \(next.subtitle)").font(.caption.weight(.semibold)).foregroundStyle(.white.opacity(0.75))
                Text(next.title).font(.headline).lineLimit(size.isAccessibilitySize ? 2 : 1)
                if player.playsNext {
                    Text("Plays in \(Duration.seconds(Int(seconds)).formatted(.units(allowed: [.seconds], width: .wide)))")
                        .font(.caption).foregroundStyle(.white.opacity(0.75)).monospacedDigit()
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Button { player.playNext() } label: { Label("Play", systemImage: "play.fill") }
                .buttonStyle(PadPrimaryButton())
                .fixedSize()
            Button("Close", systemImage: "xmark") { player.closeUpNext() }
                .labelStyle(.iconOnly).buttonStyle(.glass).controlSize(.large)
        }
        .foregroundStyle(.white)
        .padding(12)
        .frame(maxWidth: size.isAccessibilitySize ? 640 : 520)
        .background(.black.opacity(0.35), in: .rect(cornerRadius: 24))
        .glassEffect(in: .rect(cornerRadius: 24))
        // Larger, it would be taller than the film on an iPhone.
        .dynamicTypeSize(...DynamicTypeSize.accessibility2)
    }
}

private extension View {
    /// Reports this control's frame, so touches on it reach it rather than Apple's player under it.
    func area(_ name: String, _ areas: Passthrough) -> some View {
        onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { areas.frames[name] = $0 }
            .onDisappear { areas.frames[name] = nil }
    }
}
