import AppKit
import ApplicationServices
import CoreServices
import SwiftUI

/// Posted by the island's Settings tab, the Settings window and the menu to
/// open the permissions setup window.
extension Notification.Name {
    static let showPermissionsSetup = Notification.Name("VishyIslandPro.showPermissionsSetup")
}

/// macOS doesn't let an installer pre-grant privacy permissions, so this is
/// the next best thing: one window on first launch (and whenever something is
/// missing) that lists every permission with a live status and a Grant button.
/// Grant shows the system prompt where macOS has one, or opens the exact
/// System Settings pane, then watches until it flips to allowed.
@MainActor
final class PermissionCenter: ObservableObject {
    enum Status: Equatable {
        case granted, missing, denied, unknown, optional
    }

    enum Item: String, CaseIterable, Identifiable {
        case accessibility, fullDiskAccess, automationMusic, automationMessages, messagesBanners, notificationsNone
        var id: String { rawValue }

        var title: String {
            switch self {
            case .accessibility: return "Accessibility"
            case .fullDiskAccess: return "Full Disk Access"
            case .automationMusic: return "Automation: Music"
            case .automationMessages: return "Automation: Messages"
            case .messagesBanners: return "Messages: uncheck Desktop"
            case .notificationsNone: return "Other apps' banners off (optional)"
            }
        }

        var detail: String {
            switch self {
            case .accessibility:
                return "Clean Keyboard, call Accept/Decline, closing macOS banners, playing catalog songs."
            case .fullDiskAccess:
                return "Reads notifications from macOS's notification database, so they show in the island even with banners off."
            case .automationMusic:
                return "Now playing, Up Next, playlists and song search in Music."
            case .automationMessages:
                return "Sends the replies you type in a notification card."
            case .messagesBanners:
                return "Stops texts flashing a macOS banner on the side. Open › uncheck Desktop, keep Notification Centre on. Texts still reach the island (read straight from Messages). macOS doesn't let apps change this themselves."
            case .notificationsNone:
                return "In Notifications, uncheck Desktop for each app (keep Notification Centre on) so only the island pops up."
            }
        }

        var symbol: String {
            switch self {
            case .accessibility: return "accessibility"
            case .fullDiskAccess: return "externaldrive.fill"
            case .automationMusic: return "music.note"
            case .automationMessages: return "message.fill"
            case .messagesBanners: return "bell.slash.fill"
            case .notificationsNone: return "app.badge"
            }
        }

        var bundleID: String? {
            switch self {
            case .automationMusic: return "com.apple.Music"
            case .automationMessages: return "com.apple.MobileSMS"
            default: return nil
            }
        }

        var required: Bool { self != .notificationsNone }
    }

    @Published private(set) var status: [Item: Status] = [:]
    @Published private(set) var current: Item?
    @Published private(set) var walking = false
    @Published var showAtLaunch: Bool {
        didSet { UserDefaults.standard.set(showAtLaunch, forKey: "setupShowAtLaunch") }
    }

    var onChange: (() -> Void)?
    private var poll: Timer?
    private var skip = false
    private var cancelled = false
    private let aeQueue = DispatchQueue(label: "com.vish.vishyislandpro.automation", qos: .userInitiated)

    init() {
        showAtLaunch = UserDefaults.standard.object(forKey: "setupShowAtLaunch") as? Bool ?? true
        for item in Item.allCases { status[item] = item.required ? .unknown : .optional }
    }

    var allGranted: Bool {
        Item.allCases.filter(\.required).allSatisfy { status[$0] == .granted }
    }

    /// Something we know is missing (Automation for an app that isn't running
    /// can't be checked, and doesn't count).
    var knownMissing: Bool {
        Item.allCases.filter(\.required).contains { [.missing, .denied].contains(status[$0]) }
    }

