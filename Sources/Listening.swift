import SwiftUI

/// An audiobook in the player window: its cover over controls laid out as Apple's Books lays them out. While it
/// starts, the cover shows over the controls, waiting, with the title and author the library has.
struct BookPlayer: View {
    let picture: String
    let playback: Playback?

    var body: some View {
        let book = Player.shared.libraryBook
        VStack(spacing: 0) {
            Spacer(minLength: 0)
            Picture(id: picture, title: playback?.title ?? book?.title ?? "", symbol: "headphones", width: 220)
                .shadow(color: .black.opacity(0.3), radius: 14, y: 8)
            Text(playback?.title ?? book?.title ?? " ").font(.title2.bold()).multilineTextAlignment(.center).padding(.top, 20)
            Text(playback?.subtitle ?? book?.author ?? " ").foregroundStyle(Look.onBackdrop).padding(.top, 2)
            Spacer(minLength: 20)
            ListeningControls(playback: playback, isCompact: false).frame(maxWidth: 520)
        }
        .padding(28)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(alignment: .top) { Backdrop(picture: picture).ignoresSafeArea() }
    }
}

/// Play, fifteen seconds back and thirty on (as the media keys skip in a book), the chapter's timeline and the
/// speed. Compact, they fit one row under the reader's text. Without a playback yet, they wait, greyed.
struct ListeningControls: View {
    let playback: Playback?
    let isCompact: Bool
    private var player: Player { .shared }
    /// Where the knob is while it is dragged, and where it was let go until the player gets there.
    @State private var dragged: Double?
    @State private var landing: Double?
    /// The chapter the timeline covered when the drag began, kept until the player lands: dragged to a chapter's
    /// end, the timeline would otherwise become the next chapter under the pointer.
    @State private var held: ClosedRange<Double>?

    var body: some View {
        // The player's time isn't observed: read four times a second, as the player reports it.
        TimelineView(.periodic(from: .now, by: 0.25)) { _ in
            let now = dragged ?? landing ?? player.time ?? playback?.position ?? 0
            let span = held ?? span(at: now)
            if isCompact {
                HStack(spacing: 14) {
                    transport
                    Group {
                        clock(now - span.lowerBound)
                        timeline(now, in: span)
                        clock(span.upperBound - now, left: true)
                    }
                    .opacity(playback == nil ? 0 : 1)
                    SpeedMenu(speed: player.speed)
                }
                .frame(maxWidth: 680)
            } else {
                VStack(spacing: 12) {
                    VStack(spacing: 2) {
                        timeline(now, in: span)
                        HStack {
                            clock(now - span.lowerBound)
                            Spacer()
                            if let title = chapterTitle(at: now) { Text(title).lineLimit(1).truncationMode(.middle) }
                            Spacer()
                            clock(span.upperBound - now, left: true)
                        }
                        .font(.callout)
                        .foregroundStyle(Look.onBackdrop)
                    }
                    // Nothing to place on it until the book is open: the knob would jump from the start.
                    .opacity(playback == nil ? 0 : 1)
                    ZStack {
                        HStack {
                            SpeedMenu(speed: player.speed)
                            Spacer()
                            AirPlayButton().frame(width: 28, height: 28).help("AirPlay")
                        }
                        transport
                    }
                    Text(left(from: now)).font(.callout).foregroundStyle(Look.onBackdrop).monospacedDigit()
                }
            }
        }
    }

