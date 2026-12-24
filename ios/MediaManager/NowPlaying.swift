import AVKit
import SwiftUI

/// The audiobook playing, as Apple's Books shows it: the cover, the chapter, the timeline, and the speed, AirPlay,
/// sleep timer and chapters under the controls.
struct NowPlayingScreen: View {
    private let player = Player.shared
    @State private var isShowingChapters = false
    @State private var reading: Reader.Book?

    private var cover: String? { player.book?.picture ?? player.playback?.picture }

    /// The book playing, as the library has it.
    private var book: BookLibrary.Book? {
        player.book.flatMap { playing in Store.shared.books?.books.first { $0.audiobook?.item == playing.id } }
    }

    /// The book playing, when its ebook can be read along with it.
    private var readsAlong: Reader.Book? {
        guard let book, BookAbouts.shared[book.id]?.readAlong == .ready, Store.shared.canRead(book) else { return nil }
        return Reader.Book(book)
    }

    var body: some View {
        let playback = player.playback
        VStack(spacing: 0) {
            Spacer(minLength: 16)
            Artwork(id: cover, title: playback?.title ?? book?.title ?? "", symbol: "headphones", aspect: 1, radius: 14)
                .frame(maxWidth: 340)
                .shadow(color: .black.opacity(0.4), radius: 24, y: 12)
                .scaleEffect(player.isPaused ? 0.88 : 1)
                .animation(.spring(duration: 0.45, bounce: 0.25), value: player.isPaused)
            Spacer(minLength: 24)
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    // The book tapped, until the stream answers.
                    Text(playback?.title ?? book?.title ?? " ").font(.title3.bold()).lineLimit(1)
                    Text(playback?.subtitle ?? book?.author ?? " ").font(.body).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            if let failure = player.failure {
                Text(failure).font(.footnote).foregroundStyle(Color.amber).frame(maxWidth: .infinity, alignment: .leading).padding(.top, 8)
            }
            Timeline(audio: book?.audiobook).padding(.top, 20)
            transport.padding(.vertical, 24)
            extras
            Spacer(minLength: 12)
        }
        .padding(.horizontal, 28)
        .frame(maxWidth: 520)
        .frame(maxWidth: .infinity)
        .background { backdrop }
        .environment(\.colorScheme, .dark)
        .presentationDragIndicator(.visible)
        .sheet(isPresented: $isShowingChapters) { Chapters() }
        // Read Along: the text over Now Playing, at the sentence being read, with the audiobook's controls under it.
        .fullScreenCover(item: $reading) { _ in ReaderScreen() }
        .onChange(of: reading) { if let reading { Task { await Reader.shared.readAlong(reading, from: player.position) } } }
        .task(id: book?.id) { if let book { await BookAbouts.shared.load(book.id) } }
    }

    /// The cover, blurred to its colors, as Books does behind its player.
    private var backdrop: some View {
        ZStack {
            Color.black
            if let cover, let image = Pictures.shared[cover] {
                Image(uiImage: image).resizable().scaledToFill().blur(radius: 60, opaque: true).opacity(0.75)
            }
            Color.black.opacity(0.25)
        }
        .ignoresSafeArea()
    }

    private var transport: some View {
        HStack {
            Spacer()
            Button { player.skip(by: -Double(player.skipBack)) } label: {
                Label("Back \(player.skipBack) Seconds", systemImage: "gobackward.\(player.skipBack)")
                    .font(.system(size: 34)).takesTaps(width: 60, height: 60)
            }
            Spacer()
            Button { player.togglePlay() } label: {
                Label(player.isPaused ? "Play" : "Pause", systemImage: player.isPaused ? "play.fill" : "pause.fill")
                    .font(.system(size: 52)).contentTransition(.symbolEffect(.replace)).takesTaps(width: 80, height: 60)
            }
            Spacer()
            Button { player.skip(by: Double(player.skipForward)) } label: {
                Label("Forward \(player.skipForward) Seconds", systemImage: "goforward.\(player.skipForward)")
                    .font(.system(size: 34)).takesTaps(width: 60, height: 60)
            }
            Spacer()
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.plain)
        .disabled(player.playback == nil)
    }

