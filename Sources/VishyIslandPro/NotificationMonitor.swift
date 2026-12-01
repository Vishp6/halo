import AppKit
import ApplicationServices
import SQLite3

/// Shows other apps' notifications (Messages, calls, Mail, Discord...) in the
/// island, the way Alcove/NotchNook do it.
///
/// Primary (when Full Disk Access is on): the usernoted database, watched with
/// FSEvents on the db + WAL. A notification is written there even when its
/// macOS banner style is "None", so the island can be the only thing that
/// pops up. Each app's banner style can be set to None in System Settings >
/// Notifications.
///
/// Accessibility (an AXObserver on com.apple.notificationcenterui) is the
/// fallback source without Full Disk Access, and when both are on it only
/// helps: it finds the banner's Accept/Decline/Reply buttons and closes
/// banners that still appear.
///
/// Both are event-driven; nothing runs while no notifications arrive.
@MainActor
final class NotificationMonitor: ObservableObject {
    enum Source: String {
        case none = "Off"
        case accessibility = "Accessibility"
        case database = "Notification database (Full Disk Access)"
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
    /// Texts straight from Messages' database (works with Desktop banners off).
    private var messagesWatcher: MessagesWatcher?
    /// Texts already shown (from any source), to show each one once.
    private var recentTexts: [(text: String, title: String, thread: String, id: UUID, date: Date)] = []
    private var tokens: [NSObjectProtocol] = []
    /// Banners seen through AX while the database is the source (for buttons and dismiss).
    private var assistBanners: [(key: String, title: String, handle: BannerHandle, date: Date)] = []
    /// Notification Center windows that existed before we started (widgets).
    private var knownWindows: [AXUIElement] = []
    private var newWindows: [AXUIElement] = []
    private let scriptQueue = DispatchQueue(label: "com.vish.vishyislandpro.messages", qos: .userInitiated)
    /// True while the database delivers and AX only assists.
    private var databasePrimary: Bool { database != nil }

    private struct BannerHandle {
        var banner: AXUIElement?
        var accept: AXUIElement?
        var decline: AXUIElement?
        var reply: AXUIElement?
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
        if wanted && fullDiskAccess {
            startDatabase()
        } else {
            stopDatabase()
        }
        if prefs.notifyMessages && fullDiskAccess && MessagesWatcher.canRead() {
            startMessagesWatcher()
        } else {
            messagesWatcher?.stop()
            messagesWatcher = nil
        }
        // AX delivers without the database, and assists (buttons, dismiss) with it.
        if wanted && accessibilityGranted {
            startAccessibility()
        } else {
            stopAccessibility()
        }
        let newSource: Source = database != nil ? .database : (observer != nil ? .accessibility : .none)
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
        knownWindows = AX.children(element, attribute: kAXWindowsAttribute)
        newWindows = []
        // 1.2 could move Notification Center's banner window off screen
        // (it's one shared full-screen window). Put it back.
        for window in knownWindows {
            if let frame = AX.frame(window), frame.minX <= -19000 {
                AX.setPosition(window, .zero)
                AppLog.write("notifications: moved Notification Center's banner window back on screen")
            }
        }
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
    /// AX callback entry: remembers windows Notification Center creates after
    /// start (banners), then scans.
    func axEvent(_ name: String, element: AXUIElement) {
        if name == "AXWindowCreated",
           !knownWindows.contains(where: { CFEqual($0, element) }),
           !newWindows.contains(where: { CFEqual($0, element) }) {
            newWindows.append(element)
            if newWindows.count > 8 { newWindows.removeFirst() }
        }
        scheduleScan()
    }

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
        let windows = AX.children(app, attribute: kAXWindowsAttribute)
        for window in windows {
            collectBanners(window, depth: 0, into: &banners)
        }
        // Newer macOS versions don't tag banners with a subrole. Banners are
        // drawn in a full-screen Notification Center window that is created
        // once and reused, so it may predate this app. Candidates: windows
        // opened after we started, or windows whose layer is above normal
        // (desktop widgets live far below, at desktop level). Widgets and
        // the open Notification Center list are skipped.
        newWindows = newWindows.filter { window in windows.contains { CFEqual($0, window) } }
        if banners.isEmpty {
            let hosts = AX.raisedWindowFrames(pid: ncPID)
            banners = windows.filter { window in
                guard !AX.isWidgetWindow(window) else { return false }
                if newWindows.contains(where: { CFEqual($0, window) }) { return true }
                guard let frame = AX.frame(window) else { return false }
                return hosts.contains { host in
                    abs(host.minX - frame.minX) < 2 && abs(host.minY - frame.minY) < 2
                        && abs(host.width - frame.width) < 2 && abs(host.height - frame.height) < 2
                }
            }
            .filter { !AX.looksLikeList($0) }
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
            // macOS writes a notification to its database only once the
            // banner is gone, so a visible banner is delivered from AX right
            // away; the database covers apps whose alert style is None.
            if item.kind == .message, let id = recentText(item.body, title: item.title, thread: item.replyTarget) {
                // Already in the island from chat.db: the banner only gives
                // the contact's name. It's closed below.
                model.updateNotificationTitle(item.title, for: id)
            } else if databasePrimary, let seen = recentlyDelivered(title: item.title), seen.source == "db" {
                attachAssist(key: key, title: item.title, handle: handle)
            } else {
                deliver(item, handle: handle)
            }
            if prefs.hideSystemBanners, item.kind != .call, let banner = handle.banner {
                // Close it at once, Messages included. Closing deletes the
                // banner's notification row, so a text's chat id comes from
                // Messages' own database instead (see MessagesChatLookup).
                let how = AX.dismiss(banner)
                AppLog.write("notifications: macOS banner closed via \(how.replacingOccurrences(of: "\n", with: " "))")
                if databasePrimary { database?.readSoon() }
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
        let replyButton = lower.first { $0.0 == "reply" }?.1
        let isCall = accept != nil || ["FaceTime", "Phone"].contains(appName)
            || resolved.bundleID == "com.apple.FaceTime"
        let isMessage = appName == "Messages" || resolved.bundleID == "com.apple.MobileSMS"
        let kind: IslandNotificationKind = isCall ? .call : (isMessage ? .message : .app)

        let title = texts[0]
        let body = texts.dropFirst().joined(separator: " · ")
        var item = IslandNotification(kind: kind, appName: appName.isEmpty ? "Notification" : appName,
                                      bundleID: resolved.bundleID, title: title, body: body,
                                      icon: resolved.icon, canAnswer: accept != nil && decline != nil)
        item.canReply = isMessage || replyButton != nil
        let handle = BannerHandle(banner: banner, accept: accept, decline: decline, reply: replyButton)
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

    private func startMessagesWatcher() {
        guard messagesWatcher == nil else { return }
        let watcher = MessagesWatcher { [weak self] text in
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.handleText(text) }
            }
        }
        if watcher.start() { messagesWatcher = watcher }
    }

