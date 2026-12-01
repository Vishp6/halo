import AppKit
import Combine
import ImageIO
import UniformTypeIdentifiers

/// Clipboard history: copied text, copied images and new screenshots.
///
/// - Text and images on the clipboard: macOS has no "clipboard changed"
///   notification, so this checks NSPasteboard.changeCount (a cheap integer
///   read) every 2 s with loose timer tolerance, and stops while the screen is
///   locked or asleep. Password-manager copies are skipped.
/// - Screenshots saved to disk: a DispatchSource watches the screenshot folder
///   (from `defaults read com.apple.screencapture location`, else the Desktop).
///   The kernel wakes us only when a file appears there; no polling.
///
/// Everything is kept in memory only: at most 10 items, of which at most 5 are
/// images. A screenshot that's both saved and copied shows once.
@MainActor
final class ClipboardService: ObservableObject {
    struct Item: Identifiable, Equatable {
        enum Kind: Equatable {
            case text(String)
            case image
        }

        let id: UUID
        var kind: Kind
        var date: Date
        var thumbnail: NSImage?
        var fileURL: URL?
        /// Image bytes for clipboard-only images (no file on disk).
        var imageData: Data?
        var imageType: NSPasteboard.PasteboardType?
        var pixelSize: CGSize = .zero
        /// 16x16 grayscale fingerprint, to tell whether two images match.
        var fingerprint: [UInt8] = []

        init(text: String, date: Date = Date()) {
            id = UUID()
            kind = .text(text)
            self.date = date
        }

        init(image thumbnail: NSImage?, pixelSize: CGSize, date: Date) {
            id = UUID()
            kind = .image
            self.thumbnail = thumbnail
            self.pixelSize = pixelSize
            self.date = date
        }

        var text: String {
            if case .text(let value) = kind { return value }
            return ""
        }

        var isImage: Bool { kind == .image }

        var title: String {
            if let fileURL { return fileURL.deletingPathExtension().lastPathComponent }
            return "Copied image"
        }

        static func == (lhs: Item, rhs: Item) -> Bool {
            lhs.id == rhs.id && lhs.date == rhs.date && lhs.fileURL == rhs.fileURL
                && lhs.kind == rhs.kind && lhs.thumbnail === rhs.thumbnail
        }
    }

    @Published private(set) var items: [Item] = []
    @Published var isEnabled: Bool {
        didSet {
            UserDefaults.standard.set(isEnabled, forKey: ClipboardService.enabledKey)
            if !isEnabled { items.removeAll() }
            updateTicker()
            updateScreenshotWatcher()
        }
    }

    /// Screenshots / copied images in the history (folder watcher + images).
    var screenshotsEnabled = true {
        didSet {
            guard screenshotsEnabled != oldValue else { return }
            if !screenshotsEnabled { items.removeAll(where: \.isImage) }
            updateScreenshotWatcher()
        }
    }

    private static let enabledKey = "clipboardHistoryEnabled"
    private static let maxItems = 10
    private static let maxImages = 5
    private static let maxLength = 4000
    private static let maxImageBytes = 40 * 1024 * 1024
    private static let skippedTypes: [NSPasteboard.PasteboardType] = [
        NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType"),
        NSPasteboard.PasteboardType("org.nspasteboard.TransientType"),
        NSPasteboard.PasteboardType("com.agilebits.onepassword")
    ]

    private var lastChangeCount: Int
    private var ticker: AnyCancellable?
    private var systemActive = true
    private var screenshotWatcher: ScreenshotWatcher?
    private var watchedFolder: URL?

    init() {
        let defaults = UserDefaults.standard
        if defaults.object(forKey: ClipboardService.enabledKey) == nil {
            isEnabled = true
        } else {
            isEnabled = defaults.bool(forKey: ClipboardService.enabledKey)
        }
        lastChangeCount = NSPasteboard.general.changeCount
    }

    func start() {
        updateTicker()
        updateScreenshotWatcher()
    }

    func setSystemActive(_ active: Bool) {
        guard active != systemActive else { return }
        systemActive = active
        updateTicker()
        // The screenshot folder setting may have changed while away.
        if active { updateScreenshotWatcher() }
    }

