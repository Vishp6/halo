import Foundation
import SQLite3

/// A text that just arrived in Messages.
struct IncomingText: Sendable {
    let rowID: Int64
    let chatGUID: String
    let sender: String
    let chatName: String?
    let isGroup: Bool
    let text: String
}

/// Watches Messages' own database (~/Library/Messages/chat.db, read-only,
/// needs Full Disk Access) and reports new incoming texts within a fraction
/// of a second. This doesn't depend on macOS showing a banner, so the
/// island gets texts with Messages' "Desktop" notifications unchecked. (The
/// notification database only gets those rows several seconds later.)
final class MessagesWatcher: @unchecked Sendable {
    static var folder: String {
        (NSHomeDirectory() as NSString).appendingPathComponent("Library/Messages")
    }
    static var path: String { (folder as NSString).appendingPathComponent("chat.db") }

    static func canRead() -> Bool {
        let fd = open(path, O_RDONLY)
        guard fd >= 0 else { return false }
        close(fd)
        return true
    }

    private let queue = DispatchQueue(label: "com.vish.vishyislandpro.chatdb", qos: .userInitiated)
    private let onText: @Sendable (IncomingText) -> Void
    private var sources: [DispatchSourceFileSystemObject] = []
    private var timer: DispatchSourceTimer?
    private var lastRowID: Int64 = -1
    private var signature = ""
    private var checkPending = false
    private var stopped = false
    private let contacts = ContactNames()

    init(onText: @escaping @Sendable (IncomingText) -> Void) {
        self.onText = onText
    }

    func start() -> Bool {
        guard MessagesWatcher.canRead() else { return false }
        queue.async { [self] in
            stopped = false
            lastRowID = maxRowID()
            signature = currentSignature()
            contacts.reload()
            watchFiles()
            // Backup for writes the file watch misses (cheap: two stat calls).
            let timer = DispatchSource.makeTimerSource(queue: queue)
            timer.schedule(deadline: .now() + 1, repeating: 1.0, leeway: .milliseconds(300))
            timer.setEventHandler { [weak self] in
                guard let self else { return }
                let now = self.currentSignature()
                if now != self.signature { self.scheduleCheck() }
            }
            timer.resume()
            self.timer = timer
            AppLog.write("messages: watching chat.db (last row \(lastRowID))")
        }
        return true
    }

    func stop() {
        queue.async { [self] in
            stopped = true
            sources.forEach { $0.cancel() }
            sources = []
            timer?.cancel()
            timer = nil
        }
    }

    // MARK: Watching

