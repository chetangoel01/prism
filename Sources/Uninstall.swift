import AppKit
import ServiceManagement
import SwiftUI

/// Uninstall Prism…, in General settings: what uninstall.sh says goes and what stays, the media as a choice of its own,
/// off unless it's turned on, then the uninstall. The step that needs root runs here, as setup's does (Setup.runAsRoot),
/// so macOS's password dialog names Prism, and a password not given leaves everything as it was. uninstall.sh does the
/// rest from a copy of its own; once only Prism's own files are left, Prism quits, and uninstall.sh removes them and
/// Prism. Against the tests' stand-in, a made-up list shows and nothing ever runs: screens run on a real server.
@Observable final class Uninstall {
    struct Plan {
        var parts: [String] = []
        var stays: [String] = []
        /// The media folder setup made, with movies, shows, books or downloads in it, and their size.
        var media: String?
        var mediaSize = ""
        var needsRoot = false
    }

    private(set) var plan: Plan?
    private(set) var steps: [String] = []
    private(set) var left: [String] = []
    private(set) var problem: String?
    private(set) var isRunning = false
    var deletesMedia = false

    static let isStandIn = ProcessInfo.processInfo.environment["MEDIA_MANAGER_SSH"] != nil
    /// tests/vm.py's Mac, a virtual one, the only place uninstall:yes presses Uninstall for real.
    static let isTestMac: Bool = {
        var size = 0
        guard sysctlbyname("hw.model", nil, &size, nil, 0) == 0, size > 0 else { return false }
        var model = [CChar](repeating: 0, count: size)
        guard sysctlbyname("hw.model", &model, &size, nil, 0) == 0 else { return false }
        return String(decoding: model.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
            .hasPrefix("VirtualMac")
    }()

    private static let bundled = Bundle.main.resourceURL?.appending(path: "setup")
    /// uninstall.sh and its root step, copied out of the bundle, which goes before uninstall.sh ends, and the file it
    /// writes each step to.
    private let folder = URL.temporaryDirectory.appending(path: "prism-uninstall-\(getpid())")
    private var progress: URL { folder.appending(path: "progress") }
    /// uninstall.sh, once it's started.
    private var process: Process?

    private static let terminal = "curl -fsSL https://raw.githubusercontent.com/chetangoel01/prism/main/uninstall.sh | sh"

    /// What uninstall.sh --list says, from this app's own copy.
    func load() async {
        if Self.isStandIn {
            plan = Self.madeUp
            return
        }
        let files = FileManager.default
        guard let bundled = Self.bundled, files.fileExists(atPath: bundled.appending(path: "uninstall.sh").path) else {
            problem = "This copy of Prism can’t uninstall itself. In Terminal, this line does:\n\(Self.terminal)"
            return
        }
        do {
            try? files.removeItem(at: folder)
            try files.createDirectory(at: folder.appending(path: "server"), withIntermediateDirectories: true)
            for file in ["uninstall.sh", "server/uninstall-root.sh"] {
                try files.copyItem(at: bundled.appending(path: file), to: folder.appending(path: file))
            }
            let (output, status) = try await Helper.run("/bin/sh", [folder.appending(path: "uninstall.sh").path, "--list"],
                                                        input: Data(), timeout: 300)
            guard status == 0 else { throw Helper.Failure.unreadable }
            plan = Self.read(String(decoding: output, as: UTF8.self))
        } catch {
            problem = "Prism couldn’t find out what it would remove. In Terminal, this line uninstalls it:\n\(Self.terminal)"
        }
    }

    static func read(_ listed: String) -> Plan {
        var plan = Plan()
        for line in listed.split(separator: "\n") {
            let word = line.prefix { $0 != " " }, rest = String(line.dropFirst(word.count + 1))
            switch word {
            case "part": plan.parts.append(rest)
            case "stays": plan.stays.append(rest)
            case "media": plan.media = rest
            case "media-size": plan.mediaSize = rest
            case "root": plan.needsRoot = true
            default: break
            }
        }
        return plan
    }

    /// The uninstall: the root step, where it's needed, then uninstall.sh, which Prism leaves to finish.
    func start() async {
        guard let plan, !isRunning else { return }
        (isRunning, problem, steps, left) = (true, nil, [], [])
        if Self.isStandIn {
            steps = Array(Self.madeUpSteps.prefix(4))
            return
        }
        let files = FileManager.default
        try? files.removeItem(at: progress)
        files.createFile(atPath: progress.path, contents: nil)
        let following = Task { await follow() }
        if plan.needsRoot {
            switch await runAsRoot() {
            case 0, 3: break     // 3: it left something, and said what.
            case -128: return stop("Nothing was removed: Prism needs your Mac’s password to uninstall.", following)
            case 86: return stop("Prism’s uninstall files don’t match this copy of Prism, so nothing was removed. In "
                                 + "Terminal, this line uninstalls it:\n\(Self.terminal)", following)
            default: return stop("The uninstall stopped on something it didn’t expect, after what it lists. In "
                                 + "Terminal, this line goes on from there:\n\(Self.terminal)", following)
            }
        }
        // What only Prism can remove without macOS asking: its pairing in the Keychain, and its login item.
        Helper.keep(nil)
        try? await SMAppService.mainApp.unregister()
        let process = Process()
        self.process = process
        process.executableURL = URL(filePath: "/bin/sh")
        process.arguments = [folder.appending(path: "uninstall.sh").path, "--yes", deletesMedia ? "--media" : "--keep-media",
                             "--progress", progress.path, "--wait", String(getpid())]
            + (plan.needsRoot ? ["--after-root"] : [])
        // Nothing of Prism's, so it goes on once Prism has quit.
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            stop("macOS didn’t start the rest of the uninstall. In Terminal, this line finishes it:\n\(Self.terminal)",
                 following)
        }
    }