    /// Re-checks the screenshot folder (cheap; called when the tab opens).
    func refreshScreenshotFolder() {
        updateScreenshotWatcher()
    }

    // MARK: Actions

    func copy(_ item: Item) {
        let pasteboard = NSPasteboard.general
        switch item.kind {
        case .text(let text):
            pasteboard.clearContents()
            pasteboard.setString(text, forType: .string)
        case .image:
            if let data = item.imageData, let type = item.imageType {
                pasteboard.clearContents()
                pasteboard.setData(data, forType: type)
            } else if let url = item.fileURL, let image = NSImage(contentsOf: url) {
                pasteboard.clearContents()
                pasteboard.writeObjects([image])
            } else {
                // The file is gone; drop the stale entry.
                remove(item)
                return
            }
        }
        lastChangeCount = pasteboard.changeCount
        var moved = item
        moved.date = Date()
        items.removeAll { $0.id == item.id }
        items.insert(moved, at: 0)
    }

    /// What a drag out of the list carries: the screenshot file, or the image
    /// bytes for clipboard-only images, or the text.
    func dragProvider(for item: Item) -> NSItemProvider {
        switch item.kind {
        case .text(let text):
            return NSItemProvider(object: text as NSString)
        case .image:
            if let url = item.fileURL, FileManager.default.fileExists(atPath: url.path),
               let provider = NSItemProvider(contentsOf: url) {
                return provider
            }
            if let data = item.imageData {
                let type = item.imageType == .png ? UTType.png : UTType.tiff
                return NSItemProvider(item: data as NSData, typeIdentifier: type.identifier)
            }
            return NSItemProvider()
        }
    }

    func remove(_ item: Item) {
        items.removeAll { $0.id == item.id }
    }

    func clear() {
        items.removeAll()
    }

    // MARK: Clipboard polling

    private func updateTicker() {
        let shouldRun = isEnabled && systemActive
        if !shouldRun {
            ticker = nil
            return
        }
        guard ticker == nil else { return }
        check()
        ticker = Timer.publish(every: 2.0, tolerance: 1.0, on: .main, in: .common)
            .autoconnect()
            .sink { [weak self] _ in
                self?.check()
            }
    }

    private func check() {
        let pasteboard = NSPasteboard.general
        let count = pasteboard.changeCount
        guard count != lastChangeCount else { return }
        lastChangeCount = count

        let types = pasteboard.types ?? []
        if types.contains(where: { ClipboardService.skippedTypes.contains($0) }) {
            return
        }

        // Finder file copies also carry an icon image; those aren't images
        // the user copied, so only take images with no file URL attached.
        if screenshotsEnabled, !types.contains(.fileURL), !types.contains(.string),
           let type = [NSPasteboard.PasteboardType.png, .tiff].first(where: { types.contains($0) }),
           let data = pasteboard.data(forType: type), data.count <= ClipboardService.maxImageBytes {
            addClipboardImage(data, type: type)
            return
        }

        guard let raw = pasteboard.string(forType: .string) else { return }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let text = trimmed.count > ClipboardService.maxLength
            ? String(trimmed.prefix(ClipboardService.maxLength))
            : trimmed

        items.removeAll { $0.text == text && !$0.isImage }
        insert(Item(text: text))
    }

