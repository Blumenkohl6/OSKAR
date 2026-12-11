import Foundation

// MARK: - Nachrichten

/// Schlagzeilen aus einem öffentlichen RSS-Feed – es werden keine Nutzerdaten gesendet.
enum NewsService {
    static var sourceName: String { Prefs.language.hasPrefix("en") ? "BBC News" : "tagesschau.de" }
    private static var feed: URL {
        URL(string: Prefs.language.hasPrefix("en") ? "https://feeds.bbci.co.uk/news/rss.xml" : "https://www.tagesschau.de/index~rss2.xml")!
    }

    static func headlines() async -> [String] {
        var req = URLRequest(url: feed, timeoutInterval: 8)
        req.setValue("OSKAR", forHTTPHeaderField: "User-Agent")
        guard let (data, _) = try? await URLSession.shared.data(for: req), let xml = String(data: data, encoding: .utf8) else { return [] }
        // Titel der <item>-Einträge (der erste <title> gehört zum Feed selbst)
        var out: [String] = []
        for item in xml.components(separatedBy: "<item").dropFirst() {
            guard let r = item.range(of: #"<title>(.*?)</title>"#, options: .regularExpression) else { continue }
            var t = String(item[r]).replacingOccurrences(of: #"</?title>"#, with: "", options: .regularExpression)
            t = t.replacingOccurrences(of: "<![CDATA[", with: "").replacingOccurrences(of: "]]>", with: "")
                .replacingOccurrences(of: "&quot;", with: "\"").replacingOccurrences(of: "&amp;", with: "&")
                .replacingOccurrences(of: "&#039;", with: "'").replacingOccurrences(of: "&apos;", with: "'")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !t.isEmpty, !out.contains(t) { out.append(t) }
            if out.count >= 6 { break }
        }
        return out
    }
}