    /// What stopped it, and the list again, as it stands now, to try again.
    private func stop(_ problem: String, _ following: Task<Void, Never>?) {
        following?.cancel()
        self.problem = problem
        isRunning = false
        plan = nil
        Task { await load() }
    }

    /// Each step as uninstall-root.sh and uninstall.sh write it; Prism quits when only its own files are left. Should
    /// uninstall.sh end before that, it stopped, and the sheet says so, with what it left, and lets it go.
    private func follow() async {
        var read = 0
        while !Task.isCancelled {
            // Whether it had ended before this read, so the read has all it wrote.
            let ended = process.map { !$0.isRunning } ?? false
            let lines = ((try? String(contentsOf: progress, encoding: .utf8)) ?? "").split(separator: "\n")
            for line in lines.dropFirst(read) {
                if line.hasPrefix("step ") { steps.append(String(line.dropFirst(5))) }
                if line.hasPrefix("left ") { left.append(String(line.dropFirst(5))) }
                if line == "quit" {
                    steps.append("Removing Prism.")
                    try? await Task.sleep(for: .seconds(left.isEmpty ? 1 : 4))
                    NSApp.terminate(nil)
                    return
                }
                if line == "end" { return stopped() }
            }
            read = lines.count
            if ended { return stopped() }
            try? await Task.sleep(for: .milliseconds(300))
        }
    }

    /// uninstall.sh ended before only Prism's own files were left: what it left, and the list as it stands now.
    private func stopped() {
        let said = left.map { "• \($0)\n" }.joined()
        process = nil
        stop("The uninstall stopped before it finished.\n\(said)In Terminal, this line goes on from there:\n\(Self.terminal)",
             nil)
    }

    /// As Setup.runAsRoot: root copies uninstall-root.sh into a folder only it can change and runs it only once it
    /// matches the hash this app was built with (exit 86 when it doesn't).
    private func runAsRoot() async -> Int {
        let sum = Bundle.main.object(forInfoDictionaryKey: "UninstallRootSHA256") as? String ?? ""
        guard sum.wholeMatch(of: /[0-9a-f]{64}  uninstall-root\.sh/) != nil, let bundled = Self.bundled else { return 86 }
        let arguments = [NSUserName(), NSHomeDirectory(), progress.path, Bundle.main.bundlePath].map(Setup.quoted)
        let command = """
            folder=$(mktemp -d /tmp/prism-uninstall.XXXXXX) || exit 1
            cp \(Setup.quoted(bundled.appending(path: "server/uninstall-root.sh").path)) "$folder" &&
              cd "$folder" && printf '%s\\n' \(Setup.quoted(sum)) | shasum -a 256 -c - >/dev/null 2>&1 || { cd /; rm -rf "$folder"; exit 86; }
            sh "$folder/uninstall-root.sh" remove \(arguments.joined(separator: " ")) > "$folder/log" 2>&1
            status=$?
            if [ $status = 0 ]; then cat "$folder/log"; else cat "$folder/log" >&2; fi
            cd / && rm -rf "$folder"
            exit $status
            """
        func literal(_ text: String) -> String {
            "\"" + text.replacing("\\", with: "\\\\").replacing("\"", with: "\\\"") + "\""
        }
        let script = "do shell script \(literal(command)) with administrator privileges with prompt "
            + "\(literal("Prism needs your Mac’s password to uninstall.")) without altering line endings"
        // Off the main thread: the dialog is the system's, and removing Homebrew's packages takes minutes.
        return await Task.detached { () -> Int in
            var error: NSDictionary?
            if NSAppleScript(source: script)?.executeAndReturnError(&error) != nil { return 0 }
            return error?[NSAppleScript.errorNumber] as? Int ?? 2
        }.value
    }

