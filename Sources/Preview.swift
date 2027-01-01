import AVKit
import MediaPlayer
import SwiftUI

/// What tests/screens.py asks the window to show, so each state can be photographed without a click.
/// MEDIA_MANAGER_SCREEN names a screen. MEDIA_MANAGER_STATE holds words such as "select:2",
/// "search:dune", "open:1", "size:940x480", "look:dark" and "click:300,200"; each screen reads the ones
/// it knows. "servermac:books" shows Server Details as on the server's own Mac, set up for those kinds, and
/// "kinds:movies,books" its Kinds of Media sheet with those ticked. "kind:shows" shows TV Shows in Settings → Downloads'
/// Download Quality. tests/setup-screens.py's: "setup:install" opens the Setup window on that page (chooser, questions,
/// commands or install), "going:0" has the run's job gone, "brew:missing" a Mac without Homebrew, "details:1" Show
/// Details open, "setupheight:880" the window that tall and "pick:vpn:/path" the VPN row's Choose… given that file; the
/// events come from MEDIA_MANAGER_SETUP_STATE (Setup).
enum Preview {
    private static let environment = ProcessInfo.processInfo.environment
    private static let words = (environment["MEDIA_MANAGER_STATE"] ?? "").split(separator: " ")

    static let screen = environment["MEDIA_MANAGER_SCREEN"].flatMap(ContentView.Section.init(rawValue:))
    static var isOn: Bool { environment["MEDIA_MANAGER_SCREEN"] != nil || !words.isEmpty }

    /// The pointer over this much of the player's timeline, as the window gets it, once the title plays. The player's
    /// controls come only with the pointer over it, which a locked screen doesn't give, so they are told it came.
    private static func hover(at fraction: Double) async {
        while Player.shared.time == nil { try? await Task.sleep(for: .milliseconds(200)) }
        guard let window = NSApp.windows.first(where: { $0.identifier?.rawValue.hasPrefix("player") == true }),
              let content = window.contentView else { return print("hover: no player") }
        func all(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(all) }
        func moved(to place: NSPoint) -> NSEvent? {
            NSEvent.mouseEvent(with: .mouseMoved, location: place, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                               windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 0, pressure: 0)
        }
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
        all(content).forEach { $0.updateTrackingAreas() }
        let low = NSPoint(x: content.bounds.midX, y: 60)
        for responder in all(content) + all(content).flatMap(\.trackingAreas).compactMap({ $0.owner as? NSResponder }) {
            NSEvent.enterExitEvent(with: .mouseEntered, location: low, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                   windowNumber: window.windowNumber, context: nil, eventNumber: 0, trackingNumber: 0, userData: nil)
                .map(responder.mouseEntered)
            moved(to: low).map(responder.mouseMoved)
        }
        var timeline: NSView?
        for _ in 0..<50 where timeline == nil {
            try? await Task.sleep(for: .milliseconds(100))
            timeline = all(content).first(where: { $0 is AVPlayerView }).flatMap(ScrubCanvas.timeline)
        }
        guard let timeline, let canvas = all(content).lazy.compactMap({ $0 as? ScrubCanvas }).first else { return print("hover: no timeline") }
        let bar = timeline.convert(timeline.bounds, to: nil).insetBy(dx: ScrubCanvas.inset, dy: 0)
        moved(to: NSPoint(x: bar.minX + fraction * bar.width, y: bar.midY)).map { NSApp.postEvent($0, atStart: false) }
        for _ in 0..<100 where !canvas.scrub.shows { try? await Task.sleep(for: .milliseconds(100)) }
        let scrub = canvas.scrub
        print("hover", scrub.shows ? "shown" : "hidden", "time", Int(scrub.time.rounded()), "length", Int(Player.shared.length.rounded()),
              "picture", scrub.picture.map { "\($0.width)x\($0.height)" } ?? "none")
        fflush(stdout)
    }

