import AppKit
import Combine

enum PlayerSource: String, CaseIterable, Sendable {
    case music
    case spotify

    var bundleID: String {
        switch self {
        case .music: return "com.apple.Music"
        case .spotify: return "com.spotify.client"
        }
    }

    var appName: String {
        switch self {
        case .music: return "Music"
        case .spotify: return "Spotify"
        }
    }
}

enum PlayerCommand: Sendable {
    case playPause
    case next
    case previous
}

struct NowPlayingInfo: Equatable, Sendable {
    var source: PlayerSource
    var title: String
    var artist: String
    var album: String
    var duration: Double
    var position: Double
    var isPlaying: Bool
    var trackID: String
    var artworkURL: String?
    /// When `position` was read, so views can advance the progress bar
    /// locally instead of polling the player every second.
    var fetchedAt: Date = Date()

    func livePosition(at date: Date) -> Double {
        guard isPlaying else { return position }
        let advanced = position + max(0, date.timeIntervalSince(fetchedAt))
        return duration > 0 ? min(duration, advanced) : advanced
    }

    /// Same song and state, ignoring the read time and small position drift.
    func isSameState(as other: NowPlayingInfo?) -> Bool {
        guard let other else { return false }
        return source == other.source && title == other.title && artist == other.artist
            && album == other.album && duration == other.duration && isPlaying == other.isPlaying
            && trackID == other.trackID && artworkURL == other.artworkURL
            && abs(livePosition(at: Date()) - other.livePosition(at: Date())) < 2
    }
}

/// Reads Music.app and Spotify with AppleScript. This does NOT use the private
/// MediaRemote framework, which macOS 15.4+ blocks for third-party apps.
///
/// Updates are driven by the players' distributed notifications
/// (com.apple.Music.playerInfo, com.spotify.client.PlaybackStateChanged),
/// which fire on every song / play-state change. AppleScript polling is only a
/// slow safety net (every 15 s while playing, 60 s while paused), only while
/// Music or Spotify is already open (checked with NSRunningApplication, so we
/// never launch them), and it stops while the screen is locked or asleep.
/// The progress bar is advanced locally from the last read position.
@MainActor
final class NowPlayingService: ObservableObject {
    @Published private(set) var info: NowPlayingInfo?
    @Published private(set) var artwork: NSImage?
    /// A bright accent color pulled from the artwork (for bars and glow).
    @Published private(set) var tint: NSColor?
    /// Changes whenever the artwork changes, to drive the crossfade.
    @Published private(set) var artworkKey = ""
    /// Players for which the user declined the Automation prompt.
    @Published private(set) var deniedSources: Set<PlayerSource> = []

    var onTrackChange: (@MainActor (NowPlayingInfo, NSImage?) -> Void)?

    private let runner = AppleScriptRunner()
    private var cancellables = Set<AnyCancellable>()
    private var pollCancellable: AnyCancellable?
    private var pollInterval: TimeInterval = 0
    private var inFlight = false
    private var needsAnotherPoll = false
    private var currentTrackKey: String?
    private var hasSeenTrack = false
    private var started = false
    private var systemActive = true
    private var enabled = true

    /// Turns now-playing off completely (no notifications handled, no
    /// AppleScript, nothing shown) or back on.
    func setEnabled(_ value: Bool) {
        guard value != enabled else { return }
        enabled = value
        if !value {
            info = nil
            artwork = nil
            tint = nil
            currentTrackKey = nil
            hasSeenTrack = false
        }
        refreshSchedule()
        if value { poll(urgent: true) }
    }

    private static let playingFallbackInterval: TimeInterval = 15
    private static let pausedFallbackInterval: TimeInterval = 60

    func start() {
        guard !started else { return }
        started = true

        let workspace = NSWorkspace.shared.notificationCenter
        Publishers.Merge(
            workspace.publisher(for: NSWorkspace.didLaunchApplicationNotification),
            workspace.publisher(for: NSWorkspace.didTerminateApplicationNotification)
        )
        .filter { note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            let bundleID = app?.bundleIdentifier
            return PlayerSource.allCases.contains { $0.bundleID == bundleID }
        }
        .receive(on: RunLoop.main)
        .sink { [weak self] _ in
            self?.refreshSchedule()
            self?.poll(urgent: true)
        }
        .store(in: &cancellables)

        let distributed = DistributedNotificationCenter.default()
        Publishers.Merge(
            distributed.publisher(for: Notification.Name("com.apple.Music.playerInfo")),
            distributed.publisher(for: Notification.Name("com.spotify.client.PlaybackStateChanged"))
        )
        .debounce(for: .milliseconds(150), scheduler: RunLoop.main)
        .sink { [weak self] _ in
            self?.poll(urgent: true)
        }
        .store(in: &cancellables)

        refreshSchedule()
        poll(urgent: true)
    }

