#if os(macOS)
import AppKit

/// Apps finden, öffnen und auflisten – auch über deutsche Namen („Notizen“ → Notes.app).
@MainActor
enum MacApps {
    /// Deutsche/umgangssprachliche Namen, deren App-Datei anders heißt.
    private static let aliases: [String: String] = [
        "notizen": "com.apple.Notes", "notes": "com.apple.Notes",
        "erinnerungen": "com.apple.reminders", "kalender": "com.apple.iCal", "kontakte": "com.apple.AddressBook",
        "nachrichten": "com.apple.MobileSMS", "imessage": "com.apple.MobileSMS", "mail": "com.apple.mail",
        "fotos": "com.apple.Photos", "musik": "com.apple.Music", "karten": "com.apple.Maps",
        "systemeinstellungen": "com.apple.systempreferences", "einstellungen": "com.apple.systempreferences",
        "finder": "com.apple.finder", "vorschau": "com.apple.Preview", "textedit": "com.apple.TextEdit",
        "terminal": "com.apple.Terminal", "rechner": "com.apple.calculator", "taschenrechner": "com.apple.calculator",
        "kurzbefehle": "com.apple.shortcuts", "app store": "com.apple.AppStore", "bücher": "com.apple.iBooksX",
        "wo ist?": "com.apple.findmy", "wo ist": "com.apple.findmy", "home": "com.apple.Home",
        "aktivitätsanzeige": "com.apple.ActivityMonitor", "freeform": "com.apple.freeform",
        "iphone-synchronisierung": "com.apple.ScreenContinuity", "iphone mirroring": "com.apple.ScreenContinuity",
        "iphone-bildschirmsynchronisierung": "com.apple.ScreenContinuity", "iphone": "com.apple.ScreenContinuity",
        "word": "com.microsoft.Word", "excel": "com.microsoft.Excel", "powerpoint": "com.microsoft.Powerpoint",
        "outlook": "com.microsoft.Outlook", "teams": "com.microsoft.teams2", "chrome": "com.google.Chrome",
        "vs code": "com.microsoft.VSCode", "vscode": "com.microsoft.VSCode",
    ]

    static func aliasBundleID(_ name: String) -> String? { aliases[MacUI.norm(name).lowercased()] }

    private static let searchDirs = ["/Applications", "/System/Applications", "/System/Applications/Utilities",
                                     "/Applications/Utilities", NSHomeDirectory() + "/Applications"]

    /// Findet eine installierte App über Alias, Bundle-ID, Dateinamen oder angezeigten (lokalisierten) Namen.
    static func find(_ name: String) -> URL? {
        let ws = NSWorkspace.shared
        if let id = aliasBundleID(name), let url = ws.urlForApplication(withBundleIdentifier: id) { return url }
        if name.contains("."), let url = ws.urlForApplication(withBundleIdentifier: name) { return url }
        let wanted = MacUI.norm(name)
        var partial: URL?
        for dir in searchDirs {
            guard let items = try? FileManager.default.contentsOfDirectory(atPath: dir) else { continue }
            for item in items where item.hasSuffix(".app") {
                let path = dir + "/" + item
                let names = [String(item.dropLast(4)), FileManager.default.displayName(atPath: path)]
                    .map { MacUI.norm($0.replacingOccurrences(of: ".app", with: "")) }
                if names.contains(wanted) { return URL(fileURLWithPath: path) }
                if partial == nil, names.contains(where: { $0.contains(wanted) }) { partial = URL(fileURLWithPath: path) }
            }
        }
        return partial
    }

    static func open(_ name: String) async throws -> String {
        guard let url = find(name) else { throw err("App „\(name)“ nicht gefunden.") }
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        let app = try await NSWorkspace.shared.openApplication(at: url, configuration: config)
        app.activate()
        // Kurz warten, bis das Fenster steht – sonst findet mac_ui inspect noch nichts.
        for _ in 0..<15 where !app.isFinishedLaunching { try await Task.sleep(for: .milliseconds(200)) }
        try await Task.sleep(for: .milliseconds(400))
        // Läuft die App ohne Fenster (Fenster mit cmd+w geschlossen), ein Fenster zurückholen – wie ein Klick aufs Dock-Symbol.
        if AXIsProcessTrusted(), !MacUI.hasWindow(app), let id = app.bundleIdentifier {
            _ = NSAppleScript(source: "tell application id \"\(id)\" to reopen")?.executeAndReturnError(nil)
            for _ in 0..<10 where !MacUI.hasWindow(app) { try await Task.sleep(for: .milliseconds(300)) }
            if !MacUI.hasWindow(app) { try? MacControl.key("cmd+n"); try await Task.sleep(for: .milliseconds(800)) }
        }
        return "\(FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")) ist geöffnet und vorne."
    }

    static func running() -> String {
        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let apps = NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular && $0.bundleIdentifier != Bundle.main.bundleIdentifier }
            .map { ($0.localizedName ?? "?") + ($0.processIdentifier == front ? " (vorne)" : "") + ($0.isHidden ? " (ausgeblendet)" : "") }
        let target = (try? MacUI.target(nil))?.localizedName
        return "Laufende Apps: " + apps.joined(separator: ", ")
            + (target.map { "\nVorderste fremde App (Ziel von mac_ui ohne app): \($0)" } ?? "")
    }

    static func installed(matching filter: String?) -> String {
        var names = Set<String>()
        for dir in searchDirs {
            for item in (try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? [] where item.hasSuffix(".app") {
                names.insert(FileManager.default.displayName(atPath: dir + "/" + item).replacingOccurrences(of: ".app", with: ""))
            }
        }
        var list = names.sorted()
        if let f = filter, !f.isEmpty { list = list.filter { MacUI.norm($0).contains(MacUI.norm(f)) } }
        return list.isEmpty ? "Keine passende App installiert." : "Installiert: " + list.joined(separator: ", ")
    }

    static func activate(_ name: String) throws -> String {
        let app = try MacUI.target(name)
        app.unhide()
        app.activate()
        return "\(app.localizedName ?? name) ist vorne."
    }

    private static func err(_ m: String) -> NSError {
        NSError(domain: "OSKAR.MacApps", code: 1, userInfo: [NSLocalizedDescriptionKey: m])
    }
}