    func refresh() {
        set(.accessibility, AXIsProcessTrusted() ? .granted : .missing)
        set(.fullDiskAccess, NotificationDatabaseWatcher.canRead() ? .granted : .missing)
        set(.messagesBanners, PermissionCenter.messagesBannerStatus())
        for item in [Item.automationMusic, .automationMessages] {
            guard let bundleID = item.bundleID else { continue }
            aeQueue.async { [weak self] in
                let value = PermissionCenter.automationStatus(bundleID, ask: false)
                DispatchQueue.main.async { MainActor.assumeIsolated { self?.set(item, value) } }
            }
        }
    }

    private func set(_ item: Item, _ value: Status) {
        guard status[item] != value else { return }
        let wasGranted = status[item] == .granted
        status[item] = value
        if value == .granted || wasGranted { onChange?() }
        if value == .granted { AppLog.write("setup: \(item.rawValue) granted") }
    }

    /// Watches the statuses once a second while the window is open.
    func startPolling() {
        refresh()
        guard poll == nil else { return }
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        timer.tolerance = 0.3
        RunLoop.main.add(timer, forMode: .common)
        poll = timer
    }

    func stopPolling() {
        poll?.invalidate()
        poll = nil
        skip = true
        cancelled = true
    }

    // MARK: Granting

    func grant(_ item: Item) {
        AppLog.write("setup: grant \(item.rawValue)")
        switch item {
        case .accessibility:
            let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
            if !AXIsProcessTrustedWithOptions(options) {
                PermissionCenter.openPane("x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")
            }
        case .fullDiskAccess:
            // No system prompt exists for this one; touching the file makes
            // the app show up in the list, then the pane opens.
            _ = NotificationDatabaseWatcher.canRead()
            PermissionCenter.openPane("x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")
        case .automationMusic, .automationMessages:
            guard let bundleID = item.bundleID else { return }
            launchQuietly(bundleID) { [weak self] in
                self?.aeQueue.async {
                    // Shows "Vishy Island Pro wants to control …" the first time.
                    let value = PermissionCenter.automationStatus(bundleID, ask: true)
                    DispatchQueue.main.async {
                        MainActor.assumeIsolated {
                            self?.set(item, value)
                            if value == .denied {
                                PermissionCenter.openPane("x-apple.systempreferences:com.apple.preference.security?Privacy_Automation")
                            }
                        }
                    }
                }
            }
        case .messagesBanners:
            PermissionCenter.openMessagesNotifications()
        case .notificationsNone:
            PermissionCenter.openPane("x-apple.systempreferences:com.apple.Notifications-Settings.extension")
        }
    }

    /// Opens System Settings › Notifications › Messages (the general
    /// Notifications pane on systems that ignore the app id).
    static func openMessagesNotifications() {
        openPane("x-apple.systempreferences:com.apple.Notifications-Settings.extension?id=com.apple.MobileSMS")
    }