    /// Pauses all polling while nobody can see the screen.
    func setSystemActive(_ active: Bool) {
        guard active != systemActive else { return }
        systemActive = active
        refreshSchedule()
        if active { poll(urgent: true) }
    }

    // MARK: Controls

    func send(_ command: PlayerCommand) {
        guard let current = info else { return }
        let verb: String
        switch command {
        case .playPause: verb = "playpause"
        case .next: verb = "next track"
        case .previous: verb = "previous track"
        }
        if command == .playPause {
            var optimistic = current
            optimistic.position = current.livePosition(at: Date())
            optimistic.fetchedAt = Date()
            optimistic.isPlaying.toggle()
            info = optimistic
        }
        let name = current.source.appName
        let script = """
        if application "\(name)" is running then
            tell application "\(name)" to \(verb)
        end if
        """
        let runner = self.runner
        runner.queue.async(qos: .userInitiated) {
            _ = runner.execute(script)
            Task { @MainActor in
                self.poll(urgent: true)
            }
        }
    }

    /// Jump to a position in the current song (from the scrub bar).
    func seek(to seconds: Double) {
        guard var current = info else { return }
        let target = max(0, current.duration > 0 ? min(current.duration - 0.5, seconds) : seconds)
        current.position = target
        current.fetchedAt = Date()
        info = current
        let name = current.source.appName
        let script = """
        if application "\(name)" is running then
            tell application "\(name)" to set player position to \(String(format: "%.2f", target))
        end if
        """
        let runner = self.runner
        runner.queue.async(qos: .userInitiated) {
            _ = runner.execute(script)
        }
    }

    func openAutomationSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation") {
            NSWorkspace.shared.open(url)
        }
    }

    /// Call after the user enables access in System Settings.
    func retryPermissions() {
        deniedSources.removeAll()
        refreshSchedule()
        poll(urgent: true)
    }

    // MARK: Polling

    private func isRunning(_ source: PlayerSource) -> Bool {
        !NSRunningApplication.runningApplications(withBundleIdentifier: source.bundleID).isEmpty
    }

    private func refreshSchedule() {
        let anyRunning = PlayerSource.allCases.contains { isRunning($0) && !deniedSources.contains($0) }
        let desired: TimeInterval
        if !anyRunning || !systemActive || !enabled {
            desired = 0
        } else if info?.isPlaying == true {
            desired = NowPlayingService.playingFallbackInterval
        } else {
            desired = NowPlayingService.pausedFallbackInterval
        }
        guard desired != pollInterval else { return }
        pollInterval = desired
        pollCancellable = nil
        guard desired > 0 else { return }
        pollCancellable = Timer.publish(every: desired, tolerance: desired * 0.3, on: .main, in: .common)
            .autoconnect()
            .sink { [weak self] _ in
                self?.poll()
            }
    }

    /// `urgent` reads run at user-initiated QoS (a notification or a button
    /// press); the fallback timer's reads run at background QoS.
    func poll(urgent: Bool = false) {
        guard enabled, systemActive || urgent else { return }
        if inFlight {
            needsAnotherPoll = true
            return
        }
        let sources = PlayerSource.allCases.filter { isRunning($0) && !deniedSources.contains($0) }
        guard !sources.isEmpty else {
            apply([])
            return
        }
        inFlight = true
        let runner = self.runner
        runner.queue.async(qos: urgent ? .userInitiated : .background) {
            let snapshots = sources.map { PlayerScripts.snapshot(for: $0, runner: runner) }
            Task { @MainActor in
                self.apply(snapshots)
            }
        }
    }

    private func apply(_ snapshots: [PlayerSnapshot]) {
        inFlight = false
        var tracks: [NowPlayingInfo] = []
        for snapshot in snapshots {
            switch snapshot {
            case .track(let track):
                tracks.append(track)
            case .denied(let source):
                if !deniedSources.contains(source) {
                    deniedSources.insert(source)
                    AppLog.write("automation denied for \(source.appName)")
                }
            case .notRunning, .stopped, .failed:
                break
            }
        }
        let previousSource = info?.source
        let chosen = tracks.first(where: { $0.isPlaying })
            ?? tracks.first(where: { $0.source == previousSource })
            ?? tracks.first
        if let chosen {
            if !chosen.isSameState(as: info) { info = chosen }
        } else if info != nil {
            info = nil
        }
        handleTrackChange(chosen)
        refreshSchedule()
        if needsAnotherPoll {
            needsAnotherPoll = false
            poll(urgent: true)
        }
    }

    // MARK: Artwork / song-change events

    private func handleTrackChange(_ track: NowPlayingInfo?) {
        guard let track else {
            currentTrackKey = nil
            if artwork != nil { artwork = nil }
            if tint != nil { tint = nil }
            return
        }
        let identity = track.trackID.isEmpty ? "\(track.title)|\(track.artist)" : track.trackID
        let key = "\(track.source.rawValue):\(identity)"
        guard key != currentTrackKey else { return }
        let announce = hasSeenTrack && track.isPlaying
        hasSeenTrack = true
        currentTrackKey = key
        loadArtwork(for: track, key: key, announce: announce)
    }

    private func loadArtwork(for track: NowPlayingInfo, key: String, announce: Bool) {
        switch track.source {
        case .spotify:
            guard let string = track.artworkURL, !string.isEmpty, let url = URL(string: string) else {
                finishArtwork(nil, key: key, track: track, announce: announce)
                return
            }
            Task { [weak self] in
                var image: NSImage?
                if let result = try? await URLSession.shared.data(from: url) {
                    image = NSImage(data: result.0)
                }
                self?.finishArtwork(image, key: key, track: track, announce: announce)
            }
        case .music:
            let runner = self.runner
            runner.queue.async {
                let data = PlayerScripts.musicArtworkData(runner: runner)
                Task { @MainActor in
                    let image = data.flatMap { NSImage(data: $0) }
                    self.finishArtwork(image, key: key, track: track, announce: announce)
                }
            }
        }
    }

    private func finishArtwork(_ image: NSImage?, key: String, track: NowPlayingInfo, announce: Bool) {
        guard key == currentTrackKey else { return }
        artwork = image
        tint = image.flatMap { ArtworkTint.accent(of: $0) }
        AppLog.write("now playing: \(track.source.appName) \(track.isPlaying ? "playing" : "paused"), artwork=\(image != nil ? "yes" : "no")")
        artworkKey = key
        if announce { onTrackChange?(track, image) }
    }
}