    /// A new text from chat.db: show it right away (the banner, if Messages
    /// still draws one, and the notification row are matched to it later).
    private func handleText(_ text: IncomingText) {
        if let id = recentText(text.text, title: text.sender, thread: text.chatGUID) {
            // Its banner got here first: just give it the chat id.
            model.setReplyTarget(text.chatGUID, for: id)
            return
        }
        // Reading that chat in Messages: macOS doesn't alert either.
        if NSWorkspace.shared.frontmostApplication?.bundleIdentifier == "com.apple.MobileSMS" { return }
        let resolved = AppLookup.resolve(bundleID: "com.apple.MobileSMS")
        let title = text.isGroup ? (text.chatName ?? text.sender) : text.sender
        let body = text.isGroup ? "\(text.sender): \(text.text)" : text.text
        var item = IslandNotification(kind: .message, appName: resolved.name, bundleID: "com.apple.MobileSMS",
                                      title: title, body: body, icon: resolved.icon)
        item.source = "chatdb"
        item.replyTarget = text.chatGUID
        // The banner / notification row for it (if any) only add buttons.
        item.canReply = true
        rememberText(MessagesChatLookup.normalize(text.text), title: title, thread: text.chatGUID, id: item.id)
        AppLog.write("messages: new text (row \(text.rowID))")
        deliver(item, handle: BannerHandle())
    }

    /// The island notification already showing this text (from any source).
    private func recentText(_ body: String, title: String? = nil, thread: String? = nil) -> UUID? {
        let now = Date()
        recentTexts = recentTexts.filter { now.timeIntervalSince($0.date) < 30 }
        let wanted = MessagesChatLookup.normalize(body)
        if let thread, !thread.isEmpty, let hit = recentTexts.last(where: { $0.thread == thread }) {
            return hit.id
        }
        if !wanted.isEmpty, let hit = recentTexts.last(where: { entry in
            !entry.text.isEmpty && (entry.text == wanted || wanted.hasSuffix(entry.text)
                || wanted.hasPrefix(entry.text) || entry.text.hasPrefix(wanted)
                || wanted.contains(entry.text) || entry.text.contains(wanted))
        }) { return hit.id }
        if let title, !title.isEmpty, wanted.isEmpty, let hit = recentTexts.last(where: { $0.title == title }) {
            return hit.id
        }
        return nil
    }