    /// Whether Messages still draws Desktop banners. Per-app settings live in
    /// group.com.apple.usernoted.plist (macOS 26+; com.apple.ncprefs before):
    /// flags bit 3 = Temporary banners, bit 4 = Persistent alerts (both clear
    /// when Desktop is unchecked), bit 25 = notifications allowed. Best
    /// effort: not a public API, so anything unexpected reads as "unknown".
    nonisolated static func messagesBannerStatus() -> Status {
        var apps: [[String: Any]]?
        let group = (NSHomeDirectory() as NSString).appendingPathComponent(
            "Library/Group Containers/group.com.apple.usernoted/Library/Preferences/group.com.apple.usernoted.plist")
        if let data = FileManager.default.contents(atPath: group),
           let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] {
            apps = plist["apps"] as? [[String: Any]]
        }
        if apps == nil {
            let domain = "com.apple.ncprefs" as CFString
            CFPreferencesAppSynchronize(domain)
            apps = CFPreferencesCopyAppValue("apps" as CFString, domain) as? [[String: Any]]
        }
        guard let entry = apps?.first(where: { ($0["bundle-id"] as? String) == "com.apple.MobileSMS" }),
              let flags = (entry["flags"] as? NSNumber)?.intValue else { return .unknown }
        if (flags >> 25) & 1 == 0 { return .denied }          // notifications off: the island can't see texts either
        return flags & ((1 << 3) | (1 << 4)) == 0 ? .granted : .missing
    }

    /// Walks through every missing permission in order, waiting for each to
    /// turn green (or Skip, or 2 minutes) before the next.
    func grantAll() {
        guard !walking else { return }
        walking = true
        skip = false
        cancelled = false
        startPolling()
        Task { @MainActor in
            for item in Item.allCases where item.required {
                refresh()
                try? await Task.sleep(nanoseconds: 300_000_000)
                if cancelled { break }
                guard status[item] != .granted else { continue }
                // Can't read Messages' style here: leave its Open button for later.
                if item == .messagesBanners && status[item] == .unknown { continue }
                current = item
                skip = false
                grant(item)
                let start = Date()
                while status[item] != .granted, !skip, Date().timeIntervalSince(start) < 120 {
                    try? await Task.sleep(nanoseconds: 500_000_000)
                }
            }
            current = nil
            walking = false
            if allGranted {
                AppLog.write("setup: all permissions granted")
                if #available(macOS 14.0, *) { NSApp.activate() } else { NSApp.activate(ignoringOtherApps: true) }
            }
        }
    }

    func skipCurrent() { skip = true }

    private func launchQuietly(_ bundleID: String, then: @escaping @MainActor () -> Void) {
        if !NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).isEmpty {
            then()
            return
        }
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { return }
        let config = NSWorkspace.OpenConfiguration()
        config.activates = false
        config.hides = true
        NSWorkspace.shared.openApplication(at: url, configuration: config) { _, _ in
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                MainActor.assumeIsolated { then() }
            }
        }
    }

    nonisolated static func automationStatus(_ bundleID: String, ask: Bool) -> Status {
        let target = NSAppleEventDescriptor(bundleIdentifier: bundleID)
        let result = AEDeterminePermissionToAutomateTarget(target.aeDesc, typeWildCard, typeWildCard, ask)
        switch result {
        case noErr: return .granted
        case OSStatus(errAEEventNotPermitted): return .denied
        case OSStatus(errAEEventWouldRequireUserConsent): return .missing
        default: return .unknown   // procNotFound: the app isn't running
        }
    }

    static func openPane(_ string: String) {
        if let url = URL(string: string) { NSWorkspace.shared.open(url) }
    }
}

