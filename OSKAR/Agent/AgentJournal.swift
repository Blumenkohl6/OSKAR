import Foundation

/// Protokoll aller Werkzeugaufrufe (Eingabe, Ergebnis, Dauer) – um misslungene Abläufe später nachvollziehen zu können.
/// Zugangsdaten stehen nur als ⟨geheim:N⟩ darin. macOS: ~/Library/Logs/OSKAR/agent.log, höchstens ca. 2 MB.
@MainActor
enum AgentJournal {
    static let url: URL = {
        #if os(macOS)
        let dir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/OSKAR")
        #else
        let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("Logs")
        #endif
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("agent.log")
    }()

    static func task(_ text: String) { write("\n=== \(stamp()) Anfrage: \(Secrets.mask(text))") }

    static func log(_ name: String, input: JSON, output: ToolOutput) {
        let inp = input.prettyString.replacingOccurrences(of: "\n", with: " ")
        let out = (output.content.string ?? output.content.prettyString).prefix(1500)
        write("\(stamp()) \(name) \(inp)\n    → \(output.isError ? "FEHLER: " : "")\(out.replacingOccurrences(of: "\n", with: "\n      "))")
        #if os(macOS)
        // In die Rewind-Zeitleiste (ohne das Nachschlagen in Rewind selbst)
        if name != "rewind", !output.isError { RewindRecorder.shared.noteAction(name, detail: Secrets.mask(inp)) }
        #endif
    }

    static func note(_ text: String) { write("\(stamp()) \(Secrets.mask(text).prefix(800))") }

    static func answer(_ text: String) { write("\(stamp()) Antwort: \(Secrets.mask(text).prefix(600))") }

    private static func stamp() -> String {
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd HH:mm:ss"; return f.string(from: Date())
    }

    private static func write(_ line: String) {
        let data = Data((line + "\n").utf8)
        if let size = try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int, size > 2_000_000 {
            let old = url.deletingPathExtension().appendingPathExtension("old.log")
            try? FileManager.default.removeItem(at: old)
            try? FileManager.default.moveItem(at: url, to: old)
        }
        if let h = try? FileHandle(forWritingTo: url) {
            h.seekToEndOfFile(); h.write(data); try? h.close()
        } else {
            try? data.write(to: url)
        }
    }
}