    private func rememberText(_ text: String, title: String, thread: String, id: UUID) {
        recentTexts.append((text, title, thread, id, Date()))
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
        var item = IslandNotification(kind: kind, appName: resolved.name, bundleID: record.bundleID,
                                      title: title, body: body, icon: resolved.icon)
        item.source = "db"
        if kind == .message {
            item.replyTarget = record.thread.isEmpty ? nil : record.thread
            item.canReply = true
        }
        // A text already shown (from chat.db or its banner): only fill in
        // the name and chat id.
        if kind == .message,
           let id = recentText(record.body.isEmpty ? body : record.body, title: title, thread: record.thread) {
            if let target = item.replyTarget { model.setReplyTarget(target, for: id) }
            if !record.title.isEmpty { model.updateNotificationTitle(record.title, for: id) }
            return
        }
        // Don't pop a text while Messages is already frontmost (macOS
        // wouldn't show a banner either). Still recorded above if we had a match.
        if kind == .message,
           NSWorkspace.shared.frontmostApplication?.bundleIdentifier == "com.apple.MobileSMS" {
            return
        }
        // A banner AX already saw for this notification (calls: Accept/Decline).
        let now = Date()
        assistBanners = assistBanners.filter { now.timeIntervalSince($0.date) < 10 }
        var handle = BannerHandle()
        if let index = assistBanners.firstIndex(where: { $0.title == title }) {
            handle = assistBanners.remove(at: index).handle
            item.canAnswer = handle.accept != nil && handle.decline != nil
        }
        AppLog.write("notifications: db record \(record.bundleID) keys=\(record.keys) thread=\(record.thread.isEmpty ? "none" : "yes")")
        // Already shown from its banner: just hand over the chat id for replies.
        if let seen = recentlyDelivered(title: title), seen.source == "ax" {
            if let target = item.replyTarget { model.setReplyTarget(target, for: seen.id) }
            return
        }
        deliver(item, handle: handle)
    }

    private var delivered: [(title: String, id: UUID, source: String, date: Date)] = []

    private func recentlyDelivered(title: String) -> (id: UUID, source: String)? {
        let now = Date()
        delivered = delivered.filter { now.timeIntervalSince($0.date) < 90 }
        guard let hit = delivered.last(where: { $0.title == title }) else { return nil }
        return (hit.id, hit.source)
    }

    /// AX saw a banner while the database is the source: give its buttons to
    /// the matching island notification (now or when the row arrives).
    private func attachAssist(key: String, title: String, handle: BannerHandle) {
        if let current = model.notification, current.title == title, handles[current.id]?.banner == nil {
            handles[current.id] = handle
            return
        }
        assistBanners.append((key, title, handle, Date()))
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
        lookupBodies = lookupBodies.filter { id, _ in model.notification?.id == id }
        lookupBodies[item.id] = original.body
        if item.kind == .message, item.source != "chatdb" {
            rememberText(MessagesChatLookup.normalize(original.body), title: original.title,
                         thread: original.replyTarget ?? "", id: item.id)
        }
        if handle.reply != nil { item.canReply = true }
        delivered.append((original.title, item.id, item.source, Date()))
        AppLog.write("notifications: \(item.kind) from \(item.appName)")
        model.showNotification(item)
        LiveNoticeParser.ingest(item)
        if item.kind == .message, item.replyTarget == nil { resolveChat(for: item.id, body: original.body) }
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
        case .dismiss:
            if let banner = handle?.banner { AX.dismiss(banner) }
            return
        case .reply(let text):
            reply(text, to: item, handle: handle)
            return
        case .open:
            // Pressing the banner opens the exact conversation, like clicking it.
            if let banner = handle?.banner, AX.press(banner) { return }
            if item.kind == .message, let handleID = MessagesReply.handle(from: item.replyTarget),
               let url = URL(string: "sms:\(handleID)"), NSWorkspace.shared.open(url) { return }
        }
        openApp(item)
    }

    private func openApp(_ item: IslandNotification) {
        let bundleID = item.bundleID ?? (item.kind == .call ? "com.apple.FaceTime" : nil)
        if let bundleID, let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
            NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
        }
    }

    // MARK: Replies (Messages)