    private func addClipboardImage(_ data: Data, type: NSPasteboard.PasteboardType) {
        let date = Date()
        ScreenshotWatcher.queue.async {
            let thumb = ImageThumb.make(from: data)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let thumb else { return }
                    self.mergeImage(thumb, date: date, fileURL: nil, data: data, type: type)
                }
            }
        }
    }

    // MARK: Screenshot folder

    nonisolated static func screenshotFolder() -> URL {
        let home = FileManager.default.homeDirectoryForCurrentUser
        if let raw = UserDefaults(suiteName: "com.apple.screencapture")?.string(forKey: "location"),
           !raw.isEmpty {
            // Don't check that it exists: inside Documents that check itself
            // fails until macOS grants folder access (asked when we open it).
            let path = (raw as NSString).expandingTildeInPath
            return URL(fileURLWithPath: path, isDirectory: true)
        }
        return home.appendingPathComponent("Desktop", isDirectory: true)
    }

    private func updateScreenshotWatcher() {
        guard isEnabled, screenshotsEnabled else {
            screenshotWatcher?.cancel()
            screenshotWatcher = nil
            watchedFolder = nil
            return
        }
        let folder = ClipboardService.screenshotFolder()
        guard folder != watchedFolder || screenshotWatcher == nil else { return }
        screenshotWatcher?.cancel()
        watchedFolder = folder
        let watcher = ScreenshotWatcher(folder: folder) { [weak self] url, thumb, date in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, self.isEnabled else { return }
                    self.mergeImage(thumb, date: date, fileURL: url, data: nil, type: nil)
                }
            }
        }
        screenshotWatcher = watcher
        watcher.start { [weak self] ok in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    // No access yet (privacy prompt pending/denied): try again
                    // the next time the tab opens or the Mac wakes.
                    if !ok, self?.screenshotWatcher === watcher {
                        self?.screenshotWatcher = nil
                    }
                }
            }
        }
    }

    // MARK: Insert / dedupe

    /// Adds an image, or merges it into a matching recent one: the same
    /// screenshot saved to disk and copied to the clipboard has the same pixel
    /// size and arrives within a few seconds.
    private func mergeImage(_ thumb: ImageThumb, date: Date,
                            fileURL: URL?, data: Data?, type: NSPasteboard.PasteboardType?) {
        let pixelSize = thumb.pixelSize
        if let fileURL, items.contains(where: { $0.fileURL == fileURL }) { return }
        if let index = items.firstIndex(where: { candidate in
            candidate.isImage && candidate.pixelSize == pixelSize
                && abs(candidate.date.timeIntervalSince(date)) < 15
                && ImageThumb.similar(candidate.fingerprint, thumb.fingerprint)
                && ((fileURL != nil && candidate.fileURL == nil) || (data != nil && candidate.imageData == nil))
        }) {
            if let fileURL {
                items[index].fileURL = fileURL
                items[index].imageData = nil
            }
            if let data, items[index].fileURL == nil {
                items[index].imageData = data
                items[index].imageType = type
            }
            AppLog.write("clipboard: merged screenshot \(Int(pixelSize.width))x\(Int(pixelSize.height))")
            return
        }
        var item = Item(image: thumb.image, pixelSize: pixelSize, date: date)
        item.fingerprint = thumb.fingerprint
        item.fileURL = fileURL
        // Keep bytes only when there's no file to read them from.
        if fileURL == nil {
            item.imageData = data
            item.imageType = type
        }
        insert(item)
        AppLog.write("clipboard: added image \(Int(pixelSize.width))x\(Int(pixelSize.height)) from \(fileURL != nil ? "file" : "clipboard")")
    }

    private func insert(_ item: Item) {
        items.insert(item, at: 0)
        let images = items.filter(\.isImage)
        if images.count > ClipboardService.maxImages, let oldest = images.last {
            items.removeAll { $0.id == oldest.id }
        }
        if items.count > ClipboardService.maxItems {
            items.removeLast(items.count - ClipboardService.maxItems)
        }
    }
}

// MARK: - Thumbnails

struct ImageThumb: @unchecked Sendable {
    let image: NSImage
    let pixelSize: CGSize
    let fingerprint: [UInt8]

    static func similar(_ a: [UInt8], _ b: [UInt8]) -> Bool {
        guard a.count == b.count, !a.isEmpty else { return false }
        var total = 0
        for i in 0..<a.count { total += abs(Int(a[i]) - Int(b[i])) }
        return total / a.count <= 6
    }

    private static func fingerprint(of image: CGImage) -> [UInt8] {
        let side = 16
        var pixels = [UInt8](repeating: 0, count: side * side)
        let ok = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: side, height: side,
                                          bitsPerComponent: 8, bytesPerRow: side,
                                          space: CGColorSpaceCreateDeviceGray(),
                                          bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            context.interpolationQuality = .medium
            context.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
            return true
        }
        return ok ? pixels : []
    }

    static func make(from data: Data) -> ImageThumb? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return make(source: source)
    }

    static func make(from url: URL) -> ImageThumb? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return make(source: source)
    }

    private static func make(source: CGImageSource) -> ImageThumb? {
        let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let width = (props?[kCGImagePropertyPixelWidth] as? NSNumber)?.doubleValue ?? 0
        let height = (props?[kCGImagePropertyPixelHeight] as? NSNumber)?.doubleValue ?? 0
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 220
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        let image = NSImage(cgImage: cg, size: NSSize(width: cg.width / 2, height: cg.height / 2))
        return ImageThumb(image: image, pixelSize: CGSize(width: width, height: height),
                          fingerprint: fingerprint(of: cg))
    }
}