/// AppleScript und Kurzbefehle – laufen außerhalb des Hauptthreads, damit Schwarm und Stimme flüssig bleiben.
enum MacScript {
    static func appleScript(_ source: String, timeout: Double = 60) async throws -> String {
        let r = try await run("/usr/bin/osascript", ["-e", source], timeout: timeout)
        guard r.status == 0 else {
            let msg = r.err.trimmingCharacters(in: .whitespacesAndNewlines)
            if msg.contains("-1743") || msg.localizedCaseInsensitiveContains("not authorized") {
                throw err("OSKAR darf diese App noch nicht steuern: Systemeinstellungen → Datenschutz & Sicherheit → Automation → OSKAR freigeben.")
            }
            // „283:349: execution error: … (9001)“ → nur die eigentliche Meldung
            let clean = msg.replacingOccurrences(of: #"^\d+:\d+: execution error: "#, with: "", options: .regularExpression)
                .replacingOccurrences(of: #"\s*\(-?\d+\)$"#, with: "", options: .regularExpression)
            throw err(clean.isEmpty ? "AppleScript-Fehler." : clean)
        }
        let out = r.out.trimmingCharacters(in: .whitespacesAndNewlines)
        return out.isEmpty ? "OK" : out
    }

    static func listShortcuts() async throws -> String {
        let r = try await run("/usr/bin/shortcuts", ["list"], timeout: 20)
        let names = r.out.split(separator: "\n").map(String.init)
        return names.isEmpty ? "Keine Kurzbefehle vorhanden." : "Kurzbefehle: " + names.joined(separator: ", ")
    }

    static func runShortcut(_ name: String, input: String?) async throws -> String {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("oskar-shortcut-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let outURL = dir.appendingPathComponent("output.txt")
        var args = ["run", name, "--output-path", outURL.path, "--output-type", "public.plain-text"]
        if let input, !input.isEmpty {
            let inURL = dir.appendingPathComponent("input.txt")
            try input.write(to: inURL, atomically: true, encoding: .utf8)
            args += ["--input-path", inURL.path]
        }
        let r = try await run("/usr/bin/shortcuts", args, timeout: 120)
        guard r.status == 0 else { throw err("Kurzbefehl „\(name)“ fehlgeschlagen: \(r.err.trimmingCharacters(in: .whitespacesAndNewlines))") }
        let out = (try? String(contentsOf: outURL, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return out.isEmpty ? "Kurzbefehl „\(name)“ ausgeführt." : "Ergebnis von „\(name)“: \(String(out.prefix(15000)))"
    }

    private struct Result: Sendable { let status: Int32; let out: String; let err: String }

    private static func run(_ exe: String, _ args: [String], timeout: Double) async throws -> Result {
        try await withCheckedThrowingContinuation { cont in
            DispatchQueue.global(qos: .userInitiated).async {
                let p = Process()
                p.executableURL = URL(fileURLWithPath: exe)
                p.arguments = args
                let out = Pipe(), errPipe = Pipe()
                p.standardOutput = out; p.standardError = errPipe
                do { try p.run() } catch { cont.resume(throwing: error); return }
                let killer = DispatchWorkItem { if p.isRunning { p.terminate() } }
                DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: killer)
                // Erst lesen, dann warten – sonst blockiert ein voller Puffer den Prozess.
                let o = out.fileHandleForReading.readDataToEndOfFile()
                let e = errPipe.fileHandleForReading.readDataToEndOfFile()
                p.waitUntilExit()
                killer.cancel()
                let timedOut = p.terminationReason == .uncaughtSignal
                cont.resume(returning: Result(status: p.terminationStatus,
                                              out: String(decoding: o, as: UTF8.self),
                                              err: timedOut ? "Zeitüberschreitung nach \(Int(timeout)) s." : String(decoding: e, as: UTF8.self)))
            }
        }
    }

    private static func err(_ m: String) -> NSError {
        NSError(domain: "OSKAR.MacScript", code: 1, userInfo: [NSLocalizedDescriptionKey: m])
    }
}
#endif
