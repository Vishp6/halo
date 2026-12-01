import AppKit
import ApplicationServices
import SQLite3

/// Shows other apps' notifications (Messages, calls, Mail, Discord...) in the
/// island, the way Alcove/NotchNook do it.
///
/// Primary: the Accessibility API. An AXObserver on the Notification Center
/// process (com.apple.notificationcenterui) wakes us only when its UI changes,
/// i.e. when a banner appears. We then read the banner's texts, app and
/// buttons once. Needs Accessibility permission.
///
/// Fallback: the usernoted database (needs Full Disk Access), watched with
/// FSEvents, so new rows are read only when the database changes.
///
/// Both are event-driven; nothing runs while no notifications arrive.
@MainActor
final class NotificationMonitor: ObservableObject {
    enum Source: String {
        case none = "Off"
        case accessibility = "Accessibility"
        case database = "Notification database"
    }

    @Published private(set) var accessibilityGranted = AXIsProcessTrusted()
    @Published private(set) var fullDiskAccess = false
    @Published private(set) var source: Source = .none

    private let model: IslandModel
    private let prefs: Preferences
    private var observer: AXObserver?
    private var ncApp: AXUIElement?
    private var ncPID: pid_t = 0
    private var scanScheduled = false
    private var primed = false
    private var dumpedTree = false
    private var recentKeys: [String: Date] = [:]
    private var handles: [UUID: BannerHandle] = [:]
    private var database: NotificationDatabaseWatcher?
    private var tokens: [NSObjectProtocol] = []

    private struct BannerHandle {
        var banner: AXUIElement?
        var accept: AXUIElement?
        var decline: AXUIElement?
    }

    nonisolated static let ncBundleID = "com.apple.notificationcenterui"

    init(model: IslandModel, prefs: Preferences) {
        self.model = model
        self.prefs = prefs
    }

