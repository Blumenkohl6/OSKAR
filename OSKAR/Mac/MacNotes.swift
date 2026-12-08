#if os(macOS)
import Foundation

/// Apple Notizen per AppleScript: suchen, lesen, auflisten, anlegen, ergänzen.
/// Schneller und verlässlicher als die Oberfläche zu bedienen. Löschen gibt es bewusst nicht.
enum MacNotes {
    private static let sep = "\u{1F}"   // Feldtrenner (Unit Separator)
    private static let rowSep = "\u{1E}" // Zeilentrenner (Record Separator)

    static func run(action: String, query: String?, id: String?, title: String?, text: String?, folder: String?) async throws -> String {
        switch action {
        case "search":
            guard let q = query, !q.isEmpty else { throw err("Suchbegriff fehlt.") }
            let rows = try await list(whose: "(name contains \(lit(q)) or body contains \(lit(q)))", folder: folder, limit: 15)
            if !rows.isEmpty { return "Gefundene Notizen:\n" + rows }
            // Kein Treffer für den ganzen Begriff → einzelne Wörter (z. B. „JC Feedback“ findet „FB JC“).
            if let loose = try await looseSearch(q, folder: folder) { return loose }
            return "Keine Notiz enthält „\(q)“ – auch nicht einzelne Wörter davon. Mit action=list die neuesten Notizen ansehen."
        case "list":
            let rows = try await list(whose: nil, folder: folder, limit: 20)
            return rows.isEmpty ? "Keine Notizen gefunden." : "Notizen (zuletzt geändert zuerst):\n" + rows
        case "folders":
            let s = """
            tell application "Notes"
              set out to ""
              repeat with f in folders
                set out to out & (name of f) & " (" & (count of notes of f) & ")" & linefeed
              end repeat
              return out
            end tell
            """
            return "Ordner:\n" + (try await MacScript.appleScript(s))
        case "read":
            let ref = try noteRef(id: id, title: title ?? query)
            let s = findNoteHandler + """
            tell application "Notes"
              set n to \(ref)
              -- Den Ordner gibt Notes nicht für jede Notiz heraus (z. B. geteilte/iCloud-Notizen) → optional.
              set f to "?"
              try
                set f to name of container of n
              end try
              return (name of n) & "\(sep)" & f & "\(sep)" & ((modification date of n) as string) & "\(sep)" & (plaintext of n)
            end tell
            """
            let f = try await MacScript.appleScript(s).components(separatedBy: sep)
            guard f.count >= 4 else { throw err("Notiz nicht lesbar.") }
            let body = f[3...].joined(separator: sep)
            let clipped = body.count > 15000 ? String(body.prefix(15000)) + "\n… (gekürzt)" : body
            return "Notiz „\(f[0])“ (Ordner \(f[1]), geändert \(f[2])):\n\(clipped)"
        case "create":
            guard let body = text ?? title, !body.isEmpty else { throw err("Inhalt fehlt.") }
            let html = (title.map { "<h1>\(escapeHTML($0))</h1>" } ?? "") + toHTML(text ?? "")
            let place = folder.map { "folder \(lit($0)) of default account" } ?? "default folder of default account"
            let s = """
            tell application "Notes"
              set n to make new note at \(place) with properties {body:\(lit(html))}
              return id of n
            end tell
            """
            let newID = try await MacScript.appleScript(s)
            return "Notiz angelegt (id \(newID))."
        case "append":
            guard let add = text, !add.isEmpty else { throw err("Text zum Anhängen fehlt.") }
            let ref = try noteRef(id: id, title: title ?? query)
            let s = findNoteHandler + """
            tell application "Notes"
              set n to \(ref)
              set body of n to (body of n) & \(lit(toHTML(add)))
              return name of n
            end tell
            """
            return "An „\(try await MacScript.appleScript(s))“ angehängt."
        case "show":
            let ref = try noteRef(id: id, title: title ?? query)
            _ = try await MacScript.appleScript(findNoteHandler + "tell application \"Notes\"\n show \(ref)\n activate\nend tell")
            return "Notiz in Notizen geöffnet."
        default:
            throw err("Unbekannte Aktion „\(action)“. Erlaubt: search, list, folders, read, create, append, show.")
        }
    }