// MARK: - AppleScript plumbing (runs off the main thread on one serial queue)

enum PlayerSnapshot: Sendable {
    case notRunning(PlayerSource)
    case stopped(PlayerSource)
    case denied(PlayerSource)
    case failed(PlayerSource)
    case track(NowPlayingInfo)
}

/// Compiles each script once and runs it on a single serial queue.
/// Only touch `execute` from `queue`.
final class AppleScriptRunner: @unchecked Sendable {
    let queue = DispatchQueue(label: "com.vish.vishyislandpro.applescript", qos: .background)
    private var cache: [String: NSAppleScript] = [:]

    func execute(_ source: String) -> (descriptor: NSAppleEventDescriptor?, errorNumber: Int?) {
        let script: NSAppleScript
        if let cached = cache[source] {
            script = cached
        } else {
            guard let created = NSAppleScript(source: source) else { return (nil, -1) }
            cache[source] = created
            script = created
        }
        var error: NSDictionary?
        let result = script.executeAndReturnError(&error)
        if let error {
            let number = (error["NSAppleScriptErrorNumber"] as? NSNumber)?.intValue ?? -1
            return (nil, number)
        }
        return (result, nil)
    }
}

enum PlayerScripts {
    /// errAEEventNotPermitted: the user said no to the Automation prompt.
    static let notPermittedError = -1743
    /// procNotFound: the app quit between our check and the call.
    static let appNotRunningError = -600

    static let musicStatus = """
    if application "Music" is running then
        with timeout of 3 seconds
            tell application "Music"
                if player state is stopped then return {"stopped"}
                if player state is paused then
                    set ps to "paused"
                else
                    set ps to "playing"
                end if
                try
                    set t to current track
                on error
                    return {"stopped"}
                end try
                set nm to ""
                set ar to ""
                set al to ""
                set du to 0
                set po to 0
                set tid to ""
                try
                    set nm to (name of t) as text
                end try
                try
                    set ar to (artist of t) as text
                end try
                try
                    set al to (album of t) as text
                end try
                try
                    set du to (duration of t) as real
                end try
                try
                    set po to (player position) as real
                end try
                try
                    set tid to (persistent ID of t) as text
                end try
                return {ps, nm, ar, al, du, po, tid, ""}
            end tell
        end timeout
    end if
    return {"notrunning"}
    """