    func start() {
        model.onNotificationAction = { [weak self] item, action in
            self?.perform(action, on: item)
        }

        // Posted when the Accessibility allow-list changes.
        tokens.append(DistributedNotificationCenter.default().addObserver(
            forName: NSNotification.Name("com.apple.accessibility.api"), object: nil, queue: .main
        ) { [weak self] _ in
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                MainActor.assumeIsolated { self?.reconfigure() }
            }
        })
        // Notification Center restarts after a crash or an update.
        tokens.append(NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didLaunchApplicationNotification, object: nil, queue: .main
        ) { [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            guard app?.bundleIdentifier == NotificationMonitor.ncBundleID else { return }
            MainActor.assumeIsolated {
                self?.stopAccessibility()
                self?.reconfigure()
            }
        })
        reconfigure()
    }

    /// Re-checks permissions and settings and picks the source.
    func reconfigure() {
        accessibilityGranted = AXIsProcessTrusted()
        fullDiskAccess = NotificationDatabaseWatcher.canRead()
        let wanted = prefs.notifyMessages || prefs.notifyCalls || prefs.notifyApps
        if wanted && accessibilityGranted {
            stopDatabase()
            startAccessibility()
        } else if wanted && fullDiskAccess {
            stopAccessibility()
            startDatabase()
        } else {
            stopAccessibility()
            stopDatabase()
        }
        let newSource: Source = observer != nil ? .accessibility : (database != nil ? .database : .none)
        if newSource != source {
            source = newSource
            AppLog.write("notifications: source=\(newSource.rawValue) ax=\(accessibilityGranted) fda=\(fullDiskAccess)")
        }
    }

    /// Shows the system prompt and opens the Accessibility pane.
    func requestAccessibility() {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
        NotificationMonitor.openPrivacyPane("Privacy_Accessibility")
    }

    func openFullDiskAccess() {
        NotificationMonitor.openPrivacyPane("Privacy_AllFiles")
    }

    static func openPrivacyPane(_ anchor: String) {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(anchor)") {
            NSWorkspace.shared.open(url)
        }
    }

    // MARK: Accessibility source

    private func startAccessibility() {
        guard observer == nil else { return }
        guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: NotificationMonitor.ncBundleID).first else {
            AppLog.write("notifications: Notification Center process not found")
            return
        }
        let pid = app.processIdentifier
        var created: AXObserver?
        guard AXObserverCreate(pid, notificationAXCallback, &created) == .success, let created else {
            AppLog.write("notifications: AXObserverCreate failed")
            return
        }
        let element = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(element, 0.5)
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        var added: [String] = []
        for name in ["AXWindowCreated", "AXCreated", "AXLayoutChanged", "AXUIElementDestroyed"] {
            if AXObserverAddNotification(created, element, name as CFString, refcon) == .success {
                added.append(name)
            }
        }
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(created), .defaultMode)
        observer = created
        ncApp = element
        ncPID = pid
        primed = false
        AppLog.write("notifications: observing Notification Center (\(added.joined(separator: ",")))")
        scan()
    }

    private func stopAccessibility() {
        if let observer {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .defaultMode)
        }
        observer = nil
        ncApp = nil
        ncPID = 0
    }

    /// Called from the AX callback. Coalesces bursts of UI events into one
    /// scan shortly after (a banner sliding in posts several events).
    func scheduleScan() {
        guard !scanScheduled else { return }
        scanScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
            MainActor.assumeIsolated {
                self?.scanScheduled = false
                self?.scan()
            }
        }
    }

    private func scan() {
        guard let app = ncApp else { return }
        var banners: [AXUIElement] = []
        for window in AX.children(app, attribute: kAXWindowsAttribute) {
            collectBanners(window, depth: 0, into: &banners)
        }
        if banners.isEmpty {
            if !dumpedTree, !AX.children(app, attribute: kAXWindowsAttribute).isEmpty {
                dumpedTree = true
                AppLog.write("notifications: no banner elements found; tree:\n\(AX.dump(app, depth: 0, maxDepth: 7))")
            }
            primed = true
            return
        }
        let parsed = banners.compactMap { parse($0) }
        // The first scan (and the open Notification Center list, which holds
        // many items) only marks things as seen, so old ones don't pop.
        let isList = parsed.count > 3
        let now = Date()
        recentKeys = recentKeys.filter { now.timeIntervalSince($0.value) < 300 }
        for (item, handle, key) in parsed {
            if recentKeys[key] != nil { continue }
            recentKeys[key] = now
            guard primed, !isList else { continue }
            deliver(item, handle: handle)
            if prefs.hideSystemBanners, item.kind != .call, let banner = handle.banner {
                AX.dismiss(banner)
            }
        }
        primed = true
    }

    private func collectBanners(_ element: AXUIElement, depth: Int, into result: inout [AXUIElement]) {
        let subrole = AX.string(element, kAXSubroleAttribute) ?? ""
        if subrole.contains("NotificationCenterBanner") || subrole.contains("NotificationCenterAlert")
            || subrole.contains("NotificationCenterNotification") {
            result.append(element)
            return
        }
        guard depth < 9 else { return }
        for child in AX.children(element, attribute: kAXChildrenAttribute) {
            collectBanners(child, depth: depth + 1, into: &result)
        }
    }

    private func parse(_ banner: AXUIElement) -> (IslandNotification, BannerHandle, String)? {
        var texts: [String] = []
        var imageNames: [String] = []
        var buttons: [(String, AXUIElement)] = []
        AX.walk(banner, maxDepth: 6) { element, role in
            switch role {
            case kAXStaticTextRole:
                if let value = AX.string(element, kAXValueAttribute) ?? AX.string(element, kAXDescriptionAttribute),
                   !value.isEmpty { texts.append(value) }
            case kAXImageRole:
                if let name = AX.string(element, kAXDescriptionAttribute), !name.isEmpty { imageNames.append(name) }
            case kAXButtonRole:
                let label = AX.string(element, kAXTitleAttribute) ?? AX.string(element, kAXDescriptionAttribute) ?? ""
                if !label.isEmpty { buttons.append((label, element)) }
            default:
                break
            }
        }
        let description = AX.string(banner, kAXDescriptionAttribute) ?? ""
        let descParts = description.components(separatedBy: ", ").filter { !$0.isEmpty }
        if texts.isEmpty { texts = Array(descParts.dropFirst()) }
        guard !texts.isEmpty else { return nil }

        // App name: banner description usually starts with it ("Messages, John, Hi").
        var appName = ""
        if let first = descParts.first, first != texts.first { appName = first }
        if appName.isEmpty, let image = imageNames.first { appName = image }
        let resolved = AppLookup.resolve(name: appName)

        let lower = buttons.map { ($0.0.lowercased(), $0.1) }
        let accept = lower.first { ["accept", "answer"].contains($0.0) }?.1
        let decline = lower.first { $0.0 == "decline" }?.1
        let isCall = accept != nil || ["FaceTime", "Phone"].contains(appName)
            || resolved.bundleID == "com.apple.FaceTime"
        let isMessage = appName == "Messages" || resolved.bundleID == "com.apple.MobileSMS"
        let kind: IslandNotificationKind = isCall ? .call : (isMessage ? .message : .app)

        let title = texts[0]
        let body = texts.dropFirst().joined(separator: " · ")
        let item = IslandNotification(kind: kind, appName: appName.isEmpty ? "Notification" : appName,
                                      bundleID: resolved.bundleID, title: title, body: body,
                                      icon: resolved.icon, canAnswer: accept != nil && decline != nil)
        let handle = BannerHandle(banner: banner, accept: accept, decline: decline)
        return (item, handle, "\(appName)|\(title)|\(body)")
    }

    // MARK: Database source

    private func startDatabase() {
        guard database == nil else { return }
        let watcher = NotificationDatabaseWatcher { [weak self] record in
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.handle(record) }
            }
        }
        if watcher.start() {
            database = watcher
        }
    }

    private func stopDatabase() {
        database?.stop()
        database = nil
    }

    private func handle(_ record: NotificationRecord) {
        let resolved = AppLookup.resolve(bundleID: record.bundleID)
        let kind: IslandNotificationKind
        switch record.bundleID {
        case "com.apple.MobileSMS": kind = .message
        case "com.apple.FaceTime", "com.apple.TelephonyUtilities", "com.apple.InCallService": kind = .call
        default: kind = .app
        }
        let title = record.title.isEmpty ? resolved.name : record.title
        let body = [record.subtitle, record.body].filter { !$0.isEmpty }.joined(separator: " · ")
        let item = IslandNotification(kind: kind, appName: resolved.name, bundleID: record.bundleID,
                                      title: title, body: body, icon: resolved.icon)
        deliver(item, handle: BannerHandle())
    }

    // MARK: Delivery and actions

    private func deliver(_ original: IslandNotification, handle: BannerHandle) {
        switch original.kind {
        case .message: guard prefs.notifyMessages else { return }
        case .call: guard prefs.notifyCalls else { return }
        case .app: guard prefs.notifyApps else { return }
        }
        var item = original
        if !prefs.notificationPreviews && item.kind != .call {
            item.body = item.kind == .message ? "New message" : "New notification"
        }
        handles = handles.filter { id, _ in model.notification?.id == id }
        handles[item.id] = handle
        AppLog.write("notifications: \(item.kind) from \(item.appName)")
        model.showNotification(item)
        model.post(LiveActivity(symbol: item.kind == .call ? "phone.fill" : (item.kind == .message ? "message.fill" : "bell.fill"),
                                tint: item.kind == .call ? .green : .blue,
                                title: item.title, subtitle: item.body.isEmpty ? item.appName : item.body,
                                artwork: item.icon),
                   showPop: false)
    }

    private func perform(_ action: IslandNotificationAction, on item: IslandNotification) {
        let handle = handles.removeValue(forKey: item.id)
        switch action {
        case .accept:
            if let button = handle?.accept, AX.press(button) { return }
        case .decline:
            if let button = handle?.decline, AX.press(button) { return }
            return
        case .open:
            // Pressing the banner opens the exact conversation, like clicking it.
            if let banner = handle?.banner, AX.press(banner) { return }
        }
        let bundleID = item.bundleID ?? (item.kind == .call ? "com.apple.FaceTime" : nil)
        if let bundleID, let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
            NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
        }
    }
}

