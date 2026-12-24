import AVKit
import SwiftUI

/// Apple's own tvOS player for a movie or an episode, full screen over the app, as the TV app plays. Its subtitle and
/// audio-output menus are the system's; the app adds Quality, the stream's audio language and picture-based subtitles to
/// its transport bar, and Skip Intro and Next Episode as its buttons over the picture. Back closes it and ends what plays.
final class VideoController: AVPlayerViewController, AVPlayerViewControllerDelegate {
    private(set) static var isOnScreen = false
    private static weak var current: VideoController?

    private var watcher: Task<Void, Never>?
    private let notice = UILabel()
    /// What the transport bar's menus and the buttons over the picture were made from, so they are made again only
    /// when it changes.
    private var menusFor = ""
    private var actionsFor = ""
    private weak var describedItem: AVPlayerItem?

    /// Shows the player, unless it is already showing.
    static func present() {
        if let current, current.presentingViewController != nil { return }
        guard let top = top() else { return }
        let controller = VideoController()
        controller.player = Player.shared.player
        controller.delegate = controller
        controller.modalPresentationStyle = .fullScreen
        current = controller
        isOnScreen = true
        top.present(controller, animated: true)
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
        notice.font = .preferredFont(forTextStyle: .headline)
        notice.textColor = .white
        notice.numberOfLines = 0
        notice.textAlignment = .right
        notice.layer.shadowColor = UIColor.black.cgColor
        notice.layer.shadowOpacity = 0.8
        notice.layer.shadowRadius = 6
        notice.layer.shadowOffset = .zero
        notice.translatesAutoresizingMaskIntoConstraints = false
        if let overlay = contentOverlayView {
            overlay.addSubview(notice)
            NSLayoutConstraint.activate([
                notice.topAnchor.constraint(equalTo: overlay.safeAreaLayoutGuide.topAnchor, constant: 20),
                notice.trailingAnchor.constraint(equalTo: overlay.safeAreaLayoutGuide.trailingAnchor, constant: -20),
                notice.widthAnchor.constraint(lessThanOrEqualToConstant: 900),
            ])
        }
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        watcher?.cancel()
        watcher = Task { [weak self] in
            while !Task.isCancelled {
                self?.update()
                try? await Task.sleep(for: .milliseconds(500))
            }
        }
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        watcher?.cancel()
        watcher = nil
        guard isBeingDismissed else { return }
        Player.shared.stop()
        Self.isOnScreen = false
    }

    /// Brings the menus, the buttons over the picture and the title in the info panel in line with what plays.
    private func update() {
        let player = Player.shared
        notice.text = player.failure ?? (player.notice.isEmpty ? nil : player.notice)
        if let item = player.player.currentItem, item !== describedItem, let playback = player.playback {
            describedItem = item
            describe(item, playback)
        }
        let menus = [player.playback?.session ?? "", player.automaticName, "\(player.quality.rawValue)",
                     "\(player.playback?.audioIndex ?? -1)", "\(player.burn)", "\(player.isSwitching)"].joined(separator: "|")
        if menus != menusFor {
            menusFor = menus
            transportBarCustomMenuItems = makeMenus()
        }
        let next = player.playback?.next
        let actions = [player.skippable.map { "\($0.kind)\($0.start)" } ?? "", player.upNext == nil ? "" : "next",
                       next?.id ?? ""].joined(separator: "|")
        if actions != actionsFor {
            actionsFor = actions
            contextualActions = makeActions()
        }
    }

    private func makeMenus() -> [UIMenuElement] {
        let player = Player.shared
        guard let playback = player.playback, !playback.isBook else { return [] }
        var menus: [UIMenuElement] = []
        if !playback.isKept {
            let qualities = Player.Quality.allCases.map { quality in
                UIAction(title: quality == .automatic ? player.automaticName : quality.name,
                         state: player.quality == quality ? .on : .off) { _ in
                    Task { await Player.shared.choose(quality) }
                }
            }
            menus.append(UIMenu(title: "Quality", image: UIImage(systemName: "dial.medium"), options: .singleSelection, children: qualities))
        }
        // Jellyfin streams one audio at a time: another language is a new stream from where the person is.
        if playback.audio.count > 1 {
            let audio = playback.audio.map { track in
                UIAction(title: track.title, state: track.index == playback.audioIndex ? .on : .off) { _ in
                    Task { await Player.shared.choose(track) }
                }
            }
            menus.append(UIMenu(title: "Audio Language", image: UIImage(systemName: "globe"), options: .singleSelection, children: audio))
        }
        // Picture-based subtitles are burned into a stream of their own; the text ones are in the system's menu.
        let pictures = playback.subtitles.filter(\.burnIn)
        if !pictures.isEmpty {
            let off = UIAction(title: "Off", state: player.burn < 0 ? .on : .off) { _ in Task { await Player.shared.burnIn(nil) } }
            let choices = pictures.map { subtitles in
                UIAction(title: subtitles.title, state: subtitles.index == player.burn ? .on : .off) { _ in
                    Task { await Player.shared.burnIn(subtitles) }
                }
            }
            menus.append(UIMenu(title: "More Subtitles", image: UIImage(systemName: "captions.bubble"), options: .singleSelection,
                                children: [off] + choices))
        }
        return menus
    }

    /// Skip Intro or Skip Recap while one plays, and Next Episode once the credits start.
    private func makeActions() -> [UIAction] {
        let player = Player.shared
        var actions: [UIAction] = []
        if let skippable = player.skippable {
            actions.append(UIAction(title: skippable.kind == "recap" ? "Skip Recap" : "Skip Intro") { _ in Player.shared.skip() })
        }
        // One steady title: the player sizes its button once, so a countdown in it would be cut off as it changes.
        if player.upNext != nil, player.playback?.next != nil {
            actions.append(UIAction(title: "Next Episode", image: UIImage(systemName: "forward.end.fill")) { _ in Player.shared.playNext() })
        }
        return actions
    }

    /// The title, the show and episode, and the poster, for the transport bar and the info panel.
    private func describe(_ item: AVPlayerItem, _ playback: Playback) {
        func entry(_ identifier: AVMetadataIdentifier, _ value: any NSCopying & NSObjectProtocol) -> AVMetadataItem {
            let entry = AVMutableMetadataItem()
            entry.identifier = identifier
            entry.value = value
            entry.extendedLanguageTag = "und"
            return entry
        }
        var metadata = [entry(.commonIdentifierTitle, playback.title as NSString)]
        if !playback.subtitle.isEmpty { metadata.append(entry(.iTunesMetadataTrackSubTitle, playback.subtitle as NSString)) }
        if let picture = Player.shared.playing?.picture ?? playback.picture, let image = Pictures.shared[picture],
           let data = image.jpegData(compressionQuality: 0.9) {
            metadata.append(entry(.commonIdentifierArtwork, data as NSData))
        }
        item.externalMetadata = metadata
    }
}