    private var extras: some View {
        HStack {
            Menu {
                Picker("Speed", selection: Binding(get: { player.speed }, set: { player.setSpeed($0) })) {
                    ForEach(Preferences.speeds.map(Float.init), id: \.self) { Text(speedName($0)).tag($0) }
                }
            } label: {
                Text(speedName(player.speed)).font(.body.weight(.semibold)).monospacedDigit().takesTaps(width: 52)
            }
            .accessibilityLabel("Speed")
            Spacer()
            RoutePicker().frame(width: 44, height: 44)
            Spacer()
            Menu {
                Picker("Sleep Timer", selection: Binding(get: { player.sleep }, set: { player.setSleep($0) })) {
                    Text("Off").tag(Player.Sleep?.none)
                    ForEach([5, 10, 15, 30, 45, 60], id: \.self) { Text("\($0) Minutes").tag(Player.Sleep?.some(.minutes($0))) }
                    if player.playback?.chapters.isEmpty == false {
                        Text("End of Chapter").tag(Player.Sleep?.some(.chapterEnd))
                    }
                }
            } label: {
                Group {
                    if let minutes = player.sleepMinutesLeft {
                        Text("\(minutes) min").font(.body.weight(.semibold)).monospacedDigit()
                    } else {
                        Image(systemName: player.sleep == nil ? "moon.zzz" : "moon.zzz.fill").font(.title3)
                    }
                }
                .takesTaps(width: 64)
            }
            .accessibilityLabel("Sleep Timer")
            if let readsAlong {
                Spacer()
                Button { reading = readsAlong } label: {
                    Label("Read Along", systemImage: "book.pages").font(.title3).takesTaps()
                }
            }
            Spacer()
            Button { isShowingChapters = true } label: {
                Label("Chapters", systemImage: "list.bullet").font(.title3).takesTaps()
            }
            .disabled(player.playback?.chapters.isEmpty != false)
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.plain)
        .lineLimit(1)
        .minimumScaleFactor(0.6)     // "1.25×" and "45 min", in larger text.
        .keepsToItsRoom()
        // Drawn as if 36 tall, as before: the room above and below is only for a finger.
        .padding(.vertical, -4)
        .foregroundStyle(.secondary)
    }

    private func speedName(_ speed: Float) -> String {
        speed.formatted(.number.precision(.fractionLength(0...2))) + "×"
    }
}

/// Where the person is in the book: drag to move, with the time gone, the chapter and the time left. Until the stream
/// answers, where the person left the book tapped (`audio`).
private struct Timeline: View {
    let audio: BookLibrary.Book.Audiobook?
    private let player = Player.shared
    @State private var dragging: Double?

    /// Where the book picks up: as Audiobookshelf has it, or offline, where the person got to on this device.
    private var start: Double {
        guard let audio else { return 0 }
        return (Reach.shared.isOnline ? audio.resumeAt : Downloaded.shared.resumePoint(of: .book(audio.item))) ?? 0
    }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.5)) { _ in
            let isWaiting = player.playback == nil
            let length = max(isWaiting ? audio?.duration ?? 0 : player.length, 1)
            let at = dragging ?? (isWaiting ? start : player.position)
            VStack(spacing: 8) {
                Slider(value: Binding(get: { min(at, length) }, set: { dragging = $0 }), in: 0...length) { editing in
                    if !editing, let dragging { player.seek(to: dragging) }
                    if !editing { dragging = nil }
                }
                .tint(.white)
                .disabled(isWaiting)
                .accessibilityLabel("Position")
                .accessibilityValue(clock(at) + " of " + clock(length))
                .accessibilityAdjustableAction { direction in
                    player.skip(by: direction == .increment ? Double(player.skipForward) : -Double(player.skipBack))
                }
                HStack {
                    Text(clock(at)).frame(minWidth: 60, alignment: .leading)
                    Spacer()
                    Text(chapterTitle(at)).lineLimit(1)
                    Spacer()
                    Text("-" + clock(length - at)).frame(minWidth: 60, alignment: .trailing)
                }
                .font(.caption.weight(.medium))
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            }
        }
    }

    private func chapterTitle(_ at: Double) -> String {
        guard let chapters = player.playback?.chapters, let index = chapters.lastIndex(where: { $0.start <= at + 0.5 }) else { return "" }
        return chapters[index].title
    }
}