@MainActor
struct PermissionsSetupView: View {
    @ObservedObject var center: PermissionCenter
    var close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .frame(width: 48, height: 48)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Set up Vishy Island Pro")
                        .font(.title2.weight(.semibold))
                    Text("macOS asks for each permission separately. Click Grant all and approve each one; rows turn green as you go.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            VStack(spacing: 0) {
                ForEach(PermissionCenter.Item.allCases) { item in
                    row(item)
                    if item != PermissionCenter.Item.allCases.last { Divider() }
                }
            }
            .background(RoundedRectangle(cornerRadius: 10).fill(Color(nsColor: .controlBackgroundColor)))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.primary.opacity(0.08)))

            if center.status[.messagesBanners] != .granted {
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: "exclamationmark.bubble.fill")
                        .font(.system(size: 18))
                        .foregroundStyle(.orange)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Want texts only in the island?")
                            .font(.callout.weight(.semibold))
                        Text("The island closes Messages' side banner the instant it appears, but macOS still draws it for a split second first. Unchecking Desktop for Messages (System Settings › Notifications › Messages) is the only way to stop it completely. Texts keep arriving in the island: it reads them straight from Messages.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        Button("Open Messages notification settings") { PermissionCenter.openMessagesNotifications() }
                            .controlSize(.small)
                    }
                }
                .padding(10)
                .background(RoundedRectangle(cornerRadius: 10).fill(Color.orange.opacity(0.10)))
            }

            Text("Full Disk Access and Accessibility are switched on in System Settings: find Vishy Island Pro in the list (or add it with +) and turn it on. If the app was rebuilt by hand, turn it off and on again.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            HStack {
                Toggle("Show at launch when something is missing", isOn: $center.showAtLaunch)
                    .toggleStyle(.checkbox)
                    .font(.caption)
                Spacer()
                if center.walking {
                    Button("Skip") { center.skipCurrent() }
                }
                Button(center.allGranted ? "Done" : "Later") { close() }
                Button(center.walking ? "Granting…" : "Grant all") { center.grantAll() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(center.walking || center.allGranted)
            }
        }
        .padding(20)
        .frame(width: 520)
    }

    private func row(_ item: PermissionCenter.Item) -> some View {
        let status = center.status[item] ?? .unknown
        return HStack(alignment: .center, spacing: 12) {
            Image(systemName: item.symbol)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Color.accentColor)
                .frame(width: 26)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.title).font(.body.weight(.medium))
                Text(item.detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            if item == .messagesBanners && status == .missing && center.current != item {
                Text("Desktop on").font(.caption.weight(.semibold)).foregroundStyle(.orange)
            } else if item == .messagesBanners && status == .denied {
                Text("Notifications off").font(.caption.weight(.semibold)).foregroundStyle(.red)
            } else {
                badge(status, active: center.current == item)
            }
            if status != .granted {
                Button([.notificationsNone, .messagesBanners].contains(item) ? "Open" : "Grant") { center.grant(item) }
                    .controlSize(.small)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(center.current == item ? Color.accentColor.opacity(0.08) : Color.clear)
    }

    @ViewBuilder
    private func badge(_ status: PermissionCenter.Status, active: Bool) -> some View {
        switch status {
        case .granted:
            Label("Allowed", systemImage: "checkmark.circle.fill")
                .labelStyle(.iconOnly).foregroundStyle(.green).font(.title3)
        case .denied:
            Text("Denied").font(.caption.weight(.semibold)).foregroundStyle(.red)
        case .missing:
            if active { ProgressView().controlSize(.small) } else {
                Text("Needed").font(.caption.weight(.semibold)).foregroundStyle(.orange)
            }
        case .unknown:
            if active { ProgressView().controlSize(.small) } else {
                Text("Not checked").font(.caption).foregroundStyle(.secondary)
            }
        case .optional:
            Text("Optional").font(.caption).foregroundStyle(.secondary)
        }
    }
}

@MainActor
final class PermissionsSetupController: NSObject, NSWindowDelegate {
    let center = PermissionCenter()
    private var window: NSWindow?

    func show() {
        center.startPolling()
        if window == nil {
            let view = PermissionsSetupView(center: center) { [weak self] in self?.window?.close() }
            let window = NSWindow(contentViewController: NSHostingController(rootView: view))
            window.title = "Vishy Island Pro Setup"
            window.styleMask = [.titled, .closable]
            window.isReleasedWhenClosed = false
            window.delegate = self
            window.center()
            self.window = window
        }
        if #available(macOS 14.0, *) { NSApp.activate() } else { NSApp.activate(ignoringOtherApps: true) }
        window?.makeKeyAndOrderFront(nil)
    }

    /// First launch, or a permission we can see is missing.
    func showIfNeeded() {
        let firstLaunch = !UserDefaults.standard.bool(forKey: "setupSeen")
        UserDefaults.standard.set(true, forKey: "setupSeen")
        center.refresh()
        // Automation checks finish on a background queue; look a moment later.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                if firstLaunch || (self.center.showAtLaunch && self.center.knownMissing) {
                    AppLog.write("setup: showing (first=\(firstLaunch) missing=\(self.center.knownMissing))")
                    self.show()
                }
            }
        }
    }

    func windowWillClose(_ notification: Notification) {
        center.stopPolling()
    }
}