    /// Presses the player window's control of that name, as a click does: the toolbar item with that label, or with
    /// "picture:" a button among Apple's controls over the picture, which "hover:" brings up, by its accessibility label
    /// ("_" for a space). It prints the number of the window the menu it opens is drawn in, for `screencapture -l`, or
    /// what there is. The open menu holds the main thread; a timer in the common modes still fires.
    private static func press(_ name: String) async {
        while Player.shared.time == nil { try? await Task.sleep(for: .milliseconds(200)) }
        try? await Task.sleep(for: .seconds(1))
        guard let window = NSApp.windows.first(where: { $0.identifier?.rawValue.hasPrefix("player") == true }),
              let content = window.contentView else { return print("press: no player") }
        func all(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(all) }
        var control: NSView?
        if name.hasPrefix("picture:") {
            let wanted = String(name.dropFirst(8)).replacing("_", with: " ")
            guard let player = all(content).first(where: { $0 is AVPlayerView }) else { return print("press: no picture") }
            // Off the timeline, so its picture goes and the controls "hover:" brought stay.
            NSEvent.mouseEvent(with: .mouseMoved, location: NSPoint(x: content.bounds.midX, y: content.bounds.midY), modifierFlags: [],
                               timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                               eventNumber: 0, clickCount: 0, pressure: 0).map { NSApp.postEvent($0, atStart: false) }
            try? await Task.sleep(for: .milliseconds(500))
            control = all(player).first { $0.accessibilityLabel() == wanted }
            if control == nil {
                print("press: no \(wanted) among", all(player).compactMap { $0.accessibilityLabel() }.filter { !$0.isEmpty })
            }
        } else {
            control = window.toolbar?.items.first { $0.label == name }?.view
            if control == nil { print("press: no \(name) among", window.toolbar?.items.map(\.label) ?? []) }
        }
        fflush(stdout)
        guard let control else { return }
        // "keys:down,down,down,right" then moves through the open menu as those keys do, into a submenu with "right";
        // "return" picks the item reached.
        let arrows: [String: (code: UInt16, key: Int)] = ["down": (125, NSDownArrowFunctionKey), "up": (126, NSUpArrowFunctionKey),
                                                          "right": (124, NSRightArrowFunctionKey), "left": (123, NSLeftArrowFunctionKey),
                                                          "return": (36, 13)]
        let keys = (word("keys") ?? "").split(separator: ",").compactMap { arrows[String($0)] }
        let number = window.windowNumber
        for (step, arrow) in keys.enumerated() {
            RunLoop.main.add(Timer(timeInterval: 1 + 0.4 * Double(step), repeats: false) { _ in
                let key = String(UnicodeScalar(arrow.key)!)
                MainActor.assumeIsolated {
                    NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: arrow.code == 36 ? [] : [.numericPad, .function],
                                     timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: number, context: nil,
                                     characters: key, charactersIgnoringModifiers: key, isARepeat: false, keyCode: arrow.code)
                        .map { NSApp.postEvent($0, atStart: false) }
                }
            }, forMode: .common)
        }
        RunLoop.main.add(Timer(timeInterval: 1.5 + 0.4 * Double(keys.count), repeats: false) { _ in
            print("menu-window", windowNumber { ($0[kCGWindowOwnerPID as String] as? Int32) == getpid()
                && ($0[kCGWindowLayer as String] as? Int) == Int(CGWindowLevelForKey(.popUpMenuWindow)) })
            fflush(stdout)
        }, forMode: .common)
        if let button = control as? NSControl {
            button.performClick(nil)
            return
        }
        // A SwiftUI control: the letting go waits in the queue, as `clickTab`'s.
        let place = control.convert(NSPoint(x: control.bounds.midX, y: control.bounds.midY), to: nil)
        func event(_ type: NSEvent.EventType) -> NSEvent? {
            NSEvent.mouseEvent(with: type, location: place, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                               windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)
        }
        guard let down = event(.leftMouseDown), let up = event(.leftMouseUp) else { return }
        NSApp.postEvent(up, atStart: false)
        window.sendEvent(down)
    }

    static func word(_ name: String) -> String? {
        words.first { $0.hasPrefix(name + ":") }.map { String($0.dropFirst(name.count + 1)) }
    }

    static func number(_ name: String) -> Int? { word(name).flatMap(Int.init) }

    /// Sizes the window and prints its number, which `screencapture -l` takes.
    static func windowAppeared() {
        guard environment["MEDIA_MANAGER_SCREEN"] != nil || !words.isEmpty,
              let window = NSApp.windows.first(where: { $0.isVisible && $0.canBecomeMain }) else { return }
        if let size = word("size")?.split(separator: "x").compactMap({ Double($0) }), size.count == 2 {
            window.setContentSize(NSSize(width: size[0], height: size[1]))
        }
        if let look = word("look") { NSApp.appearance = NSAppearance(named: look == "dark" ? .darkAqua : .aqua) }
        print(window.windowNumber)
        fflush(stdout)
        if word("motion") != nil { timeMainThread() }
        // "menu:1" prints the menu bar item's menu, as the system holds it, four seconds in, and where the item is on
        // screen, as `screencapture -R` takes it (tests/setup-screens.py). "menu:open" then opens it.
        if word("menu") != nil {
            DispatchQueue.main.asyncAfter(deadline: .now() + 4) {
                if let frame = statusItem?.button?.window?.frame, let screen = NSScreen.screens.first {
                    let top = max(0, Int(screen.frame.maxY - frame.maxY))
                    print("status-frame", "\(Int(frame.minX)),\(top),\(Int(frame.width)),\(Int(frame.height))")
                }
                printMenu()
                if word("menu") == "open" { openMenu() }
            }
        }
        // "click:300,200" clicks there, measured from the window's top left corner, three seconds in.
        // Several clicks, a second apart: "click:300,200;500,200". It reaches buttons only: a tap gesture
        // ignores an event that did not come from the mouse. "click:scroll" scrolls the screen down and back up, as a
        // trackpad does, in under a second, and "click:go:Books" picks that screen from the View menu, as its ⌘-number
        // does. "click:key:5" presses ⌘5 through the menus, as the keyboard does. "click:tab:Books" clicks that tab in the
        // toolbar. "click:type:dune" (ContentView) opens the search, puts that in it and presses Return.
        for (index, click) in (word("click") ?? "").split(separator: ";").enumerated() {
            let point = click.split(separator: ",").compactMap { Double($0) }
            guard point.count == 2 || click == "scroll" || ["go:", "tab:", "key:"].contains(where: click.hasPrefix) else { continue }
            DispatchQueue.main.asyncAfter(deadline: .now() + 3 + Double(index)) {
                if word("motion") != nil { print("click \(index) \(CFAbsoluteTimeGetCurrent())") }
                if click == "scroll" { return scroll(window) }
                if click.hasPrefix("tab:") { return clickTab(String(click.dropFirst(4)), in: window) }
                if click.hasPrefix("key:") {
                    let key = String(click.dropFirst(4))
                    if let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
                                                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                                    context: nil, characters: key, charactersIgnoringModifiers: key, isARepeat: false, keyCode: 0) {
                        _ = NSApp.mainMenu?.performKeyEquivalent(with: event)
                    }
                    return
                }
                if click.hasPrefix("go:") {
                    let menu = NSApp.mainMenu?.items.compactMap(\.submenu).first { $0.items.contains { $0.title == click.dropFirst(3) } }
                    if let menu, let item = menu.items.firstIndex(where: { $0.title == click.dropFirst(3) }) { menu.performActionForItem(at: item) }
                    return
                }
                // With "setup:…", the click goes to the Setup window, which opens after this one (tests/vm.py prism).
                // Its buttons follow the pointer until it lets go, as the tabs do, so the window is made key and the
                // letting go waits in the queue before the press is sent.
                if word("setup") != nil,
                   let setup = NSApp.windows.first(where: { $0.identifier?.rawValue.hasPrefix("setup") == true }) {
                    setup.makeKeyAndOrderFront(nil)
                    let place = NSPoint(x: point[0], y: setup.frame.height - point[1]), number = setup.windowNumber
                    func event(_ type: NSEvent.EventType) -> NSEvent? {
                        NSEvent.mouseEvent(with: type, location: place, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                           windowNumber: number, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)
                    }
                    guard let down = event(.leftMouseDown), let up = event(.leftMouseUp) else { return }
                    NSApp.postEvent(up, atStart: false)
                    return setup.sendEvent(down)
                }
                let place = NSPoint(x: point[0], y: window.frame.height - point[1])
                for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                    if let event = NSEvent.mouseEvent(with: type, location: place, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                      windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) {
                        window.sendEvent(event)
                    }
                }
            }
        }
    }

    /// Clicks the middle of that tab, as the pointer would. The system's tabs follow the pointer until it lets go, so the
    /// letting go waits in the queue before the press is sent.
    private static func clickTab(_ name: String, in window: NSWindow) {
        func all(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(all) }
        func labels(_ tabs: NSSegmentedControl) -> [String] { (0..<tabs.segmentCount).map { tabs.label(forSegment: $0) ?? "" } }
        guard let frame = window.contentView?.superview,
              let tabs = all(frame).lazy.compactMap({ $0 as? NSSegmentedControl }).first(where: { labels($0).contains(name) }),
              let index = labels(tabs).firstIndex(of: name)
        else {
            print("tab: no \(name)")
            fflush(stdout)
            return
        }
        // Each tab is its label's width and an equal margin, where the control doesn't give its width.
        let font = tabs.font ?? .systemFont(ofSize: NSFont.systemFontSize)
        let given = (0..<tabs.segmentCount).map { tabs.width(forSegment: $0) }
        let text = labels(tabs).map { ($0 as NSString).size(withAttributes: [.font: font]).width }
        let open = zip(given, text).filter { $0.0 == 0 }
        let margin = (tabs.bounds.width - given.reduce(0, +) - open.map(\.1).reduce(0, +)) / CGFloat(max(1, open.count))
        let widths = zip(given, text).map { $0 > 0 ? $0 : $1 + margin }
        let x = widths[..<index].reduce(0, +) + widths[index] / 2
        let place = tabs.convert(NSPoint(x: x, y: tabs.bounds.midY), to: nil)
        print("tab \(name) at \(Int(place.x)),\(Int(window.frame.height - place.y))")
        fflush(stdout)
        func event(_ type: NSEvent.EventType) -> NSEvent? {
            NSEvent.mouseEvent(with: type, location: place, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                               windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)
        }
        guard let down = event(.leftMouseDown), let up = event(.leftMouseUp) else { return }
        NSApp.postEvent(up, atStart: false)
        window.sendEvent(down)
    }

    /// Scrolls the window's tallest list 1,200 points down and back up, 25 points every 120th of a second,
    /// with the same events a trackpad sends.
    private static func scroll(_ window: NSWindow) {
        func lists(in view: NSView) -> [NSScrollView] { [view as? NSScrollView].compactMap { $0 } + view.subviews.flatMap(lists) }
        guard let list = window.contentView.map(lists)?.max(by: { ($0.documentView?.frame.height ?? 0) < ($1.documentView?.frame.height ?? 0) })
        else { return }
        var step = 0
        RunLoop.main.add(Timer(timeInterval: 1.0 / 120, repeats: true) { timer in
            step += 1
            if let wheel = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: step <= 48 ? -25 : 25, wheel2: 0, wheel3: 0),
               let event = NSEvent(cgEvent: wheel) { list.scrollWheel(with: event) }
            if step == 96 { timer.invalidate() }
        }, forMode: .common)
    }

    private static var statusItem: NSStatusItem? {
        let window = NSApp.windows.first { $0.className.contains("StatusBar") }
        return window?.responds(to: Selector(("statusItem"))) == true ? window?.value(forKey: "statusItem") as? NSStatusItem : nil
    }

    /// For tests/onboarding-flows.py: opens the menu bar item's menu as a click does, and prints the number of the
    /// window it is drawn in, for `screencapture -l`. The open menu holds the main thread; a timer in the common modes
    /// still fires.
    private static func openMenu() {
        RunLoop.main.add(Timer(timeInterval: 1.5, repeats: false) { _ in
            print("menu-window", windowNumber { ($0[kCGWindowOwnerPID as String] as? Int32) == getpid()
                && ($0[kCGWindowLayer as String] as? Int) == Int(CGWindowLevelForKey(.popUpMenuWindow)) })
            fflush(stdout)
        }, forMode: .common)
        statusItem?.button?.performClick(nil)
    }

    /// The first window on screen that passes, by its number, or 0.
    static func windowNumber(_ passes: ([String: Any]) -> Bool) -> Int {
        let windows = CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID) as? [[String: Any]] ?? []
        return windows.first(where: passes)?[kCGWindowNumber as String] as? Int ?? 0
    }

    /// For tests/verify.py: every item of the menu bar item's menu, with what the system will draw for it.
    private static func printMenu() {
        let item = statusItem
        func read(_ menu: NSMenu?) -> [[String: Any]] {
            guard let menu else { return [] }
            menu.delegate?.menuNeedsUpdate?(menu)
            return menu.items.map { item in
                if item.isSeparatorItem { return ["separator": true, "hidden": item.isHidden] }
                var facts: [String: Any] = ["title": item.title, "enabled": item.isEnabled]
                if let subtitle = item.subtitle { facts["subtitle"] = subtitle }
                if item.isSectionHeader { facts["header"] = true }
                if item.image != nil { facts["image"] = true }
                if item.state == .on { facts["checked"] = true }
                if !item.keyEquivalent.isEmpty { facts["key"] = item.keyEquivalent }
                if item.view != nil { facts["customView"] = true }
                if item.hasSubmenu { facts["submenu"] = read(item.submenu) }
                return facts
            }
        }
        print("menu " + String(decoding: (try? JSONSerialization.data(withJSONObject: read(item?.menu), options: .sortedKeys)) ?? Data(), as: UTF8.self))
        fflush(stdout)
    }

    /// "motion:1", for tests/motion.py: prints how long the main thread worked in each of its turns, so the
    /// cost of a click can be read while the page it opens slides in. A turn longer than a frame drops one.
    private static func timeMainThread() {
        setlinebuf(stdout)
        var began = CFAbsoluteTimeGetCurrent()
        // First of all after a wait, and last of all before the next, so the drawing is inside.
        let wake = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.afterWaiting.rawValue, true, .min) { _, _ in
            began = CFAbsoluteTimeGetCurrent()
        }
        let sleep = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.beforeWaiting.rawValue, true, .max) { _, _ in
            let now = CFAbsoluteTimeGetCurrent()
            if now - began > 0.001 { print("turn \(began) \(now - began)") }
            began = now
        }
        CFRunLoopAddObserver(CFRunLoopGetMain(), wake, .commonModes)
        CFRunLoopAddObserver(CFRunLoopGetMain(), sleep, .commonModes)
    }

    /// For tests/verify.py, with the word "life:1": says what the app is after it opens, after its window
    /// closes and after the menu bar item opens the window again. With "login:1" it starts as it does at login.
    /// "play:movie:19" (or "play:episode:<id>", "play:book:<id>") opens the player on that title, as its
    /// Play button does, without a click; "subtitles:" and "quality:" with it use those menus. "read:<book id>"
    /// opens the reader on that book, as its Read button does; "listen:1" with it presses Listen Along. "window:server",
    /// "window:settings" and "window:about" open Server Details, Settings or About Prism. Each prints its window's
    /// number on the next line.
    /// "notice:movie:<TMDB number>", "notice:show:<TVDB number>", "notice:book:<Audiobookshelf ID>", "notice:download" (the
    /// first in trouble) or "notice:server" follows a notification about that as a click on it does, four seconds in, or
    /// "after:N" seconds.
    struct Lifecycle: ViewModifier {
        @Environment(Store.self) private var store
        @Environment(\.openWindow) private var openWindow
        @Environment(\.openSettings) private var openSettings

        func body(content: Content) -> some View {
            content.task {
                if let name = Preview.word("window") {
                    try? await Task.sleep(for: .seconds(2))
                    switch name {
                    case "settings": openSettings()
                    case "about": AboutPanel.show()
                    default: openWindow(id: "server")
                    }
                    try? await Task.sleep(for: .seconds(2))
                    let main = NSApp.windows.first { $0.identifier?.rawValue == "main" || $0.title == "Prism" }
                    if let window = NSApp.windows.first(where: { $0.isVisible && $0 !== main && $0.canBecomeKey
                                                                  && !$0.className.contains("StatusBar") }) {
                        if let size = Preview.word("windowsize")?.split(separator: "x").compactMap({ Double($0) }), size.count == 2 {
                            window.setContentSize(NSSize(width: size[0], height: size[1]))
                        }
                        print(window.windowNumber)
                        fflush(stdout)
                    }
                }
                // "download:movie:19" (or "download:episode:<id>") downloads it, as its Download button does
                // with what best suits this Mac; "download:movie:19:1080" at that height; several, with commas
                // between, one after another. "download:book:<Audiobookshelf ID>" downloads a book's audiobook, and
                // its ebook.
                if let words = Preview.word("download") {
                    let library: Library? = try? await Helper.call("library", timeout: 40)
                    let books: BookLibrary? = words.contains("book:") ? try? await Helper.call("bookLibrary", timeout: 40) : nil
                    for word in words.split(separator: ",") {
                        let wanted = word.split(separator: ":").map(String.init)
                        guard wanted.count >= 2, let kind = Playable.Kind(rawValue: wanted[0]) else { continue }
                        let movie = library?.movies?.first { kind == .movie && String($0.tmdbId) == wanted[1] }
                        let book = books?.books.first { kind == .book && $0.audiobook?.item == wanted[1] }
                        let height = wanted.count > 2 ? Int(wanted[2]) ?? 0 : DownloadChoice.best(of: movie?.choices ?? [])?.height ?? 0
                        Downloaded.shared.download(Playable(kind: kind, id: wanted[1], picture: movie?.picture ?? book?.picture),
                                                   title: movie?.title ?? book?.title ?? wanted[1],
                                                   subtitle: movie.map { String($0.year) } ?? book?.author ?? "", height: height)
                        if let book, let ebook = book.ebook { Task { await Reader.shared.keep(ebook.item, audio: book.audiobook?.item, title: book.title) } }
                    }
                }
                if let play = Preview.word("play")?.split(separator: ":", maxSplits: 1), play.count == 2,
                   let kind = Playable.Kind(rawValue: String(play[0])) {
                    openWindow(id: "player")
                    // Its number on the next line, for tests/screens.py, once the window is there.
                    try? await Task.sleep(for: .seconds(1))
                    if let window = NSApp.windows.first(where: { $0.identifier?.rawValue.hasPrefix("player") == true }) {
                        print(window.windowNumber)
                        fflush(stdout)
                    }
                    // "muted:1" plays it without sound, for a test on one of the person's own titles.
                    Player.shared.player.isMuted = Preview.word("muted") != nil
                    await Player.shared.play(Playable(kind: kind, id: String(play[1])))
                    // "captions:5,20" prints, that many seconds after it started, what is on the picture (Player.captions).
                    if let times = Preview.word("captions") {
                        Task {
                            let started = Date.now
                            for seconds in times.split(separator: ",").compactMap({ Double($0) }) {
                                try? await Task.sleep(for: .seconds(max(seconds - Date.now.timeIntervalSince(started), 0)))
                                print("captions", Int(seconds), await Player.shared.captions())
                                fflush(stdout)
                            }
                        }
                    }
                    // "subtitles:1" also turns on its first subtitles, as the Subtitles menu does; "subtitles:3,0" the
                    // third, then six seconds later none. "quality:low" then picks that quality, as the Quality menu does.
                    for (step, word) in (Preview.word("subtitles") ?? "").split(separator: ",").enumerated() {
                        if step > 0 { try? await Task.sleep(for: .seconds(6)) }
                        let all = Player.shared.playback?.subtitles ?? [], number = Int(word) ?? 0
                        await Player.shared.pick(all.indices.contains(number - 1) ? all[number - 1] : nil)
                    }
                    // "audio:2" streams the second audio instead, as the Audio menu does.
                    if let number = Preview.word("audio").flatMap(Int.init), let all = Player.shared.playback?.audio, all.indices.contains(number - 1) {
                        await Player.shared.choose(all[number - 1])
                    }
                    if let name = Preview.word("quality"), let quality = Player.Quality.allCases.first(where: { "\($0)" == name }) {
                        await Player.shared.choose(quality)
                    }
                    // "tracks:6" prints, that many seconds in, the language of the audio streaming and of the subtitles on.
                    if let seconds = Preview.word("tracks").flatMap(Double.init) {
                        try? await Task.sleep(for: .seconds(seconds))
                        let playback = Player.shared.playback
                        print("tracks", playback?.audio.first { $0.index == playback?.audioIndex }?.language ?? "none",
                              Player.shared.subtitles?.language ?? "off")
                        fflush(stdout)
                    }
                    // "seek:570" jumps there once the stream is ready, as dragging the bar would.
                    if let seconds = Preview.word("seek").flatMap(Double.init) {
                        while Player.shared.time == nil { try? await Task.sleep(for: .milliseconds(200)) }
                        Player.shared.seek(to: seconds)
                    }
                    // "hover:<fraction>" brings up the player's controls, moves the pointer over that much of its timeline,
                    // and prints the picture shown there.
                    if let fraction = Preview.word("hover").flatMap(Double.init) {
                        await hover(at: fraction)
                    }
                    // "pause:3" pauses that many seconds in, as the Pause button does, and a second later prints "paused"
                    // and whether the player has heard it.
                    if let seconds = Preview.word("pause").flatMap(Double.init) {
                        try? await Task.sleep(for: .seconds(seconds))
                        Player.shared.togglePlay()
                        try? await Task.sleep(for: .seconds(1))
                        print("paused", Player.shared.isPaused)
                        fflush(stdout)
                    }
                    // "press:Subtitles" then presses the player window's control of that name, as a click does;
                    // "hover:0.5 press:picture:show_legible_media_selection_menu" Apple's Subtitles button over the picture,
                    // and "keys:down,down,down,right" its Language list.
                    if let name = Preview.word("press") { await press(name) }
                    // "nowplaying:1" prints what Control Center is told, eight seconds in.
                    if Preview.word("nowplaying") != nil {
                        try? await Task.sleep(for: .seconds(8))
                        let info = MPNowPlayingInfoCenter.default().nowPlayingInfo ?? [:]
                        print(info.keys.sorted().map { key in
                            "\(key)=\(info[key] is MPMediaItemArtwork ? "artwork" : String(describing: info[key]!))"
                        }.joined(separator: " | "), MPNowPlayingInfoCenter.default().playbackState.rawValue)
                        fflush(stdout)
                    }
                    // "stop:5" stops it that many seconds later, as closing the player does, and prints "stopped".
                    if let seconds = Preview.word("stop").flatMap(Double.init) {
                        try? await Task.sleep(for: .seconds(seconds))
                        await Player.shared.stop()
                        print("stopped")
                        fflush(stdout)
                    }
                }
                // "forget:movie:19" removes that download, as Remove Download does, and prints "forgot".
                if let id = Preview.word("forget"), let title = Downloaded.shared.titles.first(where: { $0.id == id }) {
                    Downloaded.shared.remove(title)
                    print("forgot")
                    fflush(stdout)
                }
                if let id = Preview.word("read") {
                    let library: BookLibrary? = try? await Helper.call("bookLibrary", timeout: 60)
                    if let book = library?.books.first(where: { $0.id == id }), let ebook = book.ebook {
                        openWindow(id: "reader")
                        try? await Task.sleep(for: .seconds(1))
                        if let window = NSApp.windows.first(where: { $0.identifier?.rawValue.hasPrefix("reader") == true }) {
                            print(window.windowNumber)
                            fflush(stdout)
                        }
                        // "theme:sepia" and "typeface:Charter" with it, as the Appearance panel does; else as the stand-in's
                        // saved preferences have them (a test run keeps none of its own).
                        if let theme = Preview.word("theme").flatMap({ Reader.Theme(rawValue: String($0.prefix { $0 != "," })) }) {
                            Reader.shared.choose(theme)
                        }
                        if let typeface = Reader.typefaces.first(where: { $0.name == Preview.word("typeface") }) { Reader.shared.choose(typeface) }
                        await Reader.shared.open(Reader.Book(ebook: ebook.item, audio: book.audiobook?.item, title: book.title))
                        try? await Task.sleep(for: .seconds(1))
                        await Reader.shared.turnForPreview()
                        if Preview.word("listen") != nil { Reader.shared.listen() }
                        // "theme:night,automatic" then switches to the next theme every four seconds.
                        for word in (Preview.word("theme") ?? "").split(separator: ",").dropFirst() {
                            try? await Task.sleep(for: .seconds(4))
                            if let theme = Reader.Theme(rawValue: String(word)) { Reader.shared.choose(theme) }
                        }
                    }
                }
                await followNotice()
                guard Preview.word("life") != nil else { return }
                await report("opened")
                for window in NSApp.windows where window.canBecomeMain { window.performClose(nil) }
                await report("closed")
                // "life:launch" opens the app again, as Spotlight or Finder would, instead of using the menu bar item.
                if Preview.word("life") == "launch" { NSWorkspace.shared.open(Bundle.main.bundleURL) } else { openWindow(id: "main") }
                await report("reopened")
            }
        }

        /// By what the notification itself would hold.
        private func followNotice() async {
            guard let words = Preview.word("notice")?.split(separator: ":", maxSplits: 1).map(String.init), let kind = words.first else { return }
            try? await Task.sleep(for: .seconds(Preview.number("after") ?? 4))
            let id = words.last ?? ""
            let link: NoticeLink? = switch kind {
            case "movie": NoticeLink(.movie(Int(id) ?? 0), title: "")
            case "show": LibraryStore.shared.library?.shows?.first { String($0.tvdbId) == id }?.picture.map(NoticeLink.show)
            case "book": .audiobook(id)
            case "download": (store.list?.downloads.first { $0.group == .problem }?.hash).map(NoticeLink.download)
            default: .server
            }
            if let link, let kept = NoticeLink(link.info) { await store.follow(kept) }
        }

        private func report(_ step: String) async {
            try? await Task.sleep(for: .seconds(3))
            let facts: [String: Any] = [
                "step": step,
                "windows": NSApp.windows.count { $0.canBecomeMain && $0.isVisible },
                "inDock": NSApp.activationPolicy() == .regular,
                "menuBarItem": NSApp.windows.contains { $0.className.contains("StatusBar") },
                "label": MenuBarLabel.text(list: store.list, failure: store.outage),
                "copies": NSWorkspace.shared.runningApplications.count { $0.bundleURL == Bundle.main.bundleURL },
                "read": store.updated != nil]
            print(String(decoding: (try? JSONSerialization.data(withJSONObject: facts, options: .sortedKeys)) ?? Data(), as: UTF8.self))
            fflush(stdout)
        }
    }
}
