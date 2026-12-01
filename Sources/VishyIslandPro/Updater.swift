import AppKit
import CryptoKit
import Foundation

/// Where updates come from. Change these in one place.
///
/// The app reads a small JSON feed (written by make_release.sh):
///   {"version":"1.2","build":3,"url":".../VishyIslandPro.dmg",
///    "size":3500000,"sha256":"…","notes":"…"}
/// Primary: the `update.json` asset of the latest GitHub release.
/// Fallback (works before the first release is published): `update.json`
/// on the repo's main branch. A `updateFeedURL` user default overrides both
/// (used for testing with a file:// feed).
enum UpdateConfig {
    /// <owner>/<repo> on GitHub. Set the owner to Vish's GitHub username.
    static let githubRepo = "Vishp6/vishy-island-pro"
    static var primaryFeed: URL {
        URL(string: "https://github.com/\(githubRepo)/releases/latest/download/update.json")!
    }
    static var fallbackFeed: URL {
        URL(string: "https://raw.githubusercontent.com/\(githubRepo)/main/update.json")!
    }
    static var feeds: [URL] {
        if let override = UserDefaults.standard.string(forKey: "updateFeedURL"),
           let url = URL(string: override) {
            return [url]
        }
        return [primaryFeed, fallbackFeed]
    }
    static let bundleID = "com.vish.vishyislandpro"
}

struct UpdateInfo: Codable, Equatable, Sendable {
    var version: String
    var build: Int?
    var url: String
    var size: Int64
    var sha256: String
    var notes: String?
}

enum UpdateError: LocalizedError {
    case feed(String), sizeMismatch(Int64, Int64), hashMismatch, mount(String), noApp, wrongApp(String), install(String)

    var errorDescription: String? {
        switch self {
        case .feed(let why): return "Couldn't read the update feed (\(why))."
        case .sizeMismatch(let want, let got): return "Download size is wrong (\(got) bytes, expected \(want))."
        case .hashMismatch: return "Download doesn't match its SHA-256 checksum."
        case .mount(let why): return "Couldn't open the update disk image (\(why))."
        case .noApp: return "The update disk image has no Vishy Island Pro app."
        case .wrongApp(let why): return "The app in the update isn't right (\(why))."
        case .install(let why): return "Couldn't start the installer (\(why))."
        }
    }
}