// MARK: - Screenshot folder watcher

/// Watches one folder with a vnode DispatchSource (kernel event when an entry
/// is added/renamed). On an event it lists the folder once, at utility QoS,
/// for new screenshot images. Idle cost is zero.
final class ScreenshotWatcher: @unchecked Sendable {
    static let queue = DispatchQueue(label: "com.vish.vishyislandpro.screenshots", qos: .utility)
    private static let imageExtensions: Set<String> = ["png", "jpg", "jpeg", "heic", "tiff", "tif"]

    private let folder: URL
    private let onScreenshot: @Sendable (URL, ImageThumb, Date) -> Void
    // Only touched on `queue`.
    private var source: DispatchSourceFileSystemObject?
    private var pending: DispatchWorkItem?
    private var seen = Set<String>()
    private let since = Date()
    private var cancelled = false

    init(folder: URL, onScreenshot: @escaping @Sendable (URL, ImageThumb, Date) -> Void) {
        self.folder = folder
        self.onScreenshot = onScreenshot
    }

    /// Opens the folder off the main thread (macOS may show a privacy prompt
    /// for Documents/Desktop and block until it's answered).
    func start(completion: @escaping @Sendable (Bool) -> Void) {
        ScreenshotWatcher.queue.async { [weak self] in
            guard let self, !self.cancelled else { return }
            let fd = open(self.folder.path, O_EVTONLY)
            guard fd >= 0 else {
                AppLog.write("screenshots: can't watch \(self.folder.path) (errno \(errno))")
                completion(false)
                return
            }
            let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd,
                                                                   eventMask: [.write, .rename],
                                                                   queue: ScreenshotWatcher.queue)
            source.setEventHandler { [weak self] in
                self?.scheduleScan()
            }
            source.setCancelHandler {
                close(fd)
            }
            self.source = source
            source.resume()
            AppLog.write("screenshots: watching \(self.folder.path)")
            completion(true)
        }
    }

    func cancel() {
        ScreenshotWatcher.queue.async {
            self.cancelled = true
            self.pending?.cancel()
            self.source?.cancel()
            self.source = nil
        }
    }

    private func scheduleScan() {
        pending?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.scan()
        }
        pending = work
        // screencapture writes a hidden temp file, then renames it.
        ScreenshotWatcher.queue.asyncAfter(deadline: .now() + 0.4, execute: work)
    }

    private func scan() {
        guard !cancelled else { return }
        let keys: [URLResourceKey] = [.creationDateKey, .isRegularFileKey]
        guard let urls = try? FileManager.default.contentsOfDirectory(at: folder,
                                                                      includingPropertiesForKeys: keys,
                                                                      options: [.skipsHiddenFiles]) else { return }
        for url in urls {
            let name = url.lastPathComponent
            guard !seen.contains(name),
                  ScreenshotWatcher.imageExtensions.contains(url.pathExtension.lowercased()),
                  let values = try? url.resourceValues(forKeys: Set(keys)),
                  values.isRegularFile == true,
                  let created = values.creationDate, created > since,
                  ScreenshotWatcher.isScreenshot(url) else { continue }
            seen.insert(name)
            if let thumb = ImageThumb.make(from: url) {
                onScreenshot(url, thumb, created)
            }
        }
    }

    /// screencapture tags its files with kMDItemIsScreenCapture; the name
    /// check covers other tools and older macOS.
    private static func isScreenshot(_ url: URL) -> Bool {
        let tagged = url.path.withCString { path in
            getxattr(path, "com.apple.metadata:kMDItemIsScreenCapture", nil, 0, 0, 0) >= 0
        }
        if tagged { return true }
        let name = url.lastPathComponent
        return name.hasPrefix("Screenshot") || name.hasPrefix("Screen Shot") || name.hasPrefix("CleanShot")
    }
}