    /// 1. AppleScript to Messages (chat id / handle from the database row).
    /// 2. The banner's own Reply button via AX, typing the text into it.
    /// 3. Open Messages to the chat with the reply on the clipboard.
    private func reply(_ text: String, to item: IslandNotification, handle: BannerHandle?) {
        AppLog.write("notifications: reply (\(text.count) chars) target=\(item.replyTarget == nil ? "none" : "yes")")
        if let target = item.replyTarget {
            send(text, to: item, target: target, handle: handle)
            return
        }
        // No chat id yet: one more look in Messages' database.
        let body = lookupBodies[item.id] ?? item.body
        scriptQueue.async { [weak self] in
            let found = MessagesChatLookup.chatID(matching: body)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    if let found {
                        self.send(text, to: item, target: found, handle: handle)
                    } else {
                        self.replyFallback(text, to: item, handle: handle, reason: "no chat id")
                    }
                }
            }
        }
    }

    /// Finds the chat a just-shown text belongs to (in the background) and
    /// hands it to the island for replies.
    private var lookupBodies: [UUID: String] = [:]

    private func resolveChat(for id: UUID, body: String) {
        scriptQueue.async { [weak self] in
            var found = MessagesChatLookup.chatID(matching: body)
            if found == nil {
                // Messages may still be writing the row.
                Thread.sleep(forTimeInterval: 0.6)
                found = MessagesChatLookup.chatID(matching: body)
            }
            AppLog.write("notifications: chat lookup \(found == nil ? "found nothing" : "found the chat")")
            guard let found else { return }
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.model.setReplyTarget(found, for: id) }
            }
        }
    }

    private func send(_ text: String, to item: IslandNotification, target: String, handle: BannerHandle?) {
        let name = item.title
        scriptQueue.async { [weak self] in
            let result = MessagesReply.send(text, target: target)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    switch result {
                    case .sent(let how):
                        AppLog.write("notifications: reply sent via \(how)")
                        self.model.post(LiveActivity(symbol: "paperplane.fill", tint: .blue,
                                                     title: "Sent to \(name)", subtitle: text))
                    case .notAllowed:
                        AppLog.write("notifications: Automation for Messages not allowed")
                        self.model.post(LiveActivity(symbol: "lock.fill", tint: .orange,
                                                     title: "Allow Messages control",
                                                     subtitle: "Privacy & Security > Automation"))
                        NotificationMonitor.openPrivacyPane("Privacy_Automation")
                        self.replyFallback(text, to: item, handle: handle, reason: "automation denied", quiet: true)
                    case .failed(let message):
                        AppLog.write("notifications: reply AppleScript failed: \(message)")
                        self.replyFallback(text, to: item, handle: handle, reason: message)
                    }
                }
            }
        }
    }

    private func replyFallback(_ text: String, to item: IslandNotification, handle: BannerHandle?,
                               reason: String, quiet: Bool = false) {
        if let handle, AX.replyThroughBanner(handle.banner, button: handle.reply, text: text) {
            AppLog.write("notifications: reply sent through the banner (\(reason))")
            model.post(LiveActivity(symbol: "paperplane.fill", tint: .blue,
                                    title: "Sent to \(item.title)", subtitle: text))
            return
        }
        AppLog.write("notifications: reply fallback: open Messages (\(reason))")
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
        if let handleID = MessagesReply.handle(from: item.replyTarget),
           let url = URL(string: "sms:\(handleID)"), NSWorkspace.shared.open(url) {
        } else {
            openApp(item)
        }
        if !quiet {
            model.post(LiveActivity(symbol: "doc.on.clipboard", tint: .blue,
                                    title: "Reply copied", subtitle: "Paste it in Messages (⌘V)"))
        }
    }
}