    // MARK: Made up, for screens

    private static let madeUp = Plan(
        parts: ["Prism, with its settings, pictures and offline downloads (2.4 GB)",
                "The server’s services, and ~/media-server, with their apps, settings and logs (3.1 GB)",
                "The VPN tunnel for downloads", "Tailscale, which setup installed: this Mac leaves your tailnet",
                "Jellyfin.app", "12 Homebrew packages setup installed: ffmpeg, node@22, python@3.13 and 9 more",
                "Homebrew, which setup installed", "Apple’s command line tools, which setup installed",
                "This Mac’s sleep setting goes back to what it was before setup",
                "The server’s passwords and its signing keychain, in your Keychain"],
        stays: ["Anything that was on this Mac before setup"],
        media: NSHomeDirectory() + "/Media", mediaSize: "1.2 TB", needsRoot: true)
    private static let madeUpSteps = ["Stopping the server’s services.", "Removing the VPN tunnel.",
                                      "Signing this Mac out of Tailscale.", "Removing what setup installed with Homebrew."]
}

/// The sheet Uninstall Prism… opens: what goes, what stays, the media's own choice, and the steps as they go.
struct UninstallSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var uninstall = Uninstall()

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Uninstall Prism").font(.title2.bold())
            if uninstall.isRunning {
                running
            } else if let plan = uninstall.plan {
                asking(plan)
            } else if uninstall.problem == nil {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Finding what Prism and its setup put on this Mac…").foregroundStyle(.secondary)
                }
            }
            if let problem = uninstall.problem, !uninstall.isRunning {
                Text(problem).foregroundStyle(.red).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Spacer()
                if !uninstall.isRunning {
                    Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                }
                if uninstall.plan != nil || uninstall.isRunning {
                    Button(uninstall.deletesMedia ? "Uninstall and Delete Media" : "Uninstall", role: .destructive) {
                        Task { await uninstall.start() }
                    }
                    .disabled(uninstall.isRunning)
                }
            }
        }
        .padding(24)
        .frame(width: 480)
        .interactiveDismissDisabled(uninstall.isRunning)
        .task {
            await uninstall.load()
            // tests/vm.py: uninstall:yes keeps the media and uninstall:media deletes it, on its own virtual Mac only.
            if let word = Preview.word("uninstall"), Uninstall.isTestMac || Uninstall.isStandIn,
               ["yes", "media", "running"].contains(word) {
                uninstall.deletesMedia = word == "media"
                await uninstall.start()
            }
        }
    }

    private func asking(_ plan: Uninstall.Plan) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            list("This removes:", plan.parts)
            if let media = plan.media {
                Toggle(isOn: $uninstall.deletesMedia) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Also delete my media")
                        Text("The movies, shows, books and downloads in \((media as NSString).abbreviatingWithTildeInPath)\(plan.mediaSize.isEmpty ? "" : ", \(plan.mediaSize)"). This can’t be undone.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            list("These stay:", (plan.media != nil && !uninstall.deletesMedia ? ["Your media"] : []) + plan.stays)
            if plan.needsRoot {
                Text("Prism asks for your Mac’s password once, before anything is removed, and quits at the end.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func list(_ title: String, _ lines: [String]) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.headline)
            ForEach(lines, id: \.self) { line in
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text("•").foregroundStyle(.secondary)
                    Text(line).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private var running: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(uninstall.steps.enumerated()), id: \.offset) { index, step in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    if index == uninstall.steps.count - 1 {
                        ProgressView().controlSize(.mini)
                    } else {
                        Image(systemName: "checkmark").foregroundStyle(.secondary)
                    }
                    Text(step)
                }
            }
            if uninstall.steps.isEmpty {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.mini)
                    Text("Waiting for your Mac’s password.")
                }
            }
            ForEach(uninstall.left, id: \.self) { line in
                Label(line, systemImage: "exclamationmark.triangle").foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
