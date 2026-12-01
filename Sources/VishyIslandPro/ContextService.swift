import AppKit
import Combine

/// Adapts the island to the frontmost app (music, slides, coding, calls,
/// browsers). App switches are event-driven via NSWorkspace; a slow detail
/// refresh runs only while a slideshow or call app is in front, so idle CPU
/// stays near zero.
@MainActor
final class ContextService: ObservableObject {
    enum Kind: String, CaseIterable, Identifiable {
        case music, slides, code, call, browser
        var id: String { rawValue }
        var title: String {
            switch self {
            case .music: return "Music & Spotify"
            case .slides: return "Keynote & PowerPoint"
            case .code: return "Xcode & VS Code"
            case .call: return "Zoom, Teams & FaceTime"
            case .browser: return "Safari & Chrome"
            }
        }
        var symbol: String {
            switch self {
            case .music: return "music.note"
            case .slides: return "rectangle.on.rectangle"
            case .code: return "chevron.left.forwardslash.chevron.right"
            case .call: return "video.fill"
            case .browser: return "safari.fill"
            }
        }
        var bundleIDs: [String] {
            switch self {
            case .music: return ["com.apple.Music", "com.spotify.client"]
            case .slides: return ["com.apple.iWork.Keynote", "com.microsoft.Powerpoint", "com.microsoft.PowerPoint"]
            case .code: return ["com.apple.dt.Xcode", "com.microsoft.VSCode", "com.todesktop.230313mzl4w4u92", "com.apple.dt.Playgrounds"]
            case .call: return ["us.zoom.xos", "com.microsoft.teams2", "com.microsoft.teams", "com.apple.FaceTime", "com.apple.TelephonyUtilities"]
            case .browser: return ["com.apple.Safari", "com.google.Chrome", "company.thebrowser.Browser", "com.brave.Browser", "com.apple.SafariTechnologyPreview"]
            }
        }
    }

    @Published private(set) var kind: Kind?
    @Published private(set) var appName: String?
    @Published private(set) var bundleID: String?
    @Published var slideNumber: Int?
    @Published var slideCount: Int?
    @Published var slideElapsed: TimeInterval = 0
    @Published var callMuted: Bool?
    @Published var callCamera: Bool?
    @Published var hasContent = false

    private var token: NSObjectProtocol?
    private var detail: AnyCancellable?
    private var slideStart: Date?
    private var lastKey: String?
    private var enabled: () -> Bool = { true }
    private var kindEnabled: (Kind) -> Bool = { _ in true }

