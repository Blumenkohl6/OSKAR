#if os(macOS)
import AppKit
import ScreenCaptureKit
import ApplicationServices

/// Steuert den Mac wie ein Nutzer: Bildschirm sehen, klicken, tippen, Apps öffnen.
/// Benötigt in den Systemeinstellungen → Datenschutz: "Bildschirmaufnahme" und "Bedienungshilfen".
@MainActor
enum MacControl {
    /// Breite, auf die Screenshots skaliert werden. Claude gibt Klick-Koordinaten in diesem Raster an.
    static let screenshotWidth: CGFloat = 1280
    private static var pointsPerPixel: CGFloat = 1

    static var hasAccessibility: Bool { AXIsProcessTrusted() }

    private static var promptedThisLaunch = false

    /// Fragt fehlende Berechtigungen an – automatisch höchstens einmal pro Programmstart,
    /// sonst öffnet jede Aktion erneut den Systemdialog. `force` (Taste in den Einstellungen) fragt immer.
    static func requestPermissions(force: Bool = true) {
        guard force || !promptedThisLaunch else { return }
        promptedThisLaunch = true
        if !AXIsProcessTrusted() {
            let opts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
            _ = AXIsProcessTrustedWithOptions(opts)
        }
        if !CGPreflightScreenCaptureAccess() { CGRequestScreenCaptureAccess() }
    }

    /// Hinweis, wenn die Berechtigung fehlt, obwohl der Schalter in den Systemeinstellungen an ist:
    /// Dann gehört der Eintrag zu einem älteren Build mit anderer Signatur.
    static let permissionHint = "OSKAR braucht die Berechtigung „Bedienungshilfen“ (Systemeinstellungen → Datenschutz & Sicherheit → Bedienungshilfen). Ist OSKAR dort schon eingeschaltet, gehört der Eintrag zu einem älteren Build: OSKAR mit „–“ entfernen, mit „+“ neu hinzufügen und OSKAR neu starten."

    /// Screenshot des Hauptbildschirms als JPEG-Base64.
    static func screenshot() async throws -> (base64: String, width: Int, height: Int) {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let display = content.displays.first else { throw err("Kein Bildschirm gefunden.") }
        let config = SCStreamConfiguration()
        let aspect = CGFloat(display.height) / CGFloat(display.width)
        config.width = Int(screenshotWidth)
        config.height = Int(screenshotWidth * aspect)
        config.showsCursor = true
        let ownApp = content.applications.filter { $0.bundleIdentifier == Bundle.main.bundleIdentifier }
        let filter = SCContentFilter(display: display, excludingApplications: ownApp, exceptingWindows: [])
        let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        pointsPerPixel = CGFloat(display.width) / CGFloat(config.width)

        let rep = NSBitmapImageRep(cgImage: image)
        guard let jpeg = rep.representation(using: .jpeg, properties: [.compressionFactor: 0.7]) else {
            throw err("Screenshot konnte nicht kodiert werden.")
        }
        return (jpeg.base64EncodedString(), config.width, config.height)
    }

    /// Screenshot-Pixel → globale Bildschirmpunkte.
    static func screenPoint(x: Double, y: Double) -> CGPoint { CGPoint(x: x * pointsPerPixel, y: y * pointsPerPixel) }

    static func click(x: Double, y: Double, double: Bool = false, right: Bool = false) throws {
        try click(screenPoint: CGPoint(x: x * pointsPerPixel, y: y * pointsPerPixel), double: double, right: right)
    }