    static let spotifyStatus = """
    if application "Spotify" is running then
        with timeout of 3 seconds
            tell application "Spotify"
                if player state is stopped then return {"stopped"}
                if player state is paused then
                    set ps to "paused"
                else
                    set ps to "playing"
                end if
                try
                    set t to current track
                on error
                    return {"stopped"}
                end try
                set nm to ""
                set ar to ""
                set al to ""
                set du to 0
                set po to 0
                set tid to ""
                set au to ""
                try
                    set nm to (name of t) as text
                end try
                try
                    set ar to (artist of t) as text
                end try
                try
                    set al to (album of t) as text
                end try
                try
                    set du to ((duration of t) / 1000) as real
                end try
                try
                    set po to (player position) as real
                end try
                try
                    set tid to (id of t) as text
                end try
                try
                    set au to (artwork url of t) as text
                end try
                return {ps, nm, ar, al, du, po, tid, au}
            end tell
        end timeout
    end if
    return {"notrunning"}
    """

    static let musicArtwork = """
    if application "Music" is running then
        with timeout of 3 seconds
            tell application "Music"
                try
                    return raw data of artwork 1 of current track
                end try
            end tell
        end timeout
    end if
    return ""
    """

    static func snapshot(for source: PlayerSource, runner: AppleScriptRunner) -> PlayerSnapshot {
        let script = source == .music ? musicStatus : spotifyStatus
        let (descriptor, errorNumber) = runner.execute(script)
        if let errorNumber {
            if errorNumber == notPermittedError { return .denied(source) }
            if errorNumber == appNotRunningError { return .notRunning(source) }
            return .failed(source)
        }
        guard let descriptor else { return .failed(source) }
        return parse(descriptor, source: source)
    }

    static func musicArtworkData(runner: AppleScriptRunner) -> Data? {
        let (descriptor, errorNumber) = runner.execute(musicArtwork)
        guard errorNumber == nil, let descriptor else { return nil }
        let data = descriptor.data
        return data.count > 64 ? data : nil
    }

    static func parse(_ list: NSAppleEventDescriptor, source: PlayerSource) -> PlayerSnapshot {
        let count = list.numberOfItems
        guard count >= 1, let state = list.atIndex(1)?.stringValue else { return .failed(source) }
        if state == "notrunning" { return .notRunning(source) }
        if state == "stopped" || count < 8 { return .stopped(source) }

        func text(_ index: Int) -> String {
            list.atIndex(index)?.stringValue ?? ""
        }
        func number(_ index: Int) -> Double {
            guard let item = list.atIndex(index) else { return 0 }
            let value = item.doubleValue
            if value != 0 && value.isFinite { return value }
            if let string = item.stringValue,
               let parsed = Double(string.replacingOccurrences(of: ",", with: ".")) {
                return parsed
            }
            return 0
        }

        let artworkURL = text(8)
        let info = NowPlayingInfo(
            source: source,
            title: text(2),
            artist: text(3),
            album: text(4),
            duration: max(0, number(5)),
            position: max(0, number(6)),
            isPlaying: state == "playing",
            trackID: text(7),
            artworkURL: artworkURL.isEmpty ? nil : artworkURL,
            fetchedAt: Date()
        )
        return .track(info)
    }
}


// MARK: - Artwork accent color

enum ArtworkTint {
    /// Averages an 8x8 downscale of the artwork, weighting colorful pixels,
    /// then brightens it so it reads well on black. Runs once per song.
    static func accent(of image: NSImage) -> NSColor? {
        let side = 8
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil,
                                         pixelsWide: side, pixelsHigh: side,
                                         bitsPerSample: 8, samplesPerPixel: 4,
                                         hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB,
                                         bytesPerRow: 0, bitsPerPixel: 0),
              let context = NSGraphicsContext(bitmapImageRep: rep) else {
            return nil
        }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        image.draw(in: NSRect(x: 0, y: 0, width: side, height: side),
                   from: .zero, operation: .copy, fraction: 1)
        NSGraphicsContext.restoreGraphicsState()

        var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, weight: CGFloat = 0
        for x in 0..<side {
            for y in 0..<side {
                guard let color = rep.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else { continue }
                let maxC = max(color.redComponent, color.greenComponent, color.blueComponent)
                let minC = min(color.redComponent, color.greenComponent, color.blueComponent)
                let w = 0.15 + (maxC - minC) * 2 + maxC * 0.3
                red += color.redComponent * w
                green += color.greenComponent * w
                blue += color.blueComponent * w
                weight += w
            }
        }
        guard weight > 0 else { return nil }
        let average = NSColor(deviceRed: red / weight, green: green / weight, blue: blue / weight, alpha: 1)
        var hue: CGFloat = 0, saturation: CGFloat = 0, brightness: CGFloat = 0, alpha: CGFloat = 0
        average.getHue(&hue, saturation: &saturation, brightness: &brightness, alpha: &alpha)
        if saturation < 0.12 {
            return NSColor(white: 0.92, alpha: 1)
        }
        return NSColor(deviceHue: hue,
                       saturation: min(1, max(saturation, 0.45)),
                       brightness: max(brightness, 0.9),
                       alpha: 1)
    }
}