    /// Zeilen „Titel [Datum] id“ plus Textanfang; nach Änderungsdatum absteigend.
    /// Eigenschaften werden gesammelt abgefragt (eine Apple-Event-Runde statt einer pro Notiz) –
    /// sonst dauert das bei großen Bibliotheken ewig.
    private static func list(whose filter: String?, folder: String?, limit: Int) async throws -> String {
        let scope = folder.map { "every note of folder \(lit($0))" } ?? "every note"
        let source = filter.map { "(\(scope) whose \($0))" } ?? "(\(scope))"
        let s = """
        tell application "Notes"
          set ids to id of \(source)
          set nms to name of \(source)
          set ds to modification date of \(source)
        end tell
        set out to ""
        repeat with i from 1 to count of ids
          set out to out & (item i of ids) & "\(sep)" & (item i of nms) & "\(sep)" & ((item i of ds) as «class isot» as string) & "\(rowSep)"
        end repeat
        return out
        """
        let raw = try await MacScript.appleScript(s, timeout: 90)
        let top = raw.components(separatedBy: rowSep).compactMap { r -> (id: String, name: String, date: String)? in
            let f = r.components(separatedBy: sep)
            return f.count >= 3 ? (f[0], f[1], f[2]) : nil
        }.sorted { $0.date > $1.date }.prefix(limit)
        guard !top.isEmpty else { return "" }

        // Textanfang nur für die angezeigten Notizen holen.
        let snippetScript = """
        tell application "Notes"
          set out to ""
          repeat with theID in {\(top.map { lit($0.id) }.joined(separator: ", "))}
            set t to plaintext of note id theID
            if length of t > 160 then set t to text 1 thru 160 of t
            set out to out & t & "\(rowSep)"
          end repeat
          return out
        end tell
        """
        let snippets = (try? await MacScript.appleScript(snippetScript, timeout: 30))?.components(separatedBy: rowSep) ?? []
        return top.enumerated().map { i, n in
            let snip = i < snippets.count ? snippets[i].replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces) : ""
            return "- „\(n.name)“ [\(n.date.prefix(16).replacingOccurrences(of: "T", with: " "))] id=\(n.id)" + (snip.isEmpty ? "" : "\n  \(snip)")
        }.joined(separator: "\n")
    }

    private static func looseSearch(_ q: String, folder: String?) async throws -> String? {
        let words = q.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init).filter { $0.count >= 2 }
        guard words.count > 1 else { return nil }
        let filter = words.map { "name contains \(lit($0)) or body contains \(lit($0))" }.joined(separator: " or ")
        let rows = try await list(whose: "(\(filter))", folder: folder, limit: 10)
        return rows.isEmpty ? nil : "Kein exakter Treffer für „\(q)“. Notizen mit einzelnen Wörtern daraus – die passende per id lesen:\n" + rows
    }

    private static func noteRef(id: String?, title: String?) throws -> String {
        if let id, id.hasPrefix("x-coredata") { return "note id \(lit(id))" }
        // Kein echtes id-Format (kleine Modelle geben oft den Titel als id) → über den Titel suchen.
        let t = (title?.isEmpty == false ? title : id) ?? ""
        guard !t.isEmpty else { throw err("id oder Titel der Notiz fehlt – erst search.") }
        return "(my findNote(\(lit(t))))"
    }

    /// Exakter Titel zuerst (sonst erwischt „contains“ z. B. eine „(Kopie)“), dann Titel enthält, dann Inhalt enthält.
    static let findNoteHandler = """
    on findNote(t)
      tell application "Notes"
        set hits to (every note whose name is t)
        if (count of hits) = 0 then set hits to (every note whose name contains t)
        if (count of hits) = 0 then set hits to (every note whose body contains t)
        if (count of hits) = 0 then error "Keine Notiz „" & t & "“ gefunden – erst mit search die id holen." number 9001
        return item 1 of hits
      end tell
    end findNote

    """

    /// AppleScript-Stringliteral.
    private static func lit(_ s: String) -> String {
        "\"" + s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }

    private static func escapeHTML(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
    }

    private static func toHTML(_ s: String) -> String {
        s.components(separatedBy: "\n").map { $0.isEmpty ? "<div><br></div>" : "<div>\(escapeHTML($0))</div>" }.joined()
    }

    private static func err(_ m: String) -> NSError {
        NSError(domain: "OSKAR.Notes", code: 1, userInfo: [NSLocalizedDescriptionKey: m])
    }
}
#endif