    /// Klick an globalen Bildschirmkoordinaten (Punkte, Ursprung oben links).
    static func click(screenPoint p: CGPoint, double: Bool = false, right: Bool = false) throws {
        try requireAX()
        let down: CGEventType = right ? .rightMouseDown : .leftMouseDown
        let up: CGEventType = right ? .rightMouseUp : .leftMouseUp
        let button: CGMouseButton = right ? .right : .left
        CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: p, mouseButton: button)?.post(tap: .cghidEventTap)
        for n in 1...(double ? 2 : 1) {
            let d = CGEvent(mouseEventSource: nil, mouseType: down, mouseCursorPosition: p, mouseButton: button)
            let u = CGEvent(mouseEventSource: nil, mouseType: up, mouseCursorPosition: p, mouseButton: button)
            d?.setIntegerValueField(.mouseEventClickState, value: Int64(n))
            u?.setIntegerValueField(.mouseEventClickState, value: Int64(n))
            d?.post(tap: .cghidEventTap); u?.post(tap: .cghidEventTap)
        }
    }

    static func scroll(dy: Int) throws {
        try requireAX()
        CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 1, wheel1: Int32(-dy), wheel2: 0, wheel3: 0)?
            .post(tap: .cghidEventTap)
    }

    static func type(_ text: String) throws {
        try requireAX()
        for chunk in text.chunked(16) {
            let utf16 = Array(chunk.utf16)
            for down in [true, false] {
                let e = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: down)
                e?.keyboardSetUnicodeString(stringLength: utf16.count, unicodeString: utf16)
                e?.post(tap: .cghidEventTap)
            }
        }
    }

    /// Zeichen für Zeichen mit kurzer Pause tippen. Viele Apps (Electron, Web-Formulare, VPN-Clients) verschlucken
    /// sonst Zeichen, wenn mehrere in einem Tastendruck-Ereignis ankommen – aus „admin“ wurde so „min“.
    static func typeSlowly(_ text: String) async throws {
        try requireAX()
        for ch in text {
            let utf16 = Array(String(ch).utf16)
            for down in [true, false] {
                let e = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: down)
                e?.keyboardSetUnicodeString(stringLength: utf16.count, unicodeString: utf16)
                e?.post(tap: .cghidEventTap)
            }
            try await Task.sleep(for: .milliseconds(12))
        }
    }

    /// Tastenkombination, z. B. "cmd+space", "return", "cmd+shift+t".
    static func key(_ combo: String) throws {
        try requireAX()
        let parts = combo.lowercased().split(separator: "+").map(String.init)
        var flags: CGEventFlags = []
        var code: CGKeyCode?
        for p in parts {
            switch p {
            case "cmd", "command": flags.insert(.maskCommand)
            case "shift": flags.insert(.maskShift)
            case "alt", "option", "opt": flags.insert(.maskAlternate)
            case "ctrl", "control": flags.insert(.maskControl)
            default: code = keyCodes[p]
            }
        }
        guard let code else { throw err("Unbekannte Taste in „\(combo)“.") }
        for down in [true, false] {
            let e = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: down)
            e?.flags = flags
            e?.post(tap: .cghidEventTap)
        }
    }

    private static func requireAX() throws {
        guard hasAccessibility else {
            requestPermissions(force: false)
            throw err(permissionHint)
        }
    }

    private static func err(_ m: String) -> NSError {
        NSError(domain: "OSKAR.Mac", code: 1, userInfo: [NSLocalizedDescriptionKey: m])
    }

    private static let keyCodes: [String: CGKeyCode] = [
        "return": 36, "enter": 36, "tab": 48, "space": 49, "delete": 51, "backspace": 51, "escape": 53, "esc": 53,
        "left": 123, "right": 124, "down": 125, "up": 126, "pageup": 116, "pagedown": 121, "home": 115, "end": 119,
        "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7, "c": 8, "v": 9, "b": 11, "q": 12,
        "w": 13, "e": 14, "r": 15, "y": 16, "t": 17, "1": 18, "2": 19, "3": 20, "4": 21, "6": 22, "5": 23,
        "9": 25, "7": 26, "8": 28, "0": 29, "o": 31, "u": 32, "i": 34, "p": 35, "l": 37, "j": 38, "k": 40,
        "n": 45, "m": 46, ",": 43, ".": 47, "/": 44, "f1": 122, "f2": 120, "f3": 99, "f4": 118, "f5": 96,
    ]
}

private extension String {
    func chunked(_ size: Int) -> [String] {
        stride(from: 0, to: count, by: size).map {
            let s = index(startIndex, offsetBy: $0)
            let e = index(s, offsetBy: size, limitedBy: endIndex) ?? endIndex
            return String(self[s..<e])
        }
    }
}
#endif