/// AX callback (runs on the main run loop, where the source was added).
private func notificationAXCallback(_ observer: AXObserver, _ element: AXUIElement,
                                    _ name: CFString, _ refcon: UnsafeMutableRawPointer?) {
    guard let refcon else { return }
    let monitor = Unmanaged<NotificationMonitor>.fromOpaque(refcon).takeUnretainedValue()
    MainActor.assumeIsolated {
        monitor.scheduleScan()
    }
}

// MARK: - AX helpers

enum AX {
    static func value(_ element: AXUIElement, _ attribute: String) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else { return nil }
        return value
    }

    static func string(_ element: AXUIElement, _ attribute: String) -> String? {
        value(element, attribute) as? String
    }

    static func children(_ element: AXUIElement, attribute: String) -> [AXUIElement] {
        (value(element, attribute) as? [AXUIElement]) ?? []
    }

    static func walk(_ element: AXUIElement, depth: Int = 0, maxDepth: Int,
                     _ visit: (AXUIElement, String) -> Void) {
        for child in children(element, attribute: kAXChildrenAttribute) {
            visit(child, string(child, kAXRoleAttribute) ?? "")
            if depth < maxDepth { walk(child, depth: depth + 1, maxDepth: maxDepth, visit) }
        }
    }

    @discardableResult
    static func press(_ element: AXUIElement) -> Bool {
        AXUIElementPerformAction(element, kAXPressAction as CFString) == .success
    }

    /// Closes a banner: its "Close" custom action, or a Close button inside it.
    static func dismiss(_ banner: AXUIElement) {
        var names: CFArray?
        if AXUIElementCopyActionNames(banner, &names) == .success, let list = names as? [String],
           let close = list.first(where: { $0.localizedCaseInsensitiveContains("close") }) {
            AXUIElementPerformAction(banner, close as CFString)
            return
        }
        var closeButton: AXUIElement?
        walk(banner, maxDepth: 4) { element, role in
            guard closeButton == nil, role == kAXButtonRole else { return }
            let label = string(element, kAXDescriptionAttribute) ?? string(element, kAXTitleAttribute) ?? ""
            if label.localizedCaseInsensitiveContains("close") { closeButton = element }
        }
        if let closeButton { press(closeButton) }
    }

    /// Small text dump of the tree for the log (role/subrole/description only,
    /// no message text), to help adapt to new macOS layouts.
    static func dump(_ element: AXUIElement, depth: Int, maxDepth: Int) -> String {
        var lines: [String] = []
        for child in children(element, attribute: depth == 0 ? kAXWindowsAttribute : kAXChildrenAttribute) {
            let role = string(child, kAXRoleAttribute) ?? "?"
            let subrole = string(child, kAXSubroleAttribute) ?? ""
            lines.append(String(repeating: "  ", count: depth) + "\(role) \(subrole)")
            if depth < maxDepth { lines.append(dump(child, depth: depth + 1, maxDepth: maxDepth)) }
        }
        return lines.filter { !$0.isEmpty }.joined(separator: "\n")
    }
}

