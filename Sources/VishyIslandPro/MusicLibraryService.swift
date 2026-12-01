import AppKit
import Combine
import ImageIO

/// Apple Music extras for the Library tab: Up Next, recent playlists and
/// song search. Everything runs AppleScript on its own background queue (so
/// it never delays the now-playing reads) and only when the tab is open or
/// the user acts. Nothing polls.
///
/// Limits (macOS gives no API for these):
/// - Music's AppleScript has no access to the real Up Next queue, so "Up
///   next" is the following tracks of the current playlist. With shuffle on
///   the real order can differ, and it says so.
/// - Spotify's AppleScript has no queue, playlists or search.
/// - Catalog (non-library) songs open in Music via a music:// link; Music
///   doesn't allow starting playback of a catalog song by script, so you
///   press play there.
@MainActor
final class MusicLibraryService: ObservableObject {
    struct Track: Identifiable, Equatable {
        var id: String          // persistent ID (library) or track id (catalog)
        var name: String
        var artist: String
        var artworkURL: URL? = nil
        var storeURL: URL? = nil
    }

    struct Playlist: Identifiable, Codable, Equatable {
        var id: String          // persistent ID
        var name: String
        var lastPlayed: Date
    }

    enum SearchScope: String, CaseIterable {
        case library = "Library"
        case catalog = "Apple Music"
    }

    @Published var upNextEnabled = true
    @Published var playlistsEnabled = true
    @Published var searchEnabled = true {
        didSet { if !searchEnabled { query = "" } }
    }
    @Published private(set) var upNext: [Track] = []
    @Published private(set) var upNextPlaylist = ""
    @Published private(set) var upNextShuffled = false
    @Published private(set) var playlists: [Playlist] = []
    @Published private(set) var playlistArt: [String: NSImage] = [:]
    @Published private(set) var refreshingPlaylists = false
    @Published var query = "" {
        didSet { scheduleSearch() }
    }
    @Published var scope: SearchScope = .library {
        didSet { if scope != oldValue { scheduleSearch(immediate: true) } }
    }
    @Published private(set) var results: [Track] = []
    @Published private(set) var searching = false
    @Published private(set) var catalogArt: [String: NSImage] = [:]

    private let runner = AppleScriptRunner()
    private var searchTask: Task<Void, Never>?
    private var searchGeneration = 0
    /// The query (and scope) the current `results` belong to.
    private var resultsFor = ""
    private static let refreshInterval: TimeInterval = 30 * 60

    init() {
        loadCache()
    }

    var musicRunning: Bool {
        !NSRunningApplication.runningApplications(withBundleIdentifier: PlayerSource.music.bundleID).isEmpty
    }

    /// Called when the Library tab opens and when the song changes while it's open.
    func refresh(force: Bool = false) {
        guard musicRunning else {
            upNext = []
            return
        }
        if upNextEnabled { loadUpNext() }
        guard playlistsEnabled else { return }
        let stale = playlists.isEmpty
            || Date().timeIntervalSince(lastPlaylistRefresh) > MusicLibraryService.refreshInterval
        if force || stale { refreshPlaylists() }
    }

    // MARK: Up next