    func start(enabled: @escaping () -> Bool, kindEnabled: @escaping (Kind) -> Bool) {
        self.enabled = enabled
        self.kindEnabled = kindEnabled
        guard token == nil else { return }
        token = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            MainActor.assumeIsolated { self?.apply(app ?? NSWorkspace.shared.frontmostApplication) }
        }
        apply(NSWorkspace.shared.frontmostApplication)
        AppLog.write("context: watching the frontmost app")
    }

    func stop() {
        if let token { NSWorkspace.shared.notificationCenter.removeObserver(token) }
        token = nil
        stopDetail()
        kind = nil
        hasContent = false
    }

    func reapply() { apply(NSWorkspace.shared.frontmostApplication) }

    private func apply(_ app: NSRunningApplication?) {
        let bundle = app?.bundleIdentifier ?? ""
        let name = app?.localizedName ?? ""
        let next = Kind.allCases.first { kind in
            kindEnabled(kind) && kind.bundleIDs.contains(bundle)
        }
        let key = "\(bundle)|\(next?.rawValue ?? "off")|\(enabled())"
        appName = name.isEmpty ? nil : name
        bundleID = bundle.isEmpty ? nil : bundle
        if !enabled() || next == nil {
            if kind != nil { AppLog.write("context: none") }
            kind = nil
            hasContent = false
            stopDetail()
            lastKey = key
            return
        }
        if key != lastKey {
            AppLog.write("context: \(next!.rawValue) (\(name))")
            slideStart = (next == .slides) ? Date() : nil
            slideNumber = nil
            slideCount = nil
            slideElapsed = 0
            callMuted = nil
            callCamera = nil
        }
        lastKey = key
        kind = next
        hasContent = (next != .music) // music already has its own compact view
        if next == .slides || next == .call {
            startDetail()
            refreshDetail()
        } else {
            stopDetail()
        }
    }

    private func startDetail() {
        guard detail == nil else { return }
        detail = Timer.publish(every: 2.0, tolerance: 0.5, on: .main, in: .common)
            .autoconnect()
            .sink { [weak self] _ in self?.refreshDetail() }
    }

    private func stopDetail() { detail = nil }

    private func refreshDetail() {
        guard let kind else { return }
        switch kind {
        case .slides:
            if let start = slideStart { slideElapsed = Date().timeIntervalSince(start) }
            fetchSlides()
        case .call:
            fetchCallState()
        default:
            break
        }
    }

    private func fetchSlides() {
        let bundle = bundleID ?? ""
        let script: String
        if bundle.contains("Keynote") || bundle == "com.apple.iWork.Keynote" {
            script = """
            tell application "Keynote"
                if not (exists front document) then return ""
                tell front document
                    try
                        if playing then
                            return (slide number of current slide as text) & " " & (count of slides as text)
                        end if
                    end try
                    return (slide number of current slide as text) & " " & (count of slides as text)
                end tell
            end tell
            """
        } else {
            script = """
            tell application "Microsoft PowerPoint"
                if not (exists active presentation) then return ""
                try
                    set n to slide index of slide of slide show view of slide show window 1
                    set t to count of slides of active presentation
                    return (n as text) & " " & (t as text)
                on error
                    try
                        set n to slide index of slide view of document window 1
                        set t to count of slides of active presentation
                        return (n as text) & " " & (t as text)
                    end try
                end try
            end tell
            """
        }
        DispatchQueue.global(qos: .utility).async { [weak self] in
            var error: NSDictionary?
            let output = NSAppleScript(source: script)?.executeAndReturnError(&error).stringValue ?? ""
            let parts = output.split(separator: " ").compactMap { Int($0) }
            DispatchQueue.main.async {
                if parts.count >= 2 {
                    self?.slideNumber = parts[0]
                    self?.slideCount = parts[1]
                    self?.hasContent = true
                }
            }
        }
    }

    /// Mute / camera from the frontmost call app's menu (only while it's in front).
    private func fetchCallState() {
        let bundle = bundleID ?? ""
        let script: String
        if bundle.contains("zoom") || bundle == "us.zoom.xos" {
            script = """
            tell application "System Events"
                if not (exists process "zoom.us") then return ""
                tell process "zoom.us"
                    try
                        if exists menu item "Unmute Audio" of menu 1 of menu bar item "Meeting" of menu bar 1 then
                            return "muted"
                        else if exists menu item "Mute Audio" of menu 1 of menu bar item "Meeting" of menu bar 1 then
                            return "unmuted"
                        end if
                    end try
                end tell
            end tell
            """
        } else if bundle.lowercased().contains("teams") {
            script = """
            tell application "System Events"
                set p to first process whose bundle identifier contains "teams"
                tell p
                    try
                        if exists menu item "Unmute" of menu 1 of menu bar item "Call" of menu bar 1 then return "muted"
                        if exists menu item "Mute" of menu 1 of menu bar item "Call" of menu bar 1 then return "unmuted"
                    end try
                end tell
            end tell
            """
        } else {
            // FaceTime: we only know the hardware is in use, not mute state.
            return
        }
        DispatchQueue.global(qos: .utility).async { [weak self] in
            var error: NSDictionary?
            let output = (NSAppleScript(source: script)?.executeAndReturnError(&error).stringValue ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            DispatchQueue.main.async {
                if output == "muted" { self?.callMuted = true }
                else if output == "unmuted" { self?.callMuted = false }
            }
        }
    }
}