    private var transport: some View {
        HStack(spacing: isCompact ? 14 : 30) {
            Button("Back \(player.skipBack) Seconds", systemImage: "gobackward.\(player.skipBack)") { player.skip(by: -Double(player.skipBack)) }
                .font(isCompact ? .title3 : .title)
                .keyboardShortcut(isCompact ? nil : KeyboardShortcut(.leftArrow, modifiers: []))     // As in a film.
            Button(player.isPaused ? "Play" : "Pause", systemImage: player.isPaused ? "play.fill" : "pause.fill") { player.togglePlay() }
                .font(isCompact ? .title2 : .system(size: 40))
                .frame(width: isCompact ? 28 : 52)
                .contentTransition(.symbolEffect(.replace))
                .opacity(playback == nil ? 0 : 1)
                .overlay { if playback == nil { ProgressView().controlSize(isCompact ? .small : .regular) } }
                .keyboardShortcut(isCompact ? nil : KeyboardShortcut(.space, modifiers: []))
            Button("Forward \(player.skipForward) Seconds", systemImage: "goforward.\(player.skipForward)") {
                player.skip(by: Double(player.skipForward))
            }
                .font(isCompact ? .title3 : .title)
                .keyboardShortcut(isCompact ? nil : KeyboardShortcut(.rightArrow, modifiers: []))
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.plain)
        .disabled(player.time == nil)
    }

    private func timeline(_ now: Double, in span: ClosedRange<Double>) -> some View {
        Slider(value: Binding(get: { min(max(now, span.lowerBound), span.upperBound) }, set: {
            if held == nil { held = span }
            dragged = $0
        }), in: span) { editing in
            guard !editing, let dragged else { return }
            (landing, self.dragged) = (dragged, nil)
            Task {
                await player.jump(to: dragged)
                if landing == dragged { (landing, held) = (nil, nil) }
            }
        }
        .controlSize(.small)
        .disabled(player.time == nil)
        .accessibilityLabel(chapters.isEmpty ? "Book" : "Chapter")
    }

    /// "12:04", or "−18:22" for the time left.
    private func clock(_ seconds: Double, left: Bool = false) -> some View {
        let seconds = max(seconds, 0)
        let text = Duration.seconds(seconds).formatted(.time(pattern: seconds >= 3600 ? .hourMinuteSecond : .minuteSecond))
        return Text(left ? "−" + text : text)
            .monospacedDigit()
            .font(isCompact ? .callout : nil)
            .foregroundStyle(isCompact ? .secondary : Look.onBackdrop)
            .frame(minWidth: 44, alignment: left ? .trailing : .leading)
    }

    private var chapters: [Playback.Chapter] { playback?.chapters ?? [] }
    private var duration: Double { playback?.duration ?? 0 }

    /// The chapter playing, which the timeline covers; the whole book when it has no chapters.
    private func span(at time: Double) -> ClosedRange<Double> {
        let end = max(duration, 1)
        guard let index = chapters.lastIndex(where: { $0.start <= time + 0.5 }) else { return 0...end }
        let start = chapters[index].start
        let next = chapters.indices.contains(index + 1) ? chapters[index + 1].start : end
        return start...max(next, start + 1)
    }

    private func chapterTitle(at time: Double) -> String? {
        guard let index = chapters.lastIndex(where: { $0.start <= time + 0.5 }) else { return nil }
        let title = chapters[index].title
        return title.isEmpty ? "Chapter \(index + 1)" : title
    }

    /// The book's time left at this speed, as Apple's Books counts it; a space while it starts, keeping the line.
    private func left(from time: Double) -> String {
        guard playback != nil else { return " " }
        return timeLeft(max(duration - time, 0) / Double(max(player.speed, 0.5)))
    }
}

/// A book's speed, kept for the next book, on every device.
private struct SpeedMenu: View {
    /// As the player has it, passed in so the label changes with it.
    let speed: Float
    private var player: Player { .shared }
    private static let speeds = Preferences.speeds.map(Float.init)

    var body: some View {
        Menu {
            Picker("Speed", selection: Binding(get: { speed }, set: { player.setSpeed($0) })) {
                ForEach(Self.speeds, id: \.self) { Text(Self.name($0)).tag($0) }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        } label: {
            Text(Self.name(speed)).monospacedDigit()
        }
        .menuStyle(.button)
        .buttonStyle(.borderless)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Speed")
    }

    private static func name(_ speed: Float) -> String {
        Double(speed).formatted(.number.precision(.fractionLength(0...2))) + "×"
    }
}