    private func loadUpNext() {
        let runner = self.runner
        runner.queue.async(qos: .utility) {
            let (descriptor, _) = runner.execute(MusicScripts.upNext)
            let parsed = MusicScripts.parseUpNext(descriptor)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self.upNextPlaylist = parsed.playlist
                    self.upNextShuffled = parsed.shuffled
                    self.upNext = parsed.tracks
                }
            }
        }
    }

    func playFromCurrentPlaylist(_ track: Track) {
        run(MusicScripts.playInCurrentPlaylist(track.id))
    }

    // MARK: Recent playlists

    private var lastPlaylistRefresh: Date {
        get { UserDefaults.standard.object(forKey: "musicPlaylistsRefreshed") as? Date ?? .distantPast }
        set { UserDefaults.standard.set(newValue, forKey: "musicPlaylistsRefreshed") }
    }

    func refreshPlaylists() {
        guard !refreshingPlaylists, musicRunning else { return }
        refreshingPlaylists = true
        let runner = self.runner
        runner.queue.async(qos: .background) {
            let (descriptor, _) = runner.execute(MusicScripts.recentPlaylists)
            let all = MusicScripts.parsePlaylists(descriptor)
            let top = Array(all.sorted { $0.lastPlayed > $1.lastPlayed }.prefix(6))
            var art: [String: Data] = [:]
            for playlist in top {
                if let data = MusicLibraryService.cachedArtwork(playlist.id) {
                    art[playlist.id] = data
                } else if let data = MusicScripts.playlistArtwork(playlist.id, runner: runner) {
                    MusicLibraryService.saveArtwork(data, id: playlist.id)
                    art[playlist.id] = data
                }
            }
            let images = art.compactMapValues { MusicLibraryService.thumbnail($0) }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self.refreshingPlaylists = false
                    guard !top.isEmpty else { return }
                    self.playlists = top
                    self.playlistArt.merge(images.mapValues(\.image)) { $1 }
                    self.lastPlaylistRefresh = Date()
                    self.saveCache()
                }
            }
        }
    }

    func play(_ playlist: Playlist) {
        run(MusicScripts.playPlaylist(playlist.id))
    }

    // MARK: Search

    private func scheduleSearch(immediate: Bool = false) {
        searchTask?.cancel()
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else {
            results = []
            searching = false
            return
        }
        searchTask = Task { [weak self] in
            if !immediate { try? await Task.sleep(nanoseconds: 450_000_000) }
            guard !Task.isCancelled else { return }
            self?.search(text)
        }
    }

    /// Return in the search field: search now, then play the top result.
    func submit() {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        // Only play a result that belongs to what's typed now (Return can
        // come before the debounced search for the new text has run).
        if let first = results.first, resultsFor == "\(scope)|\(text)" {
            play(first)
        } else {
            searchTask?.cancel()
            search(text, playFirst: true)
        }
    }

    private func search(_ text: String, playFirst: Bool = false) {
        searchGeneration += 1
        let generation = searchGeneration
        searching = true
        switch scope {
        case .library:
            let runner = self.runner
            runner.queue.async(qos: .userInitiated) {
                let (descriptor, _) = runner.execute(MusicScripts.searchLibrary(text))
                let tracks = MusicScripts.parseTracks(descriptor)
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        guard generation == self.searchGeneration else { return }
                        self.searching = false
                        self.results = tracks
                        self.resultsFor = "library|\(text)"
                        if playFirst, let first = tracks.first { self.play(first) }
                    }
                }
            }
        case .catalog:
            Task { [weak self] in
                let tracks = await CatalogSearch.songs(text)
                guard let self, generation == self.searchGeneration else { return }
                self.searching = false
                self.results = tracks
                self.resultsFor = "catalog|\(text)"
                self.loadCatalogArt(tracks)
                if playFirst, let first = tracks.first { self.play(first) }
            }
        }
    }

    private func loadCatalogArt(_ tracks: [Track]) {
        for track in tracks where catalogArt[track.id] == nil {
            guard let url = track.artworkURL else { continue }
            Task { [weak self] in
                guard let (data, _) = try? await URLSession.shared.data(from: url),
                      let image = NSImage(data: data) else { return }
                self?.catalogArt[track.id] = image
            }
        }
    }

    /// Library songs play right away. Catalog songs: play the library copy if
    /// there is one; otherwise open the song in Music and press its Play
    /// button (see CatalogPlayer).
    func play(_ track: Track) {
        guard track.storeURL != nil else {
            run(MusicScripts.playLibraryTrack(track.id))
            return
        }
        let runner = self.runner
        runner.queue.async(qos: .userInitiated) {
            let (descriptor, _) = runner.execute(MusicScripts.playLibraryMatch(name: track.name, artist: track.artist))
            let playedFromLibrary = descriptor?.stringValue == "ok"
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    if playedFromLibrary {
                        AppLog.write("music: catalog pick found in library, playing")
                    } else {
                        CatalogPlayer.shared.play(track, runner: runner)
                    }
                }
            }
        }
    }

    // MARK: Helpers

    private func run(_ script: String) {
        let runner = self.runner
        runner.queue.async(qos: .userInitiated) {
            _ = runner.execute(script)
        }
    }

    private static var cacheFolder: URL {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        let folder = base.appendingPathComponent("com.vish.vishyislandpro/playlists", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    nonisolated private static func artworkURL(_ id: String) -> URL {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        let folder = base.appendingPathComponent("com.vish.vishyislandpro/playlists", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder.appendingPathComponent("\(id).art")
    }

    nonisolated private static func cachedArtwork(_ id: String) -> Data? {
        try? Data(contentsOf: artworkURL(id))
    }

    nonisolated private static func saveArtwork(_ data: Data, id: String) {
        try? data.write(to: artworkURL(id))
    }

    nonisolated static func thumbnail(_ data: Data) -> ImageThumb? {
        ImageThumb.make(from: data)
    }

    private func loadCache() {
        let url = MusicLibraryService.cacheFolder.appendingPathComponent("recent.json")
        guard let data = try? Data(contentsOf: url),
              let saved = try? JSONDecoder().decode([Playlist].self, from: data) else { return }
        playlists = saved
        for playlist in saved {
            if let art = MusicLibraryService.cachedArtwork(playlist.id), let thumb = MusicLibraryService.thumbnail(art) {
                playlistArt[playlist.id] = thumb.image
            }
        }
    }

    private func saveCache() {
        let url = MusicLibraryService.cacheFolder.appendingPathComponent("recent.json")
        if let data = try? JSONEncoder().encode(playlists) { try? data.write(to: url) }
    }
}

// MARK: - Scripts

enum MusicScripts {
    static func escape(_ text: String) -> String {
        text.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
    }

    static let upNext = """
    if application "Music" is running then
        with timeout of 5 seconds
            tell application "Music"
                try
                    set pl to current playlist
                    set plName to (name of pl) as text
                    set ct to current track
                    set tid to persistent ID of ct
                on error
                    return {"none"}
                end try
                set sh to "0"
                try
                    if shuffle enabled then set sh to "1"
                end try
                set out to {"ok", plName, sh}
                try
                    set idx to index of (first track of pl whose persistent ID is tid)
                    set total to count of tracks of pl
                    set lastIdx to idx + 5
                    if lastIdx > total then set lastIdx to total
                    repeat with i from (idx + 1) to lastIdx
                        set t to track i of pl
                        set end of out to (name of t) as text
                        set end of out to (artist of t) as text
                        set end of out to (persistent ID of t) as text
                    end repeat
                end try
                return out
            end tell
        end timeout
    end if
    return {"none"}
    """

    /// Library playlists (not folders or the built-in library) with the
    /// latest "played date" among their tracks, as seconds relative to now.
    static let recentPlaylists = """
    with timeout of 120 seconds
        tell application "Music"
            set out to {}
            set nowD to current date
            repeat with pl in (every user playlist whose special kind is none)
                try
                    set ds to played date of every track of pl
                    set best to missing value
                    repeat with d in ds
                        set dv to contents of d
                        if dv is not missing value then
                            if best is missing value then
                                set best to dv
                            else if dv > best then
                                set best to dv
                            end if
                        end if
                    end repeat
                    if best is not missing value then
                        set end of out to (name of pl) as text
                        set end of out to (persistent ID of pl) as text
                        set end of out to ((best - nowD) as text)
                    end if
                end try
            end repeat
            return out
        end tell
    end timeout
    """

    static func playlistArtwork(_ id: String, runner: AppleScriptRunner) -> Data? {
        let script = """
        with timeout of 10 seconds
            tell application "Music"
                try
                    set pl to first user playlist whose persistent ID is "\(escape(id))"
                    repeat with t in (tracks 1 thru 10 of pl)
                        try
                            return raw data of artwork 1 of t
                        end try
                    end repeat
                end try
            end tell
        end timeout
        return ""
        """
        let (descriptor, error) = runner.execute(script)
        guard error == nil, let data = descriptor?.data, data.count > 64 else { return nil }
        return data
    }

    static func searchLibrary(_ text: String) -> String {
        """
        with timeout of 15 seconds
            tell application "Music"
                set out to {}
                set found to search library playlist 1 for "\(escape(text))" only songs
                set n to count of found
                if n > 8 then set n to 8
                repeat with i from 1 to n
                    set t to item i of found
                    set end of out to (name of t) as text
                    set end of out to (artist of t) as text
                    set end of out to (persistent ID of t) as text
                end repeat
                return out
            end tell
        end timeout
        """
    }

    static func playLibraryTrack(_ id: String) -> String {
        """
        tell application "Music" to play (first track of library playlist 1 whose persistent ID is "\(escape(id))")
        """
    }

    /// Plays a library song matching a catalog result (same name, artist
    /// contains). Returns "ok" when it played something.
    static func playLibraryMatch(name: String, artist: String) -> String {
        """
        if application "Music" is not running then return "no"
        with timeout of 10 seconds
            tell application "Music"
                set found to search library playlist 1 for "\(escape(name))" only songs
                repeat with t in found
                    if (name of t as text) is "\(escape(name))" and (artist of t as text) contains "\(escape(artist))" then
                        play t
                        return "ok"
                    end if
                end repeat
            end tell
        end timeout
        return "no"
        """
    }

    static let runPlay = """
    tell application "Music" to play
    return ""
    """

    static let currentTrackName = """
    if application "Music" is running then
        tell application "Music"
            try
                if player state is playing then return (name of current track) as text
            end try
        end tell
    end if
    return ""
    """

    static func playInCurrentPlaylist(_ id: String) -> String {
        """
        tell application "Music"
            try
                play (first track of current playlist whose persistent ID is "\(escape(id))")
            on error
                play (first track of library playlist 1 whose persistent ID is "\(escape(id))")
            end try
        end tell
        """
    }

    static func playPlaylist(_ id: String) -> String {
        """
        tell application "Music" to play (first user playlist whose persistent ID is "\(escape(id))")
        """
    }

    static func strings(_ descriptor: NSAppleEventDescriptor?) -> [String] {
        guard let descriptor, descriptor.numberOfItems > 0 else { return [] }
        return (1...descriptor.numberOfItems).map { descriptor.atIndex($0)?.stringValue ?? "" }
    }

    static func parseTracks(_ descriptor: NSAppleEventDescriptor?, from start: Int = 0) -> [MusicLibraryService.Track] {
        let items = strings(descriptor)
        var tracks: [MusicLibraryService.Track] = []
        var index = start
        while index + 2 < items.count {
            tracks.append(.init(id: items[index + 2], name: items[index], artist: items[index + 1]))
            index += 3
        }
        return tracks
    }

    static func parseUpNext(_ descriptor: NSAppleEventDescriptor?) -> (playlist: String, shuffled: Bool, tracks: [MusicLibraryService.Track]) {
        let items = strings(descriptor)
        guard items.count >= 3, items[0] == "ok" else { return ("", false, []) }
        return (items[1], items[2] == "1", parseTracks(descriptor, from: 3))
    }

    static func parsePlaylists(_ descriptor: NSAppleEventDescriptor?) -> [MusicLibraryService.Playlist] {
        let items = strings(descriptor)
        var result: [MusicLibraryService.Playlist] = []
        var index = 0
        let now = Date()
        while index + 2 < items.count {
            let offset = Double(items[index + 2].replacingOccurrences(of: ",", with: ".")) ?? -1e9
            result.append(.init(id: items[index + 1], name: items[index], lastPlayed: now.addingTimeInterval(offset)))
            index += 3
        }
        return result
    }
}

// MARK: - iTunes Search API (free, no key)

enum CatalogSearch {
    private struct Response: Decodable {
        struct Item: Decodable {
            var trackId: Int?
            var trackName: String?
            var artistName: String?
            var artworkUrl100: String?
            var trackViewUrl: String?
        }
        var results: [Item]
    }

    static func songs(_ text: String) async -> [MusicLibraryService.Track] {
        var components = URLComponents(string: "https://itunes.apple.com/search")!
        let country = Locale.current.region?.identifier ?? "US"
        components.queryItems = [
            URLQueryItem(name: "term", value: text),
            URLQueryItem(name: "media", value: "music"),
            URLQueryItem(name: "entity", value: "song"),
            URLQueryItem(name: "limit", value: "8"),
            URLQueryItem(name: "country", value: country)
        ]
        guard let url = components.url,
              let (data, _) = try? await URLSession.shared.data(from: url),
              let response = try? JSONDecoder().decode(Response.self, from: data) else { return [] }
        return response.results.compactMap { item in
            guard let id = item.trackId, let name = item.trackName else { return nil }
            return MusicLibraryService.Track(id: String(id), name: name, artist: item.artistName ?? "",
                                             artworkURL: item.artworkUrl100.flatMap(URL.init(string:)),
                                             storeURL: item.trackViewUrl.flatMap(URL.init(string:)))
        }
    }
}


// MARK: - Catalog playback

/// Music's AppleScript can't play a catalog (non-library) song, and a
/// music:// link only opens the song's page. So: open the song link, wait for
/// Music to show it, and press the Play button next to the song's title via
/// Accessibility (the same as clicking it). Then check that the song now
/// playing is the one picked. If Accessibility isn't allowed, it falls back to
/// `play` and reports if the wrong song started.
@MainActor
final class CatalogPlayer {
    static let shared = CatalogPlayer()
    private var task: Task<Void, Never>?

    func play(_ track: MusicLibraryService.Track, runner: AppleScriptRunner) {
        guard let store = track.storeURL,
              var components = URLComponents(url: store, resolvingAgainstBaseURL: false) else { return }
        components.scheme = "music"
        var items = (components.queryItems ?? []).filter { $0.name != "uo" && $0.name != "app" }
        items.append(URLQueryItem(name: "app", value: "music"))
        components.queryItems = items
        guard let url = components.url else { return }
        task?.cancel()
        NSWorkspace.shared.open(url)
        task = Task { [weak self] in
            await self?.pressPlay(for: track, runner: runner)
        }
    }

    private func pressPlay(for track: MusicLibraryService.Track, runner: AppleScriptRunner) async {
        var pressed = false
        if AXIsProcessTrusted() {
            // Poll up to ~5 s for the song page to load.
            for _ in 0..<14 {
                try? await Task.sleep(nanoseconds: 350_000_000)
                if Task.isCancelled { return }
                if let button = CatalogPlayer.playButton(near: track.name) {
                    pressed = AXUIElementPerformAction(button, kAXPressAction as CFString) == .success
                    if pressed { break }
                }
            }
        } else {
            try? await Task.sleep(nanoseconds: 2_500_000_000)
        }
        if !pressed {
            await CatalogPlayer.script(MusicScripts.runPlay, runner: runner)
        }
        try? await Task.sleep(nanoseconds: 1_500_000_000)
        let now = await CatalogPlayer.script(MusicScripts.currentTrackName, runner: runner)
        let ok = now.localizedCaseInsensitiveCompare(track.name) == .orderedSame
            || now.localizedCaseInsensitiveContains(track.name)
        AppLog.write("music: catalog play \(pressed ? "pressed Play" : "fallback play") -> \(ok ? "playing the picked song" : "a different song is playing")")
    }

    @discardableResult
    private static func script(_ source: String, runner: AppleScriptRunner) async -> String {
        await withCheckedContinuation { continuation in
            runner.queue.async(qos: .userInitiated) {
                let value = runner.execute(source).descriptor?.stringValue ?? ""
                continuation.resume(returning: value)
            }
        }
    }

    /// Finds the static text showing the song title in Music's front window
    /// and the Play button in the same small group (the song card).
    static func playButton(near title: String) -> AXUIElement? {
        guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: PlayerSource.music.bundleID).first else { return nil }
        let element = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(element, 0.5)
        guard let window = AX.children(element, attribute: kAXWindowsAttribute).first else { return nil }
        var found: AXUIElement?
        func search(_ node: AXUIElement, parent: AXUIElement?, grandparent: AXUIElement?, depth: Int) {
            guard found == nil, depth < 25 else { return }
            if AX.string(node, kAXRoleAttribute) == kAXStaticTextRole,
               let value = AX.string(node, kAXValueAttribute),
               value.localizedCaseInsensitiveCompare(title) == .orderedSame,
               let scope = grandparent ?? parent {
                var button: AXUIElement?
                AX.walk(scope, maxDepth: 3) { candidate, role in
                    guard button == nil, role == kAXButtonRole else { return }
                    let label = AX.string(candidate, kAXDescriptionAttribute) ?? AX.string(candidate, kAXTitleAttribute) ?? ""
                    if label.caseInsensitiveCompare("Play") == .orderedSame { button = candidate }
                }
                if let button { found = button; return }
            }
            for child in AX.children(node, attribute: kAXChildrenAttribute) {
                search(child, parent: node, grandparent: parent, depth: depth + 1)
            }
        }
        search(window, parent: nil, grandparent: nil, depth: 0)
        return found
    }
}
