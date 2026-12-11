#if os(macOS)
import Foundation

/// Werkzeug „rewind“: in der eigenen Bildschirm-Vergangenheit suchen, nachsehen, was zu einer Zeit offen war,
/// den Tag zusammenfassen oder die letzten Sekunden Ton in Text umwandeln.
@MainActor
enum RewindTool {
    static func run(_ input: JSON) async -> ToolOutput {
        let action = (input["action"]?.string ?? "search").lowercased()
        if action == "audio" {
            let s = input["seconds"]?.double.map(Int.init) ?? 60
            return .text("Mitschrift der letzten \(min(60, s)) Sekunden (nur auf Nachfrage umgewandelt):\n" + (await AudioRewind.shared.transcribe(last: s)))
        }
        guard Prefs.rewindOn else { return .error("Rewind ist aus. Einschalten unter Einstellungen → Rewind.") }
        let store = RewindStore.shared
        let from = try? ToolBox.optionalDate(input["from"])
        let to = try? ToolBox.optionalDate(input["to"])
        switch action {
        case "at":
            guard let t = (try? ToolBox.optionalDate(input["time"])) ?? nil else { return .error("time fehlt (z. B. 2026-12-10T15:00).") }
            guard let (f, text) = store.frame(at: t) else { return .text("Für \(stamp(t)) gibt es keine Aufnahme (Rewind lief nicht, Pause oder ausgeschlossene App).") }
            let around = store.events(from: t.addingTimeInterval(-900), to: t.addingTimeInterval(900))
                .filter { $0.kind == "oskar" }.map { "  \(time($0.time)) \($0.detail)" }
            return .text("""
            Um \(stamp(f.time)) war offen: \(describe(f))
            Text auf dem Bildschirm (Auszug):
            \(text.prefix(1500))
            \(around.isEmpty ? "" : "OSKAR-Aktionen in der Zeit:\n" + around.joined(separator: "\n"))
            """)
        case "summary":
            let start = (from ?? nil) ?? Calendar.current.startOfDay(for: Date())
            let end = (to ?? nil) ?? Date()
            var frames: [RewindFrame] = []
            var day = Calendar.current.startOfDay(for: start)
            while day <= end { frames += store.frames(on: day).filter { $0.time >= start && $0.time <= end }; day = day.addingTimeInterval(86400) }
            guard !frames.isEmpty else { return .text("Für \(stamp(start)) bis \(stamp(end)) gibt es keine Aufnahmen.") }
            // Zeit pro App: Abstand zum nächsten Moment, höchstens 5 Minuten je Moment
            var minutes: [String: Double] = [:], titles: [String: [String: Double]] = [:]
            for (i, f) in frames.enumerated() {
                let next = i + 1 < frames.count ? frames[i + 1].time : f.time.addingTimeInterval(Double(Prefs.rewindInterval))
                let m = min(300, next.timeIntervalSince(f.time)) / 60
                minutes[f.app, default: 0] += m
                if !f.title.isEmpty { titles[f.app, default: [:]][String(f.title.prefix(70)), default: 0] += m }
            }
            let lines = minutes.sorted { $0.value > $1.value }.prefix(10).map { app, m -> String in
                let top = (titles[app] ?? [:]).sorted { $0.value > $1.value }.prefix(3).map { "„\($0.key)“" }.joined(separator: ", ")
                return "• \(app): ca. \(Int(m.rounded())) min\(top.isEmpty ? "" : " – \(top)")"
            }
            return .text("Von \(stamp(frames.first!.time)) bis \(stamp(frames.last!.time)):\n" + lines.joined(separator: "\n"))
        default:
            let query = input["query"]?.string ?? ""
            let hits = store.search(query, from: from ?? nil, to: to ?? nil, app: input["app"]?.string)
            guard !hits.isEmpty else { return .text("Nichts zu „\(query)“ gefunden.") }
            return .text(hits.map { "• \(stamp($0.frame.time)) – \(describe($0.frame)): \($0.snippet.replacingOccurrences(of: "\n", with: " "))" }.joined(separator: "\n"))
        }
    }

    private static func describe(_ f: RewindFrame) -> String {
        var s = f.app
        if !f.title.isEmpty { s += " „\(f.title.prefix(100))“" }
        if !f.document.isEmpty { s += " (Datei: \(f.document))" }
        return s
    }

    private static func stamp(_ d: Date) -> String {
        let f = DateFormatter(); f.locale = Locale(identifier: "de_DE")
        f.dateFormat = Calendar.current.isDateInToday(d) ? "'heute' HH:mm" : "EEE d.M. HH:mm"
        return f.string(from: d)
    }

    private static func time(_ d: Date) -> String {
        let f = DateFormatter(); f.dateFormat = "HH:mm"; return f.string(from: d)
    }
}
#endif