/// The steps of an update, without UI. Used by the Updater and by the
/// `--update-test <feed>` command line mode.
enum UpdateEngine {
    static var currentVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
    }
    static var currentBuild: Int {
        Int(Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "0") ?? 0
    }

    static func fetchFeed() async throws -> UpdateInfo {
        var last = "no feed"
        for url in UpdateConfig.feeds {
            do {
                var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
                request.setValue("VishyIslandPro/\(currentVersion)", forHTTPHeaderField: "User-Agent")
                let (data, response) = try await URLSession.shared.data(for: request)
                if let http = response as? HTTPURLResponse, http.statusCode != 200 {
                    last = "HTTP \(http.statusCode) from \(url.host ?? url.path)"
                    continue
                }
                let info = try JSONDecoder().decode(UpdateInfo.self, from: data)
                AppLog.write("update: feed from \(url.host ?? url.absoluteString) \(info.version) (\(info.build ?? 0))")
                return info
            } catch {
                last = error.localizedDescription
            }
        }
        throw UpdateError.feed(last)
    }

    /// Numeric compare of "1.2.3", then the build number.
    static func isNewer(_ info: UpdateInfo, than version: String = currentVersion, build: Int = currentBuild) -> Bool {
        let a = info.version.split(separator: ".").map { Int($0) ?? 0 }
        let b = version.split(separator: ".").map { Int($0) ?? 0 }
        for i in 0..<max(a.count, b.count) {
            let x = i < a.count ? a[i] : 0, y = i < b.count ? b[i] : 0
            if x != y { return x > y }
        }
        return (info.build ?? 0) > build
    }

    static func download(_ info: UpdateInfo) async throws -> URL {
        guard let url = URL(string: info.url) else { throw UpdateError.feed("bad download URL") }
        let work = try workDirectory()
        let dest = work.appendingPathComponent("VishyIslandPro-\(info.version).dmg")
        try? FileManager.default.removeItem(at: dest)
        if url.isFileURL {
            try FileManager.default.copyItem(at: url, to: dest)
        } else {
            let (temp, response) = try await URLSession.shared.download(from: url)
            if let http = response as? HTTPURLResponse, http.statusCode != 200 {
                throw UpdateError.feed("download HTTP \(http.statusCode)")
            }
            try FileManager.default.moveItem(at: temp, to: dest)
        }
        try verify(dest, info)
        return dest
    }

    static func verify(_ file: URL, _ info: UpdateInfo) throws {
        let size = (try FileManager.default.attributesOfItem(atPath: file.path)[.size] as? NSNumber)?.int64Value ?? -1
        guard size == info.size else { throw UpdateError.sizeMismatch(info.size, size) }
        guard sha256(of: file) == info.sha256.lowercased() else { throw UpdateError.hashMismatch }
    }

    static func sha256(of file: URL) -> String {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return "" }
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try? handle.read(upToCount: 1 << 20), !chunk.isEmpty {
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// Mounts the DMG read-only, checks the app inside (bundle id, version,
    /// signature), copies it out to a staging folder and ejects.
    static func stage(_ dmg: URL, expect info: UpdateInfo) throws -> URL {
        let work = try workDirectory()
        let mount = work.appendingPathComponent("mount-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: mount, withIntermediateDirectories: true)
        let attach = run("/usr/bin/hdiutil", ["attach", dmg.path, "-readonly", "-nobrowse", "-noautoopen",
                                              "-mountpoint", mount.path])
        guard attach.status == 0 else { throw UpdateError.mount(attach.output.trimmingCharacters(in: .whitespacesAndNewlines)) }
        defer {
            _ = run("/usr/bin/hdiutil", ["detach", mount.path, "-force"])
            try? FileManager.default.removeItem(at: mount)
        }
        let apps = (try? FileManager.default.contentsOfDirectory(at: mount, includingPropertiesForKeys: nil)) ?? []
        guard let app = apps.first(where: { $0.pathExtension == "app" && Bundle(url: $0)?.bundleIdentifier == UpdateConfig.bundleID })
        else { throw UpdateError.noApp }
        let version = Bundle(url: app)?.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
        guard version == info.version else { throw UpdateError.wrongApp("version \(version), feed says \(info.version)") }
        let sign = run("/usr/bin/codesign", ["--verify", "--deep", app.path])
        guard sign.status == 0 else { throw UpdateError.wrongApp("signature: \(sign.output)") }
        let staged = work.appendingPathComponent("staged-\(info.version)/\(app.lastPathComponent)")
        try? FileManager.default.removeItem(at: staged.deletingLastPathComponent())
        try FileManager.default.createDirectory(at: staged.deletingLastPathComponent(), withIntermediateDirectories: true)
        let copy = run("/usr/bin/ditto", [app.path, staged.path])
        guard copy.status == 0 else { throw UpdateError.mount("copy failed: \(copy.output)") }
        return staged
    }

    /// Starts a small helper that waits for this app to quit, swaps the app
    /// bundle (keeping a backup until the copy succeeds), relaunches it and
    /// cleans up. The caller quits right after.
    static func launchInstaller(staged: URL, target: URL = Bundle.main.bundleURL) throws {
        let work = try workDirectory()
        let script = work.appendingPathComponent("install-update.sh")
        let log = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Logs/VishyIslandPro-update.log").path
        let body = """
        #!/bin/bash
        # Vishy Island Pro updater helper: wait, replace, relaunch.
        PID="$1"; NEW="$2"; TARGET="$3"
        exec >>"\(log)" 2>&1
        echo "$(date) updating $TARGET (pid $PID)"
        for i in $(seq 1 100); do kill -0 "$PID" 2>/dev/null || break; sleep 0.1; done
        kill -9 "$PID" 2>/dev/null
        BACKUP="$TARGET.previous"
        rm -rf "$BACKUP"
        if mv "$TARGET" "$BACKUP" && ditto "$NEW" "$TARGET"; then
          rm -rf "$BACKUP"
          echo "replaced"
        else
          echo "copy failed, restoring"
          rm -rf "$TARGET"; mv "$BACKUP" "$TARGET"
        fi
        xattr -dr com.apple.quarantine "$TARGET" 2>/dev/null
        open "$TARGET"
        rm -rf "$(dirname "$NEW")"
        echo "relaunched"
        """
        try body.write(to: script, atomically: true, encoding: .utf8)
        chmod(script.path, 0o755)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/bash")
        process.arguments = [script.path, "\(ProcessInfo.processInfo.processIdentifier)", staged.path, target.path]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { throw UpdateError.install(error.localizedDescription) }
    }

    static func workDirectory() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("VishyIslandProUpdate", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @discardableResult
    static func run(_ tool: String, _ args: [String]) -> (status: Int32, output: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = args
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        do { try process.run() } catch { return (-1, error.localizedDescription) }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, String(data: data, encoding: .utf8) ?? "")
    }

    /// `VishyIslandPro --update-test`: check, download, verify, stage and
    /// install exactly like the Install button, then exit (the helper
    /// relaunches the new version). Uses the `updateFeedURL` default if set.
    static func commandLineTest() async -> Int32 {
        do {
            let info = try await fetchFeed()
            print("feed: \(info.version) (\(info.build ?? 0)), current \(currentVersion) (\(currentBuild))")
            guard isNewer(info) else { print("up to date"); return 0 }
            let dmg = try await download(info)
            print("downloaded + verified: \(dmg.path)")
            let staged = try stage(dmg, expect: info)
            print("staged: \(staged.path)")
            try launchInstaller(staged: staged)
            print("installer started; quitting")
            return 0
        } catch {
            print("update failed: \(error.localizedDescription)")
            return 1
        }
    }
}

/// Update checks for the UI: menu bar "Check for Updates…", the island's
/// Settings tab and the Settings window. Checks once a day when enabled.
@MainActor
final class Updater: ObservableObject {
    static let shared = Updater()

    enum State: Equatable {
        case idle, checking, upToDate, available(UpdateInfo), installing(String), failed(String)
    }

    @Published private(set) var state: State = .idle
    @Published var autoCheck: Bool {
        didSet {
            UserDefaults.standard.set(autoCheck, forKey: "autoCheckUpdates")
            scheduleDaily()
        }
    }
    private var daily: Timer?
    private static let lastCheckKey = "lastUpdateCheck"

    private init() {
        autoCheck = UserDefaults.standard.object(forKey: "autoCheckUpdates") as? Bool ?? true
    }

    var available: UpdateInfo? {
        if case .available(let info) = state { return info }
        return nil
    }

    var statusText: String {
        switch state {
        case .idle: return "Version \(UpdateEngine.currentVersion) (\(UpdateEngine.currentBuild))"
        case .checking: return "Checking for updates…"
        case .upToDate: return "Up to date (\(UpdateEngine.currentVersion))"
        case .available(let info): return "Version \(info.version) is available"
        case .installing(let step): return step
        case .failed(let why): return why
        }
    }

    /// Starts the daily check (and checks now if the last one was over a day ago).
    func start() {
        scheduleDaily()
        let last = UserDefaults.standard.object(forKey: Updater.lastCheckKey) as? Date ?? .distantPast
        if autoCheck, Date().timeIntervalSince(last) > 23 * 3600 {
            DispatchQueue.main.asyncAfter(deadline: .now() + 20) { [weak self] in
                MainActor.assumeIsolated { self?.check(userInitiated: false) }
            }
        }
    }

    private func scheduleDaily() {
        daily?.invalidate()
        daily = nil
        guard autoCheck else { return }
        let timer = Timer(timeInterval: 24 * 3600, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.check(userInitiated: false) }
        }
        timer.tolerance = 3600
        RunLoop.main.add(timer, forMode: .common)
        daily = timer
    }

    func check(userInitiated: Bool) {
        if case .installing = state { return }
        state = .checking
        Task { @MainActor in
            do {
                let info = try await UpdateEngine.fetchFeed()
                UserDefaults.standard.set(Date(), forKey: Updater.lastCheckKey)
                if UpdateEngine.isNewer(info) {
                    state = .available(info)
                    AppLog.write("update: \(info.version) available")
                    if userInitiated { promptInstall(info) }
                } else {
                    state = .upToDate
                    if userInitiated { alert("You're up to date", "Vishy Island Pro \(UpdateEngine.currentVersion) is the latest version.") }
                }
            } catch {
                state = .failed(error.localizedDescription)
                AppLog.write("update: check failed: \(error.localizedDescription)")
                if userInitiated { alert("Couldn't check for updates", error.localizedDescription) }
                // A failed launch check used not to be retried until the next
                // day. Try once more in 15 minutes (repo went public, etc.).
                if !userInitiated, autoCheck {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 15 * 60) { [weak self] in
                        MainActor.assumeIsolated {
                            guard let self, case .failed = self.state else { return }
                            self.check(userInitiated: false)
                        }
                    }
                }
            }
        }
    }

    func install() {
        guard let info = available else { return }
        Task { @MainActor in
            do {
                state = .installing("Downloading \(info.version)…")
                let dmg = try await UpdateEngine.download(info)
                state = .installing("Verifying and preparing…")
                let staged = try await Task.detached { try UpdateEngine.stage(dmg, expect: info) }.value
                state = .installing("Restarting…")
                AppLog.write("update: installing \(info.version)")
                try UpdateEngine.launchInstaller(staged: staged)
                NSApp.terminate(nil)
            } catch {
                state = .failed(error.localizedDescription)
                AppLog.write("update: install failed: \(error.localizedDescription)")
                alert("Update failed", error.localizedDescription)
            }
        }
    }

    private func promptInstall(_ info: UpdateInfo) {
        let alert = NSAlert()
        alert.messageText = "Vishy Island Pro \(info.version) is available"
        alert.informativeText = (info.notes.map { $0 + "\n\n" } ?? "")
            + "You have \(UpdateEngine.currentVersion). Install now? The app will restart."
        alert.addButton(withTitle: "Install and Restart")
        alert.addButton(withTitle: "Later")
        activate()
        if alert.runModal() == .alertFirstButtonReturn { install() }
    }

    private func alert(_ title: String, _ text: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = text
        activate()
        alert.runModal()
    }

    private func activate() {
        if #available(macOS 14.0, *) { NSApp.activate() } else { NSApp.activate(ignoringOtherApps: true) }
    }
}