// MARK: - App name / icon lookup

enum AppLookup {
    struct Result {
        var name: String
        var bundleID: String?
        var icon: NSImage?
    }

    @MainActor private static var cache: [String: Result] = [:]

    @MainActor
    static func resolve(name: String) -> Result {
        guard !name.isEmpty else { return Result(name: name) }
        if let hit = cache["n:" + name] { return hit }
        var url: URL?
        if let app = NSWorkspace.shared.runningApplications.first(where: { $0.localizedName == name }) {
            url = app.bundleURL
        } else {
            let home = FileManager.default.homeDirectoryForCurrentUser.path
            for dir in ["/Applications", "/System/Applications", "/System/Applications/Utilities", "\(home)/Applications"] {
                let candidate = URL(fileURLWithPath: "\(dir)/\(name).app")
                if FileManager.default.fileExists(atPath: candidate.path) { url = candidate; break }
            }
        }
        let result = Result(name: name, bundleID: url.flatMap { Bundle(url: $0)?.bundleIdentifier },
                            icon: url.map { NSWorkspace.shared.icon(forFile: $0.path) })
        cache["n:" + name] = result
        return result
    }

    @MainActor
    static func resolve(bundleID: String) -> Result {
        if let hit = cache["b:" + bundleID] { return hit }
        var result = Result(name: bundleID, bundleID: bundleID)
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
            result.name = FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")
            result.icon = NSWorkspace.shared.icon(forFile: url.path)
        }
        cache["b:" + bundleID] = result
        return result
    }
}

// MARK: - usernoted database fallback

struct NotificationRecord: Sendable {
    var bundleID: String
    var title: String
    var subtitle: String
    var body: String
}