/// AX callback (runs on the main run loop, where the source was added).
private func notificationAXCallback(_ observer: AXObserver, _ element: AXUIElement,
                                    _ name: CFString, _ refcon: UnsafeMutableRawPointer?) {
    guard let refcon else { return }
    let monitor = Unmanaged<NotificationMonitor>.fromOpaque(refcon).takeUnretainedValue()
    let notification = name as String
    MainActor.assumeIsolated {
        monitor.axEvent(notification, element: element)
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

    static func actions(_ element: AXUIElement) -> [String] {
        var names: CFArray?
        guard AXUIElementCopyActionNames(element, &names) == .success else { return [] }
        return (names as? [String]) ?? []
    }

    /// Closes a banner. Tries, in order: a Close/Clear/Dismiss custom action
    /// on the banner or anything inside it, a Close button, AXCancel, and as a
    /// last resort moves the banner's window off screen. Returns what worked.
    @discardableResult
    static func dismiss(_ banner: AXUIElement) -> String {
        let words = ["close", "clear", "dismiss"]
        var elements = [banner]
        walk(banner, maxDepth: 5) { element, _ in elements.append(element) }
        for element in elements {
            for name in actions(element) where words.contains(where: { name.localizedCaseInsensitiveContains($0) }) {
                if AXUIElementPerformAction(element, name as CFString) == .success { return "action \(name)" }
            }
        }
        for element in elements where string(element, kAXRoleAttribute) == kAXButtonRole {
            let label = (string(element, kAXDescriptionAttribute) ?? "") + (string(element, kAXTitleAttribute) ?? "")
            if words.contains(where: { label.localizedCaseInsensitiveContains($0) }), press(element) {
                return "button \(label)"
            }
        }
        for element in elements where actions(element).contains(kAXCancelAction) {
            if AXUIElementPerformAction(element, kAXCancelAction as CFString) == .success { return "AXCancel" }
        }
        // Never move the window: Notification Center draws every banner (and
        // its list) in one shared window, so moving it hides all of them.
        return "nothing (no close control found)"
    }

    static func frame(_ element: AXUIElement) -> CGRect? {
        guard let posRef = value(element, kAXPositionAttribute), let sizeRef = value(element, kAXSizeAttribute),
              CFGetTypeID(posRef) == AXValueGetTypeID(), CFGetTypeID(sizeRef) == AXValueGetTypeID() else { return nil }
        var point = CGPoint.zero
        var size = CGSize.zero
        guard AXValueGetValue(posRef as! AXValue, .cgPoint, &point),
              AXValueGetValue(sizeRef as! AXValue, .cgSize, &size) else { return nil }
        return CGRect(origin: point, size: size)
    }

    static func setPosition(_ window: AXUIElement, _ point: CGPoint) {
        var point = point
        if let value = AXValueCreate(.cgPoint, &point) {
            AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, value)
        }
    }

    /// Frames (top-left origin, like AX) of this process's windows above the
    /// normal window layer. Banners are at a raised layer; desktop widgets
    /// are far below normal. Needs no Screen Recording permission (only
    /// bounds and layer are read).
    static func raisedWindowFrames(pid: pid_t) -> [CGRect] {
        guard pid > 0, let list = CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [[String: Any]]
        else { return [] }
        return list.compactMap { info in
            guard (info[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value == pid,
                  let layer = (info[kCGWindowLayer as String] as? NSNumber)?.intValue, layer > 0,
                  let bounds = info[kCGWindowBounds as String] as? NSDictionary,
                  let rect = CGRect(dictionaryRepresentation: bounds as CFDictionary) else { return nil }
            return rect
        }
    }

    /// The opened Notification Center list (many items, scrollable) rather
    /// than a banner.
    static func looksLikeList(_ window: AXUIElement) -> Bool {
        var texts = 0
        var scrolls = false
        walk(window, maxDepth: 8) { _, role in
            if role == kAXStaticTextRole { texts += 1 }
            if role == kAXScrollAreaRole || role == kAXListRole || role == kAXOutlineRole || role == kAXTableRole {
                scrolls = true
            }
        }
        return scrolls || texts > 12
    }

    /// A desktop widget window (Notification Center hosts those too).
    static func isWidgetWindow(_ window: AXUIElement) -> Bool {
        var widget = false
        walk(window, maxDepth: 3) { element, _ in
            if widget { return }
            let id = string(element, "AXIdentifier") ?? ""
            let sub = string(element, kAXSubroleAttribute) ?? ""
            if id.localizedCaseInsensitiveContains("widget") || sub.localizedCaseInsensitiveContains("widget") {
                widget = true
            }
        }
        return widget
    }

    /// Presses the banner's Reply button, puts the text in the field that
    /// appears and confirms it. Best effort; returns false if anything is missing.
    static func replyThroughBanner(_ banner: AXUIElement?, button: AXUIElement?, text: String) -> Bool {
        guard let banner else { return false }
        if let button {
            press(button)
        } else if let name = actions(banner).first(where: { $0.localizedCaseInsensitiveContains("reply") }) {
            AXUIElementPerformAction(banner, name as CFString)
        } else {
            return false
        }
        // The reply field shows up right away; give it a moment.
        for _ in 0..<10 {
            var field: AXUIElement?
            walk(banner, maxDepth: 7) { element, role in
                if field == nil, role == kAXTextFieldRole || role == kAXTextAreaRole { field = element }
            }
            if let field {
                guard AXUIElementSetAttributeValue(field, kAXValueAttribute as CFString, text as CFString) == .success
                else { return false }
                if AXUIElementPerformAction(field, kAXConfirmAction as CFString) == .success { return true }
                var send: AXUIElement?
                walk(banner, maxDepth: 7) { element, role in
                    let label = (string(element, kAXDescriptionAttribute) ?? "") + (string(element, kAXTitleAttribute) ?? "")
                    if send == nil, role == kAXButtonRole, label.localizedCaseInsensitiveContains("send") { send = element }
                }
                if let send { return press(send) }
                return false
            }
            usleep(50_000)
        }
        return false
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
    /// Thread identifier (Messages: the chat id, e.g. "iMessage;-;+15551234567").
    var thread: String = ""
    /// Keys of the request plist, for the log (no content).
    var keys: String = ""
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
    private var seenUUIDs = Set<String>()

    init(onRecord: @escaping @Sendable (NotificationRecord) -> Void) {
        self.onRecord = onRecord
    }

    static func canRead() -> Bool {
        let fd = open(path, O_RDONLY)
        guard fd >= 0 else { return false }
        close(fd)
        return true
    }

    /// `--db-check` (launch with `open -n ... --args --db-check` so macOS
    /// applies the app's own Full Disk Access): logs whether the database is
    /// readable and the newest rows' app ids and times. No notification text.
    static func check() {
        var lines = ["db-check: readable=\(canRead())"]
        var db: OpaquePointer?
        if sqlite3_open_v2("file:\(path)?mode=ro", &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_URI, nil) == SQLITE_OK {
            var statement: OpaquePointer?
            let sql = "SELECT r.rec_id, a.identifier, r.delivered_date, r.data FROM record r JOIN app a ON r.app_id = a.app_id ORDER BY r.rec_id DESC LIMIT 6"
            if sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK {
                while sqlite3_step(statement) == SQLITE_ROW {
                    let id = sqlite3_column_int64(statement, 0)
                    let app = sqlite3_column_text(statement, 1).map { String(cString: $0) } ?? "?"
                    let date = Date(timeIntervalSinceReferenceDate: sqlite3_column_double(statement, 2))
                    var keys = "no data"
                    if let bytes = sqlite3_column_blob(statement, 3) {
                        let data = Data(bytes: bytes, count: Int(sqlite3_column_bytes(statement, 3)))
                        if let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] {
                            let req = (plist["req"] as? [String: Any])?.keys.sorted().joined(separator: ",") ?? "-"
                            keys = "root=\(plist.keys.sorted().joined(separator: ",")) req=\(req)"
                        } else {
                            keys = "not a plist (\(data.count) bytes)"
                        }
                    }
                    lines.append("db-check: rec \(id) \(app) \(ISO8601DateFormatter().string(from: date)) \(keys)")
                }
            } else {
                lines.append("db-check: query failed: \(String(cString: sqlite3_errmsg(db)))")
            }
            sqlite3_finalize(statement)
        } else {
            lines.append("db-check: open failed: \(String(cString: sqlite3_errmsg(db)))")
        }
        sqlite3_close(db)
        for line in lines { AppLog.write(line) }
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
                                               0.05, flags) else { return false }
        FSEventStreamSetDispatchQueue(stream, queue)
        FSEventStreamStart(stream)
        self.stream = stream
        // FSEvents doesn't report writes inside this protected container on
        // every macOS version; kqueue on the WAL and db files always does.
        queue.async { [weak self] in self?.watchFiles() }
        AppLog.write("notifications: watching usernoted database (last rec_id \(lastID))")
        return true
    }

    private var sources: [DispatchSourceFileSystemObject] = []

    /// On `queue`. Vnode watchers on db-wal and db (re-armed if usernoted
    /// replaces a file during a checkpoint).
    private func watchFiles() {
        sources.forEach { $0.cancel() }
        sources = []
        for name in ["db-wal", "db"] {
            let path = NotificationDatabaseWatcher.folder.appendingPathComponent(name).path
            let fd = open(path, O_EVTONLY)
            guard fd >= 0 else { continue }
            let source = DispatchSource.makeFileSystemObjectSource(
                fileDescriptor: fd, eventMask: [.write, .extend, .delete, .rename], queue: queue)
            source.setEventHandler { [weak self, weak source] in
                guard let self, let source else { return }
                let events = source.data
                if events.contains(.delete) || events.contains(.rename) {
                    self.queue.asyncAfter(deadline: .now() + 0.3) { [weak self] in
                        guard let self, self.stream != nil else { return }
                        self.watchFiles()
                    }
                }
                self.databaseChanged()
            }
            source.setCancelHandler { close(fd) }
            source.resume()
            sources.append(source)
        }
        AppLog.write("notifications: watching \(sources.count) database files")
        startStatCheck()
    }

    private var statTimer: DispatchSourceTimer?
    private var lastStamp: (size: off_t, sec: Int, nsec: Int) = (0, 0, 0)

    /// usernoted writes its WAL through mmap on some macOS versions, which
    /// raises neither FSEvents nor kqueue events. A stat() of the WAL (a few
    /// microseconds) every ~0.75 s catches those; the database is opened only
    /// when its size or mtime moved.
    private func startStatCheck() {
        guard statTimer == nil else { return }
        lastStamp = stamp()
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 0.75, repeating: 0.75, leeway: .milliseconds(250))
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            let now = self.stamp()
            guard now != self.lastStamp else { return }
            self.lastStamp = now
            self.databaseChanged()
        }
        timer.resume()
        statTimer = timer
    }

    private func stamp() -> (size: off_t, sec: Int, nsec: Int) {
        var info = stat()
        let path = NotificationDatabaseWatcher.folder.appendingPathComponent("db-wal").path
        guard stat(path, &info) == 0 else { return (0, 0, 0) }
        return (info.st_size, info.st_mtimespec.tv_sec, info.st_mtimespec.tv_nsec)
    }

    func stop() {
        queue.async { [weak self] in
            self?.sources.forEach { $0.cancel() }
            self?.sources = []
            self?.statTimer?.cancel()
            self?.statTimer = nil
        }
        guard let stream else { return }
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
        self.stream = nil
    }

    /// On `queue`.
    private var followUp = false

    private var eventCount = 0

    func databaseChanged() {
        eventCount += 1
        if eventCount <= 3 { AppLog.write("notifications: database changed (event \(eventCount))") }
        readNew()
        // usernoted sometimes writes the WAL before the row is committed:
        // look once more shortly after a burst.
        guard !followUp else { return }
        followUp = true
        queue.asyncAfter(deadline: .now() + 0.35) { [weak self] in
            self?.followUp = false
            self?.readNew()
        }
    }

    /// Read again in a moment and after the banner would have timed out.
    func readSoon() {
        for delay in [0.5, 1.2, 6.0, 9.0] {
            queue.asyncAfter(deadline: .now() + delay) { [weak self] in self?.readNew() }
        }
    }

    private func readNew() {
        let result = query(after: lastID)
        lastID = max(lastID, result.maxID)
        for record in result.records { onRecord(record) }
    }

    private var loggedError = false

    private func logOnce(_ message: String) {
        guard !loggedError else { return }
        loggedError = true
        AppLog.write("notifications: database: \(message)")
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
        let sql = "SELECT r.rec_id, a.identifier, r.data, r.delivered_date FROM record r JOIN app a ON r.app_id = a.app_id WHERE r.rec_id > ? ORDER BY r.rec_id LIMIT 20"
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else {
            logOnce(String(cString: sqlite3_errmsg(db)))
            return ([], maxID)
        }
        defer { sqlite3_finalize(statement) }
        sqlite3_bind_int64(statement, 1, id)
        while sqlite3_step(statement) == SQLITE_ROW {
            let recID = sqlite3_column_int64(statement, 0)
            maxID = max(maxID, recID)
            let bundle = sqlite3_column_text(statement, 1).map { String(cString: $0) } ?? ""
            guard let bytes = sqlite3_column_blob(statement, 2) else { continue }
            let data = Data(bytes: bytes, count: Int(sqlite3_column_bytes(statement, 2)))
            guard let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else {
                logOnce("record \(recID) data is not a plist (\(data.count) bytes)")
                continue
            }
            guard let request = plist["req"] as? [String: Any] else {
                logOnce("record \(recID) has no req; keys=\(plist.keys.sorted().joined(separator: ","))")
                continue
            }
            let app = (plist["app"] as? String) ?? bundle
            guard app != Bundle.main.bundleIdentifier else { continue }
            // usernoted re-inserts existing notifications under new ids (when
            // they're updated or read): only pop new, fresh ones, once each.
            let delivered = Date(timeIntervalSinceReferenceDate: sqlite3_column_double(statement, 3))
            let uuid = (plist["uuid"] as? Data)?.base64EncodedString() ?? (plist["uuid"] as? String) ?? "\(recID)"
            if seenUUIDs.contains(uuid) || Date().timeIntervalSince(delivered) > 30 { continue }
            seenUUIDs.insert(uuid)
            if seenUUIDs.count > 500 { seenUUIDs.removeAll() }
            records.append(NotificationRecord(bundleID: app,
                                              title: request["titl"] as? String ?? "",
                                              subtitle: request["subt"] as? String ?? "",
                                              body: request["body"] as? String ?? "",
                                              thread: (request["thre"] as? String) ?? (plist["thre"] as? String) ?? "",
                                              keys: request.keys.sorted().joined(separator: ",")))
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

// MARK: - Sending a Messages reply

enum MessagesReply {
    enum Result {
        case sent(String)
        case notAllowed
        case failed(String)
    }

    /// The phone number / email at the end of a chat id ("iMessage;-;+1555...").
    static func handle(from target: String?) -> String? {
        guard let target, !target.isEmpty else { return nil }
        let last = target.components(separatedBy: ";").last ?? target
        // Group chats ("chat1234...") have no single handle.
        if last.hasPrefix("chat") || last.isEmpty { return nil }
        return last
    }

    static func escape(_ text: String) -> String {
        text.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
    }

    /// The script: the chat by id first (works for groups too), then the
    /// handle as an iMessage participant, then as an SMS participant.
    static func script(_ text: String, target: String) -> String {
        let message = escape(text)
        let chat = escape(target)
        let buddy = escape(handle(from: target) ?? target)
        return """
        tell application "Messages"
            try
                send "\(message)" to chat id "\(chat)"
                return "chat id"
            end try
            try
                set svc to 1st account whose service type = iMessage
                send "\(message)" to participant "\(buddy)" of svc
                return "iMessage participant"
            end try
            set svc to 1st account whose service type = SMS
            send "\(message)" to participant "\(buddy)" of svc
            return "SMS participant"
        end tell
        """
    }

    /// Runs on a background queue.
    static func send(_ text: String, target: String) -> Result {
        guard let script = NSAppleScript(source: script(text, target: target)) else {
            return .failed("could not build script")
        }
        var error: NSDictionary?
        let output = script.executeAndReturnError(&error)
        if let error {
            let code = error[NSAppleScript.errorNumber] as? Int ?? 0
            if code == -1743 { return .notAllowed }
            return .failed("\(code) \(error[NSAppleScript.errorMessage] as? String ?? "")")
        }
        return .sent(output.stringValue ?? "Messages")
    }
}

// MARK: - Which chat a text came from

/// Reads Messages' own database (~/Library/Messages/chat.db, needs Full Disk
/// Access) to find the chat a text belongs to, so its banner can be closed
/// right away instead of waiting for the notification row. Conservative: it
/// only answers when exactly one chat fits, so a reply can't go to the
/// wrong person; otherwise the reply falls back to opening Messages.
enum MessagesChatLookup {
    static var path: String {
        (NSHomeDirectory() as NSString).appendingPathComponent("Library/Messages/chat.db")
    }

    /// Runs on a background queue.
    static func chatID(matching body: String) -> String? {
        var db: OpaquePointer?
        guard sqlite3_open_v2("file:\(path)?mode=ro", &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_URI, nil) == SQLITE_OK else {
            sqlite3_close(db)
            return nil
        }
        defer { sqlite3_close(db) }
        sqlite3_busy_timeout(db, 200)
        // Incoming messages from the last two minutes (dates are nanoseconds
        // since 2001).
        let since = Int64((Date().timeIntervalSinceReferenceDate - 120) * 1_000_000_000)
        let sql = """
        SELECT c.guid, m.text, m.attributedBody FROM message m
        JOIN chat_message_join j ON j.message_id = m.ROWID
        JOIN chat c ON c.ROWID = j.chat_id
        WHERE m.is_from_me = 0 AND m.date > ? ORDER BY m.date DESC LIMIT 30
        """
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else { return nil }
        defer { sqlite3_finalize(statement) }
        sqlite3_bind_int64(statement, 1, since)
        var rows: [(guid: String, text: String?)] = []
        while sqlite3_step(statement) == SQLITE_ROW {
            guard let guidPtr = sqlite3_column_text(statement, 0) else { continue }
            var text = sqlite3_column_text(statement, 1).map { String(cString: $0) }
            if text == nil || text?.isEmpty == true, let blob = sqlite3_column_blob(statement, 2) {
                text = plainText(Data(bytes: blob, count: Int(sqlite3_column_bytes(statement, 2))))
            }
            rows.append((String(cString: guidPtr), text))
        }
        guard !rows.isEmpty else { return nil }

        let wanted = normalize(body)
        if !wanted.isEmpty {
            let matches = Set(rows.filter { row in
                guard let text = row.text.map(normalize), !text.isEmpty else { return false }
                return text == wanted || text.hasPrefix(wanted) || wanted.hasSuffix(text)
            }.map(\.guid))
            if matches.count == 1 { return matches.first }
            if matches.count > 1 { return nil }
        }
        // Nothing comparable (preview hidden, or unreadable text): only
        // answer if a single chat has written in the last two minutes.
        let chats = Set(rows.map(\.guid))
        return chats.count == 1 ? chats.first : nil
    }

    /// Banner text: trims, drops a trailing ellipsis (long texts are cut).
    static func normalize(_ text: String) -> String {
        var t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        while t.hasSuffix("…") || t.hasSuffix("...") {
            t = String(t.dropLast(t.hasSuffix("…") ? 1 : 3)).trimmingCharacters(in: .whitespaces)
        }
        return t
    }

    /// Newer macOS keeps the text only in attributedBody (an archived
    /// NSAttributedString): the string follows "NSString", a 0x2B marker and
    /// a length (one byte, or 0x81 + two bytes little-endian).
    static func plainText(_ data: Data) -> String? {
        let bytes = [UInt8](data)
        let marker = Array("NSString".utf8)
        guard bytes.count > marker.count,
              let start = (0...(bytes.count - marker.count)).first(where: { Array(bytes[$0..<$0 + marker.count]) == marker })
        else { return nil }
        var i = start + marker.count
        let limit = min(bytes.count, i + 12)
        while i < limit, bytes[i] != 0x2B { i += 1 }
        guard i < limit else { return nil }
        i += 1
        guard i < bytes.count else { return nil }
        var length = Int(bytes[i])
        i += 1
        if length == 0x81 {
            guard i + 1 < bytes.count else { return nil }
            length = Int(bytes[i]) | Int(bytes[i + 1]) << 8
            i += 2
        }
        guard length > 0, i + length <= bytes.count else { return nil }
        return String(bytes: bytes[i..<i + length], encoding: .utf8)
    }
}