/// "1:02:03", or "4:05" under an hour.
func clock(_ seconds: Double) -> String {
    let whole = Int(max(seconds, 0).rounded(.down))
    let (hours, minutes, rest) = (whole / 3600, whole / 60 % 60, whole % 60)
    return hours > 0 ? String(format: "%d:%02d:%02d", hours, minutes, rest) : String(format: "%d:%02d", minutes, rest)
}

/// The book's chapters, the one playing marked; one jumps to its start.
private struct Chapters: View {
    @Environment(\.dismiss) private var dismiss
    private let player = Player.shared

    var body: some View {
        NavigationStack {
            List {
                ForEach(Array((player.playback?.chapters ?? []).enumerated()), id: \.offset) { index, chapter in
                    Button {
                        player.seek(to: chapter.start)
                        dismiss()
                    } label: {
                        HStack {
                            Text(chapter.title.isEmpty ? "Chapter \(index + 1)" : chapter.title)
                                .fontWeight(index == player.chapter ? .semibold : .regular)
                            Spacer()
                            Text(clock(chapter.start)).foregroundStyle(.secondary).monospacedDigit()
                        }
                    }
                    .tint(.primary)
                }
            }
            .navigationTitle("Chapters")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done", systemImage: "checkmark") { dismiss() } }
            }
        }
        .presentationDetents([.medium, .large])
    }
}

/// AirPlay and Bluetooth, the system's own picker.
private struct RoutePicker: UIViewRepresentable {
    func makeUIView(context: Context) -> AVRoutePickerView {
        let picker = AVRoutePickerView()
        picker.tintColor = .secondaryLabel
        picker.activeTintColor = .label
        return picker
    }

    func updateUIView(_ view: AVRoutePickerView, context: Context) {}
}

/// The book playing, over the tab bar, as Apple's apps show what plays there.
struct MiniPlayer: View {
    private let player = Player.shared

    var body: some View {
        HStack(spacing: 12) {
            Artwork(id: player.book?.picture ?? player.playback?.picture, title: "", symbol: "headphones", aspect: 1, radius: 6)
                .frame(width: 32)
            VStack(alignment: .leading, spacing: 0) {
                Text(player.playback?.title ?? " ").font(.subheadline.weight(.medium)).lineLimit(1)
                if let chapter = player.chapter, let title = player.playback?.chapters[chapter].title, !title.isEmpty {
                    Text(title).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            Spacer(minLength: 0)
            Button(player.isPaused ? "Play" : "Pause", systemImage: player.isPaused ? "play.fill" : "pause.fill") { player.togglePlay() }
                .contentTransition(.symbolEffect(.replace))
                .font(.title3)
            Button("Forward \(player.skipForward) Seconds", systemImage: "goforward.\(player.skipForward)") {
                player.skip(by: Double(player.skipForward))
            }
            .font(.title3)
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.plain)
        .padding(.horizontal, 14)
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)     // The bar stays one height, which holds two lines of no more.
        .contentShape(.rect)
        .onTapGesture { player.isShowingBook = true }
        .accessibilityAction(named: "Open Now Playing") { player.isShowingBook = true }
    }
}
