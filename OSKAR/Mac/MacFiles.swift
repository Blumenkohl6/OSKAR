#if os(macOS)
import AppKit

/// Dateien und Ordner direkt über das Dateisystem finden, auflisten, zeigen und öffnen –
/// ein Aufruf statt vieler Klicks durch den Finder. Ändert nichts (kein Verschieben, Löschen, Umbenennen).
enum MacFiles {
    static func run(action: String, query: String?, folder: String?, path: String?, app: String? = nil) async throws -> String {
        switch action {
        case "read":
            let url = try existing(path)
            var dir: ObjCBool = false
            if FileManager.default.fileExists(atPath: url.path, isDirectory: &dir), dir.boolValue { return try list(url) }
            return try await read(url)
        case "find": return try await find(query ?? "", in: try root(folder))
        case "list": return try list(path.map(expand) ?? root(folder))
        case "reveal":
            let url = try existing(path)
            NSWorkspace.shared.activateFileViewerSelecting([url])
            return "Im Finder gezeigt: \(display(url))"
        case "open":
            let url = try existing(path)
            if let app, !app.isEmpty {
                guard let appURL = await MainActor.run(body: { MacApps.find(app) }) else {
                    throw err("App „\(app)“ nicht gefunden.")
                }
                _ = try await NSWorkspace.shared.open([url], withApplicationAt: appURL, configuration: .init())
                return "Geöffnet mit \(appURL.deletingPathExtension().lastPathComponent): \(display(url))"
            }
            NSWorkspace.shared.open(url)
            return "Geöffnet: \(display(url))"
        default:
            throw err("Unbekannte Aktion „\(action)“. Erlaubt: find, list, read, reveal, open.")
        }
    }

    // MARK: Suche

    /// Erst rekursiv im genannten Ordner (findet auch Ungeindiziertes), dann Spotlight im ganzen Benutzerordner.
    private static func find(_ query: String, in root: URL) async throws -> String {
        let q = norm(query)
        guard !q.isEmpty else { throw err("query fehlt – wonach soll ich suchen?") }
        let hits = await Task.detached { walk(root, matching: q, limit: 40) }.value
        if !hits.isEmpty {
            var out = format(hits, query: query, root: root)
            // Genau ein passender Ordner? Inhalt gleich mitliefern – spart einen Schritt.
            let dirs = hits.filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
            if dirs.count == 1, let listing = try? list(dirs[0]) { out += "\n\nInhalt:\n" + listing }
            return out
        }
        let spot = spotlight(query, limit: 40)
        if !spot.isEmpty {
            return "In \(display(root)) nichts – Spotlight im ganzen Benutzerordner:\n" + format(spot, query: query, root: nil)
        }
        return "Nichts gefunden, das „\(query)“ heißt – weder in \(display(root)) (inkl. Unterordnern) noch per Spotlight."
    }

    nonisolated private static func walk(_ root: URL, matching q: String, limit: Int) -> [URL] {
        let keys: [URLResourceKey] = [.isDirectoryKey, .isPackageKey]
        guard let e = FileManager.default.enumerator(at: root, includingPropertiesForKeys: keys,
                                                     options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { return [] }
        var exact: [URL] = [], partial: [URL] = []
        var seen = 0
        for case let url as URL in e {
            seen += 1
            if seen > 200_000 || exact.count + partial.count >= limit { break }
            if e.level > 8 { e.skipDescendants() }
            let n = norm(url.lastPathComponent)
            let stem = norm(url.deletingPathExtension().lastPathComponent)
            if n == q || stem == q { exact.append(url) } else if n.contains(q) { partial.append(url) }
        }
        return exact + partial
    }

    private static func spotlight(_ query: String, limit: Int) -> [URL] {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/mdfind")
        p.arguments = ["-onlyin", NSHomeDirectory(), "-name", query]
        let pipe = Pipe(); p.standardOutput = pipe; p.standardError = Pipe()
        guard (try? p.run()) != nil else { return [] }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return String(decoding: data, as: UTF8.self).split(separator: "\n").prefix(limit).map { URL(fileURLWithPath: String($0)) }
    }

    // MARK: Lesen

    /// Textdatei lesen. Zugangsdaten werden durch ⟨geheim:N⟩ ersetzt – das Modell bekommt sie nie zu sehen.
    private static func read(_ url: URL) async throws -> String {
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        guard size <= 400_000 else { throw err("\(display(url)) ist zu groß zum Lesen (\(size / 1000) KB).") }
        let data = try Data(contentsOf: url)
        guard let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1),
              !data.prefix(2000).contains(0) else {
            throw err("\(display(url)) ist keine Textdatei. Mit action open öffnen (optional app).")
        }
        let shown = await MainActor.run { Secrets.maskFile(String(text.prefix(30_000)), name: url.lastPathComponent) }
        let note = await MainActor.run { Secrets.containsPlaceholder(shown) }
            ? "\n(Werte wie ⟨geheim:1⟩ genau so in mac_ui set_text bzw. mac_type einsetzen – OSKAR trägt lokal den echten Wert ein.)" : ""
        return "\(display(url)):\n\(shown)\(text.count > 30_000 ? "\n… (gekürzt)" : "")\(note)"
    }