    private func watchFiles() {
        sources.forEach { $0.cancel() }
        sources = []
        for name in ["chat.db-wal", "chat.db"] {
            let file = (MessagesWatcher.folder as NSString).appendingPathComponent(name)
            let fd = open(file, O_EVTONLY)
            guard fd >= 0 else { continue }
            let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd,
                                                                   eventMask: [.write, .extend, .delete, .rename],
                                                                   queue: queue)
            source.setEventHandler { [weak self, weak source] in
                guard let self, let source else { return }
                if !source.data.intersection([.delete, .rename]).isEmpty {
                    // The WAL was replaced (checkpoint): watch the new one.
                    self.queue.asyncAfter(deadline: .now() + 0.3) {
                        if !self.stopped { self.watchFiles() }
                    }
                }
                self.scheduleCheck()
            }
            source.setCancelHandler { close(fd) }
            source.resume()
            sources.append(source)
        }
    }

    private func currentSignature() -> String {
        var parts: [String] = []
        for name in ["chat.db-wal", "chat.db"] {
            var info = stat()
            let file = (MessagesWatcher.folder as NSString).appendingPathComponent(name)
            if stat(file, &info) == 0 {
                parts.append("\(info.st_size):\(info.st_mtimespec.tv_sec):\(info.st_mtimespec.tv_nsec)")
            }
        }
        return parts.joined(separator: "|")
    }

    /// A write is usually several events in a row: read once, 40 ms later.
    private func scheduleCheck() {
        guard !checkPending, !stopped else { return }
        checkPending = true
        queue.asyncAfter(deadline: .now() + 0.04) { [weak self] in
            guard let self else { return }
            self.checkPending = false
            self.signature = self.currentSignature()
            self.readNew()
        }
    }

    // MARK: Reading

    private func openDB() -> OpaquePointer? {
        var db: OpaquePointer?
        guard sqlite3_open_v2("file:\(MessagesWatcher.path)?mode=ro", &db,
                              SQLITE_OPEN_READONLY | SQLITE_OPEN_URI, nil) == SQLITE_OK else {
            sqlite3_close(db)
            return nil
        }
        sqlite3_busy_timeout(db, 150)
        return db
    }

    private func maxRowID() -> Int64 {
        guard let db = openDB() else { return -1 }
        defer { sqlite3_close(db) }
        var statement: OpaquePointer?
        defer { sqlite3_finalize(statement) }
        guard sqlite3_prepare_v2(db, "SELECT MAX(ROWID) FROM message", -1, &statement, nil) == SQLITE_OK,
              sqlite3_step(statement) == SQLITE_ROW else { return -1 }
        return sqlite3_column_int64(statement, 0)
    }

    private func readNew() {
        if lastRowID < 0 {
            lastRowID = maxRowID()
            return
        }
        guard let db = openDB() else { return }
        defer { sqlite3_close(db) }
        // Incoming ordinary messages from the last 90 s (an iCloud sync of
        // old messages is ignored by date, not by the read flag: another
        // device can mark a new text read before we see the row).
        // associated_message_type: 0 = normal, 3 = a threaded reply (keep),
        // 2 = sticker / associated, 1000+ / 2000+ = effects and tapbacks.
        let since = Int64((Date().timeIntervalSinceReferenceDate - 90) * 1_000_000_000)
        let sql = """
        SELECT m.ROWID, m.is_from_me, m.item_type, m.associated_message_type, m.is_read, m.date,
               m.text, m.attributedBody, h.id, c.guid, c.display_name, c.style
        FROM message m
        LEFT JOIN handle h ON h.ROWID = m.handle_id
        LEFT JOIN chat_message_join j ON j.message_id = m.ROWID
        LEFT JOIN chat c ON c.ROWID = j.chat_id
        WHERE m.ROWID > ? ORDER BY m.ROWID LIMIT 40
        """
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else { return }
        defer { sqlite3_finalize(statement) }
        sqlite3_bind_int64(statement, 1, lastRowID)
        var seen = Set<Int64>()
        while sqlite3_step(statement) == SQLITE_ROW {
            let rowID = sqlite3_column_int64(statement, 0)
            lastRowID = max(lastRowID, rowID)
            guard seen.insert(rowID).inserted else { continue }
            let assoc = sqlite3_column_int64(statement, 3)
            guard sqlite3_column_int64(statement, 1) == 0,          // not from me
                  sqlite3_column_int64(statement, 2) == 0,          // a normal message
                  assoc < 1000,                                     // skip tapbacks / effects
                  sqlite3_column_int64(statement, 5) > since,
                  let guidPtr = sqlite3_column_text(statement, 9) else { continue }
            var text = sqlite3_column_text(statement, 6).map { String(cString: $0) }
            if text?.isEmpty ?? true, let blob = sqlite3_column_blob(statement, 7) {
                text = MessagesChatLookup.plainText(Data(bytes: blob, count: Int(sqlite3_column_bytes(statement, 7))))
            }
            var body = (text ?? "").replacingOccurrences(of: "\u{FFFC}", with: "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if body.isEmpty { body = "Attachment" }
            let handle = sqlite3_column_text(statement, 8).map { String(cString: $0) } ?? ""
            let chatName = sqlite3_column_text(statement, 10).map { String(cString: $0) }
            let isGroup = sqlite3_column_int64(statement, 11) == 43
            let sender = contacts.name(for: handle) ?? (handle.isEmpty ? "Messages" : handle)
            onText(IncomingText(rowID: rowID, chatGUID: String(cString: guidPtr), sender: sender,
                                chatName: (chatName?.isEmpty ?? true) ? nil : chatName,
                                isGroup: isGroup, text: body))
        }
    }
}

