import Foundation
import Observation
#if os(macOS)
import AppKit
#endif

/// Zentrale Rückfrage vor destruktiven oder unumkehrbaren Aktionen.
/// Jedes Werkzeug läuft durch `ToolBox.run`, das vorher `Safety` fragt – egal welches Gehirn (Claude, KIT, lokal)
/// die Aktion auslöst. Das Modell kann die Rückfrage also nicht umgehen.
/// Mac: eigenes Systemfenster (sichtbar, auch wenn OSKAR gerade andere Apps bedient).
/// iPhone/iPad: Alert in der Hauptansicht (`RootView`).
@MainActor
@Observable
final class ConfirmGate {
    static let shared = ConfirmGate()

    /// Offene Frage (nur iOS – die Hauptansicht zeigt sie als Alert).
    private(set) var pending: String?
    /// Zusätzlich „Selbst ansehen“ anbieten (Browser).
    private(set) var offerBrowser = false
    private var continuation: CheckedContinuation<Bool, Never>?
    /// Letzte Rückfrage blieb unbeantwortet (statt ausdrücklich abgelehnt).
    private(set) var lastTimedOut = false

    /// Ohne Antwort gilt nach dieser Zeit: nicht erlaubt.
    private let timeout: Double = 90

    /// Fragt den Nutzer. Liefert nur bei ausdrücklichem „Erlauben“ true.
    func ask(_ question: String, offerBrowser: Bool = false) async -> Bool {
        SpotifyService.log("Rückfrage: \(question)")
        lastTimedOut = false
        #if os(macOS)
        return askMac(question, offerBrowser: offerBrowser)
        #else
        if continuation != nil { return false } // schon eine Frage offen → sicherheitshalber nein
        pending = question
        self.offerBrowser = offerBrowser
        return await withCheckedContinuation { c in
            continuation = c
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(timeout))
                if self.continuation != nil { self.lastTimedOut = true; self.answer(false) }
            }
        }
        #endif
    }

    func answer(_ ok: Bool) {
        pending = nil
        offerBrowser = false
        let c = continuation
        continuation = nil
        c?.resume(returning: ok)
    }

    #if os(macOS)
    private var showing = false

    private func askMac(_ question: String, offerBrowser: Bool) -> Bool {
        if showing { return false }
        showing = true
        defer { showing = false }
        // Die App, die OSKAR gerade bedient, danach wieder nach vorne holen –
        // sonst landen folgende Tastendrücke in OSKAR statt in der Ziel-App.
        let previous = NSWorkspace.shared.frontmostApplication

        let alert = NSAlert()
        alert.alertStyle = .warning
        let outward = question.range(of: #"(?i)senden|abschick|schickt|weiterleit|posten|teilen|veröffentlich|mail|empfänger:"#, options: .regularExpression) != nil
        alert.messageText = outward ? "Freigabe: OSKAR möchte etwas in deinem Namen verschicken"
                                    : "OSKAR möchte etwas tun, das sich nicht einfach rückgängig machen lässt"
        alert.informativeText = question + "\n\nOhne Antwort wird nach \(Int(timeout)) Sekunden abgelehnt."
        // „Nicht erlauben“ zuerst = Standardtaste (Return/Esc lehnen ab, nie versehentlich erlauben).
        let deny = alert.addButton(withTitle: outward ? "Nicht senden" : "Nicht erlauben")
        deny.keyEquivalent = "\r"
        let allow = alert.addButton(withTitle: outward ? "Senden" : "Erlauben")
        allow.keyEquivalent = ""
        if offerBrowser { alert.addButton(withTitle: "Selbst ansehen").keyEquivalent = "" }
        alert.window.level = .modalPanel
        // Auch über Apps im Vollbild (eigener Space) sichtbar – sonst erscheint die Frage unbemerkt in OSKARs Space.
        alert.window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

        NSApp.activate(ignoringOtherApps: true)
        NSSound(named: "Glass")?.play() // hörbar, falls man gerade nicht hinschaut (Sprachbedienung)
        NSApp.requestUserAttention(.criticalRequest)
        var timedOut = false
        let timer = Timer(timeInterval: timeout, repeats: false) { _ in timedOut = true; NSApp.abortModal() }
        RunLoop.main.add(timer, forMode: .modalPanel)
        let response = alert.runModal()
        timer.invalidate()

        if offerBrowser, response == .alertThirdButtonReturn { OskarBrowser.shared.showSheet = true }
        else if let previous, previous.processIdentifier != ProcessInfo.processInfo.processIdentifier {
            previous.activate()
        }
        let ok = response == .alertSecondButtonReturn
        lastTimedOut = timedOut
        SpotifyService.log("Rückfrage beantwortet: \(ok ? "erlaubt" : timedOut ? "keine Antwort" : "abgelehnt")")
        return ok
    }
    #endif
}