    // MARK: Auflisten

    private static func list(_ dir: URL) throws -> String {
        let keys: [URLResourceKey] = [.isDirectoryKey, .contentModificationDateKey, .fileSizeKey]
        let items = try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles])
        let sorted = items.sorted {
            let a = (try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            let b = (try? $1.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            return a > b
        }
        guard !sorted.isEmpty else { return "\(display(dir)) ist leer." }
        let lines = sorted.prefix(60).map { line(for: $0) }
        let more = sorted.count > 60 ? "\n… und \(sorted.count - 60) weitere (neueste zuerst)." : ""
        return "\(display(dir)) – \(sorted.count) Einträge, neueste zuerst:\n" + lines.joined(separator: "\n") + more
    }

    // MARK: Hilfen

    private static func format(_ urls: [URL], query: String, root: URL?) -> String {
        let head = root.map { "Treffer für „\(query)“ in \(display($0)):" } ?? ""
        return ([head].filter { !$0.isEmpty } + urls.map { line(for: $0) }).joined(separator: "\n")
            + "\n(Zum Zeigen: action reveal mit path; zum Öffnen: action open.)"
    }

    private static func line(for url: URL) -> String {
        let v = try? url.resourceValues(forKeys: [.isDirectoryKey, .contentModificationDateKey, .fileSizeKey])
        let f = DateFormatter(); f.locale = Locale(identifier: "de_DE"); f.dateFormat = "d.M.yy HH:mm"
        let date = v?.contentModificationDate.map { f.string(from: $0) } ?? ""
        let kind = v?.isDirectory == true ? "Ordner" : ByteCountFormatter.string(fromByteCount: Int64(v?.fileSize ?? 0), countStyle: .file)
        let ext = url.pathExtension.lowercased()
        let hint = ["txt", "md", "csv", "json", "conf", "ini", "env"].contains(ext) ? " · Text → mit read lesen"
            : ext == "ovpn" ? " · VPN-Profil → mit open + app importieren" : ""
        return "- \(display(url)) · \(kind) · \(date)\(hint)"
    }

    /// Ordnerangabe in Alltagssprache → URL („Downloads“, „Download-Ordner“, „Schreibtisch“, „~/Projekte“ …).
    static func root(_ folder: String?) throws -> URL {
        let home = FileManager.default.homeDirectoryForCurrentUser
        guard let raw = folder?.trimmingCharacters(in: .whitespaces), !raw.isEmpty else { return home }
        let f = norm(raw).replacingOccurrences(of: " ordner", with: "").replacingOccurrences(of: "ordner", with: "")
        let known: [(keys: [String], dir: String)] = [
            (["download", "downloads"], "Downloads"),
            (["dokument", "dokumente", "documents", "document"], "Documents"),
            (["schreibtisch", "desktop"], "Desktop"),
            (["bilder", "fotos", "pictures"], "Pictures"),
            (["musik", "music"], "Music"),
            (["filme", "videos", "movies"], "Movies"),
            (["home", "benutzer", "benutzerordner", "zuhause", ""], ""),
        ]
        for k in known where k.keys.contains(f.trimmingCharacters(in: .whitespaces)) {
            return k.dir.isEmpty ? home : home.appendingPathComponent(k.dir)
        }
        if f.contains("icloud") { return home.appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs") }
        if f.contains("programm") || f.contains("application") { return URL(fileURLWithPath: "/Applications") }
        let url = expand(raw)
        var dir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &dir), dir.boolValue else {
            throw err("Ordner „\(raw)“ nicht gefunden. Nimm z. B. downloads, dokumente, schreibtisch oder einen Pfad.")
        }
        return url
    }

    private static func expand(_ p: String) -> URL {
        URL(fileURLWithPath: (p as NSString).expandingTildeInPath)
    }

    private static func existing(_ path: String?) throws -> URL {
        guard let path, !path.isEmpty else { throw err("path fehlt – erst mit find suchen.") }
        let url = expand(path)
        guard FileManager.default.fileExists(atPath: url.path) else { throw err("„\(path)“ gibt es nicht.") }
        return url
    }

    private static func display(_ url: URL) -> String {
        url.path.replacingOccurrences(of: NSHomeDirectory(), with: "~")
    }

    nonisolated static func norm(_ s: String) -> String {
        s.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
            .replacingOccurrences(of: "-", with: " ").trimmingCharacters(in: .whitespaces)
    }

    private static func err(_ m: String) -> NSError { NSError(domain: "OSKAR", code: 7, userInfo: [NSLocalizedDescriptionKey: m]) }
}
#endif