/// Names for phone numbers / emails from the Contacts database files
/// (readable with Full Disk Access; no Contacts prompt). Falls back to the
/// number when they can't be read.
final class ContactNames: @unchecked Sendable {
    private var phones: [String: String] = [:]
    private var emails: [String: String] = [:]
    private var loaded = Date.distantPast

    func reload() {
        phones = [:]
        emails = [:]
        loaded = Date()
        let root = (NSHomeDirectory() as NSString).appendingPathComponent("Library/Application Support/AddressBook")
        var files = [(root as NSString).appendingPathComponent("AddressBook-v22.abcddb")]
        let sources = (root as NSString).appendingPathComponent("Sources")
        for folder in (try? FileManager.default.contentsOfDirectory(atPath: sources)) ?? [] {
            files.append(((sources as NSString).appendingPathComponent(folder) as NSString)
                .appendingPathComponent("AddressBook-v22.abcddb"))
        }
        for file in files where FileManager.default.fileExists(atPath: file) {
            var db: OpaquePointer?
            guard sqlite3_open_v2("file:\(file)?mode=ro", &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_URI, nil) == SQLITE_OK else {
                sqlite3_close(db)
                continue
            }
            read(db, "SELECT r.ZFIRSTNAME, r.ZLASTNAME, r.ZNICKNAME, r.ZORGANIZATION, p.ZFULLNUMBER FROM ZABCDPHONENUMBER p JOIN ZABCDRECORD r ON r.Z_PK = p.ZOWNER") { name, value in
                let key = ContactNames.phoneKey(value)
                if !key.isEmpty, self.phones[key] == nil { self.phones[key] = name }
            }
            read(db, "SELECT r.ZFIRSTNAME, r.ZLASTNAME, r.ZNICKNAME, r.ZORGANIZATION, e.ZADDRESS FROM ZABCDEMAILADDRESS e JOIN ZABCDRECORD r ON r.Z_PK = e.ZOWNER") { name, value in
                let key = value.lowercased()
                if !key.isEmpty, self.emails[key] == nil { self.emails[key] = name }
            }
            sqlite3_close(db)
        }
        AppLog.write("messages: contact names \(phones.count + emails.count > 0 ? "loaded" : "unavailable")")
    }

    func name(for handle: String) -> String? {
        guard !handle.isEmpty else { return nil }
        if let found = lookup(handle) { return found }
        // A new contact: reload at most every 10 minutes.
        if Date().timeIntervalSince(loaded) > 600 {
            reload()
            return lookup(handle)
        }
        return nil
    }

    private func lookup(_ handle: String) -> String? {
        handle.contains("@") ? emails[handle.lowercased()] : phones[ContactNames.phoneKey(handle)]
    }

    /// The last 10 digits, so "+1 (647) 555-1234" and "6475551234" match.
    static func phoneKey(_ number: String) -> String {
        String(number.filter(\.isNumber).suffix(10))
    }

    private func read(_ db: OpaquePointer?, _ sql: String, _ each: (String, String) -> Void) {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else { return }
        defer { sqlite3_finalize(statement) }
        while sqlite3_step(statement) == SQLITE_ROW {
            func column(_ i: Int32) -> String {
                sqlite3_column_text(statement, i).map { String(cString: $0) } ?? ""
            }
            let full = [column(0), column(1)].filter { !$0.isEmpty }.joined(separator: " ")
            let name = !full.isEmpty ? full : (!column(2).isEmpty ? column(2) : column(3))
            let value = column(4)
            if !name.isEmpty, !value.isEmpty { each(name, value) }
        }
    }
}