/// Reads new rows from the usernoted database when FSEvents says its folder
/// changed. Needs Full Disk Access. Read-only.
final class NotificationDatabaseWatcher: @unchecked Sendable {
    static var folder: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Group Containers/group.com.apple.usernoted/db2", isDirectory: true)
    }
    static var path: String { folder.appendingPathComponent("db").path }

    private let queue = DispatchQueue(label: "com.vish.vishyislandpro.usernoted", qos: .utility)
    private let onRecord: @Sendable (NotificationRecord) -> Void
    private var stream: FSEventStreamRef?
    private var lastID: Int64 = 0

    init(onRecord: @escaping @Sendable (NotificationRecord) -> Void) {
        self.onRecord = onRecord
    }

    static func canRead() -> Bool {
        let fd = open(path, O_RDONLY)
        guard fd >= 0 else { return false }
        close(fd)
        return true
    }

    func start() -> Bool {
        guard NotificationDatabaseWatcher.canRead() else { return false }
        lastID = query(after: Int64.max).maxID   // just learn the current max
        var context = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(),
                                           retain: nil, release: nil, copyDescription: nil)
        let flags = UInt32(kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagNoDefer)
        guard let stream = FSEventStreamCreate(nil, usernotedFSEventsCallback, &context,
                                               [NotificationDatabaseWatcher.folder.path] as CFArray,
                                               FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
                                               0.3, flags) else { return false }
        FSEventStreamSetDispatchQueue(stream, queue)
        FSEventStreamStart(stream)
        self.stream = stream
        AppLog.write("notifications: watching usernoted database")
        return true
    }

    func stop() {
        guard let stream else { return }
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
        self.stream = nil
    }

    /// On `queue`.
    func databaseChanged() {
        let result = query(after: lastID)
        lastID = max(lastID, result.maxID)
        for record in result.records { onRecord(record) }
    }

    private func query(after id: Int64) -> (records: [NotificationRecord], maxID: Int64) {
        var db: OpaquePointer?
        let uri = "file:\(NotificationDatabaseWatcher.path)?mode=ro"
        guard sqlite3_open_v2(uri, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_URI, nil) == SQLITE_OK else {
            sqlite3_close(db)
            return ([], id == Int64.max ? 0 : id)
        }
        defer { sqlite3_close(db) }
        var maxID: Int64 = id == Int64.max ? 0 : id
        var statement: OpaquePointer?
        if id == Int64.max {
            if sqlite3_prepare_v2(db, "SELECT MAX(rec_id) FROM record", -1, &statement, nil) == SQLITE_OK,
               sqlite3_step(statement) == SQLITE_ROW {
                maxID = sqlite3_column_int64(statement, 0)
            }
            sqlite3_finalize(statement)
            return ([], maxID)
        }
        var records: [NotificationRecord] = []
        let sql = "SELECT r.rec_id, a.identifier, r.data FROM record r JOIN app a ON r.app_id = a.app_id WHERE r.rec_id > ? ORDER BY r.rec_id LIMIT 20"
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else { return ([], maxID) }
        defer { sqlite3_finalize(statement) }
        sqlite3_bind_int64(statement, 1, id)
        while sqlite3_step(statement) == SQLITE_ROW {
            let recID = sqlite3_column_int64(statement, 0)
            maxID = max(maxID, recID)
            let bundle = sqlite3_column_text(statement, 1).map { String(cString: $0) } ?? ""
            guard let bytes = sqlite3_column_blob(statement, 2) else { continue }
            let data = Data(bytes: bytes, count: Int(sqlite3_column_bytes(statement, 2)))
            guard let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
                  let request = plist["req"] as? [String: Any] else { continue }
            let app = (plist["app"] as? String) ?? bundle
            guard app != Bundle.main.bundleIdentifier else { continue }
            records.append(NotificationRecord(bundleID: app,
                                              title: request["titl"] as? String ?? "",
                                              subtitle: request["subt"] as? String ?? "",
                                              body: request["body"] as? String ?? ""))
        }
        return (records, maxID)
    }
}

private func usernotedFSEventsCallback(_ stream: ConstFSEventStreamRef, _ info: UnsafeMutableRawPointer?,
                                       _ count: Int, _ paths: UnsafeMutableRawPointer,
                                       _ flags: UnsafePointer<FSEventStreamEventFlags>,
                                       _ ids: UnsafePointer<FSEventStreamEventId>) {
    guard let info else { return }
    Unmanaged<NotificationDatabaseWatcher>.fromOpaque(info).takeUnretainedValue().databaseChanged()
}
