import AppKit
import Foundation
import Combine

/// Turns ride, delivery, sports and flight notifications into lingering
/// circles beside the notch, parsed from the text the island already has.
@MainActor
final class LiveNoticeService: ObservableObject {
    @Published private(set) var items: [IslandSatellite] = []
    var satellites: [IslandSatellite] { items }

    func ingest(_ item: IslandNotification) {
        guard let parsed = LiveNoticeParser.parse(item) else { return }
        items.removeAll { $0.id == parsed.id || $0.kind == parsed.kind && $0.title == parsed.title }
        items.append(parsed)
        if items.count > 6 { items.removeFirst(items.count - 6) }
        AppLog.write("live: \(parsed.kind.rawValue) from \(item.appName)")
        // Drop it when the ETA would have passed (default 30 minutes).
        let id = parsed.id
        DispatchQueue.main.asyncAfter(deadline: .now() + 30 * 60) { [weak self] in
            self?.items.removeAll { $0.id == id }
        }
    }

    func clear() { items = [] }
}

enum LiveNoticeParser {
    @MainActor
    static var sink: ((IslandNotification) -> Void)?

    @MainActor
    static func ingest(_ item: IslandNotification) { sink?(item) }

    static func parse(_ item: IslandNotification) -> IslandSatellite? {
        let app = (item.appName + " " + (item.bundleID ?? "")).lowercased()
        let text = (item.title + " " + item.body)
        let lower = text.lowercased()

        let rideApps = ["uber", "lyft", "doordash", "uber eats", "ubereats", "instacart",
                        "grubhub", "postmates", "amazon", "amazon shopping", "gopuff"]
        if rideApps.contains(where: { app.contains($0) }) || lower.contains("on the way")
            || lower.contains("arriving") || lower.contains("drop-off") || lower.contains("driver") {
            if let eta = firstMinutes(in: text) ?? (lower.contains("arriving") ? 1 : nil) {
                return IslandSatellite(id: "ride.\(item.appName)", kind: .ride,
                                       symbol: "car.fill", tint: .systemGreen,
                                       title: item.title.isEmpty ? item.appName : item.title,
                                       subtitle: eta >= 1 ? "\(eta) min" : item.body,
                                       appName: item.appName, side: .right)
            }
        }

        if app.contains("espn") || app.contains("the score") || app.contains("thescore")
            || app.contains("yahoo sports") || app.contains("fotmob")
            || (score(in: text) != nil && (app.contains("sport") || lower.contains("score"))) {
            if let s = score(in: text) {
                return IslandSatellite(id: "sports.\(item.appName).\(item.title)", kind: .sports,
                                       symbol: "sportscourt.fill", tint: .systemYellow,
                                       title: item.title, subtitle: s,
                                       appName: item.appName, side: .right)
            }
        }

        let flighty = app.contains("flighty") || app.contains("airline") || app.contains("tripit")
            || app.contains("delta") || app.contains("united") || app.contains("american airlines")
            || app.contains("air canada") || app.contains("southwest")
        if flighty || flightNumber(in: text) != nil && (lower.contains("gate") || lower.contains("board")
            || lower.contains("delayed") || lower.contains("depart") || lower.contains("landed")) {
            return IslandSatellite(id: "flight.\(item.title)", kind: .flight,
                                   symbol: "airplane", tint: .systemBlue,
                                   title: item.title, subtitle: item.body.isEmpty ? item.appName : item.body,
                                   appName: item.appName, side: .right)
        }
        return nil
    }

    static func firstMinutes(in text: String) -> Int? {
        let pattern = #"(\d+)\s*(?:min|mins|minutes?)"#
        guard let re = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive),
              let match = re.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let range = Range(match.range(at: 1), in: text) else { return nil }
        return Int(text[range])
    }

    static func score(in text: String) -> String? {
        let pattern = #"\b\d{1,3}\s*[-–]\s*\d{1,3}\b"#
        guard let re = try? NSRegularExpression(pattern: pattern),
              let match = re.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let range = Range(match.range, in: text) else { return nil }
        return String(text[range])
    }

    static func flightNumber(in text: String) -> String? {
        let pattern = #"\b[A-Z]{2}\s?\d{2,4}\b"#
        guard let re = try? NSRegularExpression(pattern: pattern),
              let match = re.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let range = Range(match.range, in: text) else { return nil }
        return String(text[range])
    }
}
