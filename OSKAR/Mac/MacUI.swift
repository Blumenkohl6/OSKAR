#if os(macOS)
import AppKit
import ApplicationServices

/// Bedient beliebige Mac-Apps über die Bedienungshilfen-Schnittstelle (Accessibility):
/// liest die Bedienelemente des Fensters als nummerierte Liste – wie der Browser die Webseite –
/// und klickt bzw. füllt sie über ihre Nummer. Zuverlässiger und schneller als Pixel-Klicks
/// und braucht kein Bildverständnis, funktioniert also auch mit KIT.
@MainActor
enum MacUI {
    /// Elemente der letzten Beschreibung; Index = Nummer in der Liste.
    private static var refs: [AXUIElement] = []
    private static var refApp: pid_t = 0

    private static let maxElements = 350
    /// Web-/Electron-Apps verschachteln sehr tief (OpenVPN Connect: „Connect“ auf Ebene ~50). Die Anzahl begrenzt ohnehin maxElements.
    private static let maxDepth = 120

    // MARK: - Lesen

    /// Beschreibt das vorderste Fenster einer App (oder der vordersten fremden App) als nummerierte Liste.
    static func inspect(app name: String?) throws -> String {
        try requireAX()
        let app = try target(name)
        let axApp = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(axApp, 2)
        enableFullTree(axApp, pid: app.processIdentifier)

        refs = []; refApp = app.processIdentifier
        var lines: [String] = []
        // Nur echte Fenster: Manche Electron-Apps (Termius) melden ohne offenes Fenster sich selbst als „Fenster“.
        var windows: [AXUIElement] = ((attr(axApp, kAXWindowsAttribute) as [AXUIElement]?) ?? []).filter { isRealWindow($0) }
        if let focused: AXUIElement = attr(axApp, kAXFocusedWindowAttribute), isRealWindow(focused) {
            windows.removeAll { CFEqual($0, focused) }
            windows.insert(focused, at: 0)
        }
        // Mehr als zwei Fenster überfluten nur die Liste.
        for (i, w) in windows.prefix(2).enumerated() {
            let title: String = attr(w, kAXTitleAttribute) ?? ""
            lines.append(i == 0 ? "Fenster „\(title)“ (vorne):" : "Weiteres Fenster „\(title)“:")
            windowFrame = frame(of: w)
            walk(w, depth: 0, into: &lines)
        }
        // Offene Dialoge/Sheets auf App-Ebene (z. B. Sichern-Dialog) stecken bereits im Fenster.
        if windows.isEmpty {
            lines.append("(Kein offenes Fenster – die App läuft, aber ihr Fenster ist zu. Mit mac_apps open wieder öffnen; das ist KEIN Beleg für einen Zustand.)")
        }
        if refs.count >= maxElements { lines.append("… (Liste gekürzt)") }

        let header = "App: \(app.localizedName ?? "?")\(app.isActive ? "" : " (im Hintergrund)")"
        return ([header] + lines).joined(separator: "\n")
    }

    static func isRealWindow(_ w: AXUIElement) -> Bool {
        let role = string(w, kAXRoleAttribute) ?? ""
        return role == kAXWindowRole || role == "AXSheet" || role == "AXDialog"
    }

    /// Hat die App mindestens ein echtes Fenster?
    static func hasWindow(_ app: NSRunningApplication) -> Bool {
        let axApp = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(axApp, 2)
        return ((attr(axApp, kAXWindowsAttribute) as [AXUIElement]?) ?? []).contains { isRealWindow($0) }
    }

    /// Vollständiger Text eines Elements (z. B. Inhalt eines Textfelds oder einer Notiz).
    /// Kontextmenü (Rechtsklick) eines Elements öffnen. Die Einträge bekommen neue Nummern, die mit press gewählt werden.
    static func contextMenu(_ ref: Int) async throws -> String {
        let e = try element(ref)
        activateTargetApp()
        let pid = refApp
        guard AXUIElementPerformAction(e, kAXShowMenuAction as CFString) == .success else {
            throw err("Element \(ref) hat kein Kontextmenü.")
        }
        try await Task.sleep(for: .milliseconds(600))
        var items: [AXUIElement] = []
        func walk(_ x: AXUIElement, _ d: Int) {
            guard d < 30 else { return }
            if (string(x, kAXRoleAttribute) ?? "") == "AXMenuItem", !(string(x, kAXTitleAttribute) ?? "").trimmingCharacters(in: .whitespaces).isEmpty {
                items.append(x)
            }
            for k in (attr(x, kAXChildrenAttribute) as [AXUIElement]?) ?? [] { walk(k, d + 1) }
        }
        let app = AXUIElementCreateApplication(pid)
        for c in (attr(app, kAXChildrenAttribute) as [AXUIElement]?) ?? [] where (string(c, kAXRoleAttribute) ?? "") != "AXMenuBar" { walk(c, 0) }
        guard !items.isEmpty else { return "Kontextmenü geöffnet, aber keine Einträge lesbar. Mit Escape schließen." }
        refs = items; refApp = pid
        let lines = items.enumerated().map { "[\($0.offset + 1)] \(string($0.element, kAXTitleAttribute) ?? "")" }
        return "Kontextmenü (wähle mit press und der Nummer, Escape schließt):\n" + lines.joined(separator: "\n")
    }

    static func read(_ ref: Int) throws -> String {
        let e = try element(ref)
        let parts = [string(e, kAXTitleAttribute), string(e, kAXValueAttribute), string(e, kAXDescriptionAttribute)]
            .compactMap { $0 }.filter { !$0.isEmpty }
        if !parts.isEmpty { return String(parts.joined(separator: "\n").prefix(20000)) }
        // Container: Text aller Kinder einsammeln.
        var texts: [String] = []
        collectText(e, depth: 0, into: &texts)
        return texts.isEmpty ? "(Kein Text in Element \(ref).)" : String(texts.joined(separator: "\n").prefix(20000))
    }

    // MARK: - Handeln

    /// Drückt ein Element und prüft, ob sich danach etwas im Fenster ändert. Viele Web-/Electron-Apps melden
    /// AXPress als erfolgreich, tun aber nichts – dann wird zusätzlich echt geklickt.
    static func press(_ ref: Int, double: Bool = false) async throws -> String {
        let e = try element(ref)
        let before = fingerprint()
        if double {
            // Doppelklick öffnet bzw. verbindet in vielen Apps (Termius-Host, Finder-Datei, Listeneintrag)
            activateTargetApp()
            guard let c = center(of: e) else { throw err("Element \(ref) hat keine Position für einen Doppelklick.") }
            try MacControl.click(screenPoint: c, double: true)
            try await Task.sleep(for: .milliseconds(700))
            return fingerprint() != before ? "Element \(ref) doppelt angeklickt." : "Element \(ref) doppelt angeklickt, aber nichts hat sich geändert."
        }
        let first = try pressOnce(e, ref)
        try await Task.sleep(for: .milliseconds(450))
        if fingerprint() != before { return first }
        if let c = center(of: e) {
            try MacControl.click(screenPoint: c)
            try await Task.sleep(for: .milliseconds(450))
            if fingerprint() != before { return "Element \(ref) angeklickt." }
        }
        return "Element \(ref) ausgelöst, aber im Fenster hat sich nichts geändert. Vermutlich nicht klickbar – nimm ein anderes Element, return oder ein Tastenkürzel."
    }

    private static func pressOnce(_ e: AXUIElement, _ ref: Int) throws -> String {
        activateTargetApp()
        let actions: [String] = actionNames(e)
        if actions.contains(kAXPressAction), AXUIElementPerformAction(e, kAXPressAction as CFString) == .success {
            return "Element \(ref) gedrückt."
        }
        // Zeilen in Listen/Tabellen (z. B. Notizliste) werden ausgewählt statt gedrückt.
        if isSettable(e, kAXSelectedAttribute),
           AXUIElementSetAttributeValue(e, kAXSelectedAttribute as CFString, kCFBooleanTrue) == .success {
            return "Element \(ref) ausgewählt."
        }
        for a in [kAXConfirmAction, kAXPickAction, kAXShowMenuAction] where actions.contains(a) {
            if AXUIElementPerformAction(e, a as CFString) == .success { return "Element \(ref) ausgelöst." }
        }
        guard let center = center(of: e) else { throw err("Element \(ref) lässt sich nicht drücken.") }
        try MacControl.click(screenPoint: center)
        return "Auf Element \(ref) geklickt."
    }

    /// Setzt den Text eines Eingabefelds (ersetzt den Inhalt). Mit submit wird danach Enter gedrückt.
    static func setText(_ ref: Int, _ text: String, submit: Bool, secret: Bool = false) async throws -> String {
        let e = try element(ref)
        activateTargetApp()
        let isSecure = (string(e, kAXSubroleAttribute) ?? "") == "AXSecureTextField"
        AXUIElementSetAttributeValue(e, kAXFocusedAttribute as CFString, kCFBooleanTrue)
        var ok = false
        // Passwortfelder und Web-/Electron-Formulare übernehmen gesetzte Werte oft nur optisch – dort wie ein Mensch tippen.
        if !isSecure, isSettable(e, kAXValueAttribute) {
            ok = AXUIElementSetAttributeValue(e, kAXValueAttribute as CFString, text as CFString) == .success
            if ok, let now = string(e, kAXValueAttribute), now != text { ok = false }
        }
        var verified = ok
        if !ok {
            for attempt in 0..<2 {
                if let c = center(of: e) { try MacControl.click(screenPoint: c) }
                try await Task.sleep(for: .milliseconds(200))
                try MacControl.key("cmd+a")
                try MacControl.key("delete")
                try await MacControl.typeSlowly(text)
                try await Task.sleep(for: .milliseconds(200))
                // Nachprüfen: sichtbarer Text bzw. bei Passwortfeldern die Zeichenzahl
                if isSecure {
                    let count: Int? = attr(e, kAXNumberOfCharactersAttribute) ?? string(e, kAXValueAttribute)?.count
                    verified = count == nil || count == text.count
                } else {
                    let now = string(e, kAXValueAttribute)
                    verified = now == nil || now == text
                }
                if verified || attempt == 1 { break }
            }
        }
        if submit, verified {
            try await Task.sleep(for: .milliseconds(150))
            try MacControl.key("return")
        }
        let shown = secret || isSecure ? "Wert (verdeckt)" : "Text"
        guard verified else {
            return "Achtung: \(shown) in Element \(ref) kam nicht vollständig an (Feld enthält jetzt etwas anderes). Nicht abgeschickt. Feld prüfen und erneut versuchen."
        }
        return "\(shown) in Element \(ref) eingetragen und geprüft\(submit ? ", abgeschickt" : "")."
    }

    static func isSecureField(_ ref: Int) -> Bool {
        guard let e = try? element(ref) else { return false }
        return (string(e, kAXSubroleAttribute) ?? "") == "AXSecureTextField"
    }

    /// Name der App, deren Fenster zuletzt gelesen wurde (Ziel von press/set_text).
    static func targetAppName() -> String {
        NSRunningApplication(processIdentifier: refApp)?.localizedName ?? "die aktive App"
    }

    /// Wählt einen Menüpunkt aus der Menüleiste, z. B. "Ablage > Neue Notiz".
    /// Ohne Pfad (oder bei nur einem Menünamen) werden die verfügbaren Einträge gelistet.
    static func menu(app name: String?, path: String) async throws -> String {
        try requireAX()
        let app = try target(name)
        app.activate()
        try await Task.sleep(for: .milliseconds(200))
        let axApp = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(axApp, 2)
        guard let bar: AXUIElement = attr(axApp, kAXMenuBarAttribute) else { throw err("Keine Menüleiste gefunden.") }

        let wanted = path.split(whereSeparator: { $0 == ">" || $0 == "›" || $0 == "→" })
            .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        var current = bar
        var trail: [String] = []
        for (i, step) in wanted.enumerated() {
            let items = menuItems(of: current)
            guard let hit = items.first(where: { norm($0.title) == norm(step) })
                    ?? items.first(where: { norm($0.title).contains(norm(step)) }) else {
                let names = items.map(\.title).filter { !$0.isEmpty }
                throw err("Menüeintrag „\(step)“ nicht gefunden\(trail.isEmpty ? "" : " in \(trail.joined(separator: " > "))"). Vorhanden: \(names.joined(separator: ", "))")
            }
            trail.append(hit.title)
            let isLast = i == wanted.count - 1
            if isLast && (i > 0 || wanted.count > 1) {
                guard AXUIElementPerformAction(hit.element, kAXPressAction as CFString) == .success else {
                    throw err("„\(trail.joined(separator: " > "))“ ist gerade nicht verfügbar.")
                }
                return "Menü „\(trail.joined(separator: " > "))“ ausgewählt."
            }
            current = hit.element
        }
        // Nur auflisten (ganze Leiste oder ein Menü).
        let list = menuItems(of: current).map { item -> String in
            let sub = item.hasSubmenu ? " ›" : ""
            let off = item.enabled ? "" : " (inaktiv)"
            let sc = item.shortcut.isEmpty ? "" : "  [\(item.shortcut)]"
            return "- \(item.title)\(sub)\(off)\(sc)"
        }.filter { $0 != "- " }
        return (trail.isEmpty ? "Menüs von \(app.localizedName ?? "?"):" : "Einträge in „\(trail.joined(separator: " > "))“:")
            + "\n" + list.joined(separator: "\n")
    }

    /// Fokussiertes Eingabefeld der Ziel-App als Nummer (für set_text ohne ref).
    static func focusedRef(app name: String?) throws -> Int {
        try requireAX()
        let app = try target(name)
        let axApp = AXUIElementCreateApplication(app.processIdentifier)
        guard let focused: AXUIElement = attr(axApp, kAXFocusedUIElementAttribute) else {
            throw err("Kein Eingabefeld fokussiert – gib die Nummer (ref) des Felds aus der Fensterliste an.")
        }
        if refApp != app.processIdentifier { refs = []; refApp = app.processIdentifier }
        refs.append(focused)
        return refs.count
    }

    // MARK: - Sicherheitsprüfung

    /// Steht der Cursor in einem Suchfeld? Dann schickt Return nichts ab, sondern öffnet nur den Treffer.
    static func focusIsSearch(pid: pid_t) -> Bool {
        let axApp = AXUIElementCreateApplication(pid)
        guard let f: AXUIElement = attr(axApp, kAXFocusedUIElementAttribute) else { return false }
        let role = string(f, kAXRoleAttribute) ?? "", sub = string(f, kAXSubroleAttribute) ?? ""
        if role == "AXSearchField" || sub == "AXSearchField" { return true }
        guard ["AXTextField", "AXComboBox"].contains(role) else { return false }
        let words = ["AXPlaceholderValue", kAXDescriptionAttribute, kAXTitleAttribute, "AXIdentifier", kAXHelpAttribute]
            .compactMap { string(f, $0) }.joined(separator: " ").lowercased()
        return words.range(of: #"such|search|find|filter"#, options: .regularExpression) != nil
    }

    /// Was an einem Element steht und in welchem Dialog es sitzt – für die Rückfrage vor riskanten Klicks.
    struct SafetyInfo { let app: String; let label: String; let dialog: String }

    static func safetyInfo(ref: Int) -> SafetyInfo? {
        guard ref >= 1, ref <= refs.count else { return nil }
        return safetyInfo(refs[ref - 1], pid: refApp)
    }

    /// Element unter einem Bildschirmpunkt (für Pixel-Klicks aus Screenshots).
    static func safetyInfo(at point: CGPoint) -> SafetyInfo? {
        let system = AXUIElementCreateSystemWide()
        var hit: AXUIElement?
        guard AXUIElementCopyElementAtPosition(system, Float(point.x), Float(point.y), &hit) == .success, let hit else { return nil }
        var pid: pid_t = 0
        AXUIElementGetPid(hit, &pid)
        return safetyInfo(hit, pid: pid)
    }

    private static func safetyInfo(_ e: AXUIElement, pid: pid_t) -> SafetyInfo {
        let role = string(e, kAXRoleAttribute) ?? ""
        var label = describe(e, role: role, subrole: string(e, kAXSubroleAttribute) ?? "")
        if label.isEmpty { var t: [String] = []; collectText(e, depth: 0, into: &t, limit: 3); label = t.joined(separator: " ") }
        // Sitzt das Element in einem Dialog/Sheet? Dann dessen Text mitprüfen („Wirklich löschen?“ → „OK“).
        var dialog = ""
        var node: AXUIElement? = e
        for _ in 0..<12 {
            guard let n = node else { break }
            let r = string(n, kAXRoleAttribute) ?? "", sr = string(n, kAXSubroleAttribute) ?? ""
            if r == "AXSheet" || sr == "AXDialog" || sr == "AXSystemDialog" {
                var t: [String] = []; collectText(n, depth: 0, into: &t, limit: 8)
                dialog = clip(t.joined(separator: " "), 300)
                break
            }
            node = attr(n, kAXParentAttribute)
        }
        let app = NSRunningApplication(processIdentifier: pid)?.localizedName ?? "App"
        return SafetyInfo(app: app, label: clip(label, 120), dialog: dialog)
    }

    // MARK: - Baum durchlaufen

    private static let skipRoles: Set<String> = ["AXMenuBar", "AXScrollBar", "AXValueIndicator", "AXGrowArea"]
    private static let roleNames: [String: String] = [
        "AXButton": "Taste", "AXTextField": "Textfeld", "AXTextArea": "Textbereich", "AXSearchField": "Suchfeld",
        "AXStaticText": "Text", "AXCheckBox": "Häkchen", "AXRadioButton": "Option", "AXPopUpButton": "Auswahl",
        "AXMenuButton": "Menütaste", "AXLink": "Link", "AXRow": "Zeile", "AXCell": "Zelle", "AXTab": "Tab",
        "AXTabGroup": "Tabs", "AXComboBox": "Kombifeld", "AXSlider": "Regler", "AXDisclosureTriangle": "Aufklapper",
        "AXImage": "Bild", "AXHeading": "Überschrift", "AXOutline": "Liste", "AXTable": "Tabelle", "AXList": "Liste",
        "AXToolbar": "Werkzeugleiste", "AXSheet": "Dialog", "AXIncrementor": "Zähler", "AXColorWell": "Farbe",
        "AXSegmentedControl": "Segmente", "AXSwitch": "Schalter", "AXWebArea": "Webinhalt", "AXSplitGroup": "",
    ]
    /// Rollen, die eine Nummer bekommen (bedienbar oder lesenswert).
    private static let numbered: Set<String> = [
        "AXButton", "AXTextField", "AXTextArea", "AXSearchField", "AXCheckBox", "AXRadioButton", "AXPopUpButton",
        "AXMenuButton", "AXLink", "AXRow", "AXTab", "AXComboBox", "AXSlider", "AXDisclosureTriangle", "AXSwitch",
        "AXIncrementor", "AXColorWell", "AXCell", "AXStaticText", "AXHeading",
    ]

    private static func walk(_ e: AXUIElement, depth: Int, into lines: inout [String]) {
        guard depth < maxDepth, refs.count < maxElements else { return }
        let role = string(e, kAXRoleAttribute) ?? ""
        if skipRoles.contains(role) { return }
        // Ausgeblendete Bereiche (eingeklappte Seitenmenüs, Elemente außerhalb des Fensters) nicht listen –
        // sonst „sieht“ das Modell Menüs, die gar nicht da sind, und übersieht die echten Knöpfe.
        if depth > 0, let f = frame(of: e) {
            // Eingeklappt (1 px breit/hoch, z. B. zugeklapptes Seitenmenü) oder außerhalb des Fensters → unsichtbar
            if (f.width <= 2 || f.height <= 2) && role != "AXStaticText" { return }
            if let wf = windowFrame, f.width > 0, f.height > 0, !wf.insetBy(dx: -2, dy: -2).intersects(f) { return }
        }
        let subrole = string(e, kAXSubroleAttribute) ?? ""
        let children: [AXUIElement] = attr(e, kAXVisibleChildrenAttribute) ?? attr(e, kAXChildrenAttribute) ?? []

        if numbered.contains(role) || (role != "AXGroup" && actionNames(e).contains(kAXPressAction)) {
            let label = describe(e, role: role, subrole: subrole)
            // Reine Texte ohne Inhalt und Zellen, deren Text ohnehin als Kind kommt, überspringen.
            if !(label.isEmpty && (role == "AXStaticText" || role == "AXCell")) {
                refs.append(e)
                let indent = String(repeating: " ", count: min(depth, 12))
                let name = roleNames[role] ?? role.replacingOccurrences(of: "AX", with: "")
                lines.append("\(indent)[\(refs.count)] \(name)\(label.isEmpty ? "" : " \(label)")")
            }
            // Bei Textbereichen ist der Inhalt im Wert – Kinder (einzelne Zeilen) nicht noch einmal listen.
            if ["AXTextArea", "AXTextField", "AXSearchField", "AXStaticText", "AXComboBox"].contains(role) { return }
        }
        for c in children { walk(c, depth: depth + 1, into: &lines) }
    }

    private static func describe(_ e: AXUIElement, role: String, subrole: String) -> String {
        var bits: [String] = []
        let title = string(e, kAXTitleAttribute) ?? ""
        let desc = string(e, kAXDescriptionAttribute) ?? ""
        let help = string(e, kAXHelpAttribute) ?? ""
        let placeholder = string(e, kAXPlaceholderValueAttribute) ?? ""
        let name = [title, desc].first { !$0.isEmpty } ?? (help.isEmpty ? "" : help)
        if !name.isEmpty { bits.append("„\(clip(name, 80))“") }
        if !placeholder.isEmpty && name.isEmpty { bits.append("(Platzhalter „\(clip(placeholder, 60))“)") }

        var value: CFTypeRef?
        if AXUIElementCopyAttributeValue(e, kAXValueAttribute as CFString, &value) == .success, let value {
            if let s = value as? String, !s.isEmpty {
                let limit = role == "AXTextArea" ? 1500 : 200
                bits.append(role == "AXStaticText" && name.isEmpty ? clip(s, limit) : "= „\(clip(s, limit))“")
            } else if let n = value as? NSNumber, ["AXCheckBox", "AXRadioButton", "AXSwitch"].contains(role) {
                bits.append(n.boolValue ? "[an]" : "[aus]")
            } else if let n = value as? NSNumber, role == "AXSlider" {
                bits.append("= \(n)")
            }
        }
        if name.isEmpty, let window = ["AXCloseButton": "Fenster schließen", "AXMinimizeButton": "Fenster minimieren",
                                       "AXZoomButton": "Vollbild", "AXFullScreenButton": "Vollbild"][subrole] {
            bits.append("„\(window)“")
        } else if name.isEmpty, ["AXButton", "AXLink", "AXMenuButton", "AXPopUpButton"].contains(role) {
            // Web-/Electron-Knöpfe tragen ihre Beschriftung oft nur in Kind-Elementen.
            var texts: [String] = []
            collectText(e, depth: 0, into: &texts, limit: 3)
            if !texts.isEmpty { bits.append("„\(clip(texts.joined(separator: " "), 80))“") }
        }
        if role == "AXRow" || role == "AXCell" {
            // Zeilen tragen ihren Text in den Kindern – kurz zusammenfassen, damit die Zeile erkennbar ist.
            var texts: [String] = []
            collectText(e, depth: 0, into: &texts, limit: 4)
            if !texts.isEmpty { bits.append(clip(texts.joined(separator: " · "), 160)) }
            if (attr(e, kAXSelectedAttribute) as NSNumber?)?.boolValue == true { bits.append("(ausgewählt)") }
        }
        if let enabled: NSNumber = attr(e, kAXEnabledAttribute), !enabled.boolValue { bits.append("(inaktiv)") }
        if (attr(e, kAXFocusedAttribute) as NSNumber?)?.boolValue == true { bits.append("(fokussiert)") }
        return bits.joined(separator: " ")
    }

    private static func collectText(_ e: AXUIElement, depth: Int, into texts: inout [String], limit: Int = 400) {
        guard depth < maxDepth, texts.count < limit else { return }
        if let role = string(e, kAXRoleAttribute), ["AXStaticText", "AXTextArea", "AXTextField"].contains(role),
           let v = string(e, kAXValueAttribute)?.trimmingCharacters(in: .whitespacesAndNewlines), !v.isEmpty {
            texts.append(v); return
        }
        let children: [AXUIElement] = attr(e, kAXChildrenAttribute) ?? []
        for c in children { collectText(c, depth: depth + 1, into: &texts, limit: limit) }
    }

    private struct MenuItem { let element: AXUIElement; let title: String; let enabled: Bool; let hasSubmenu: Bool; let shortcut: String }

    private static func menuItems(of e: AXUIElement) -> [MenuItem] {
        var kids: [AXUIElement] = attr(e, kAXChildrenAttribute) ?? []
        // Menüleisteneintrag/Menüpunkt → dessen Menü → Einträge
        if kids.count == 1, string(kids[0], kAXRoleAttribute) == "AXMenu" { kids = attr(kids[0], kAXChildrenAttribute) ?? [] }
        return kids.map { k in
            let sub: [AXUIElement] = attr(k, kAXChildrenAttribute) ?? []
            let cmdChar = string(k, kAXMenuItemCmdCharAttribute) ?? ""
            let mods = (attr(k, kAXMenuItemCmdModifiersAttribute) as NSNumber?)?.intValue ?? 0
            var sc = ""
            if !cmdChar.isEmpty {
                // Bitmaske laut HIToolbox: 1 = Shift, 2 = Option, 4 = Control, 8 = ohne Cmd
                if mods & 4 != 0 { sc += "ctrl+" }
                if mods & 2 != 0 { sc += "alt+" }
                if mods & 1 != 0 { sc += "shift+" }
                if mods & 8 == 0 { sc += "cmd+" }
                sc += cmdChar.lowercased()
            }
            return MenuItem(element: k, title: string(k, kAXTitleAttribute) ?? "",
                            enabled: (attr(k, kAXEnabledAttribute) as NSNumber?)?.boolValue ?? true,
                            hasSubmenu: !sub.isEmpty && string(k, kAXRoleAttribute) != "AXMenuBarItem", shortcut: sc)
        }
    }

    // MARK: - Ziel-App

    /// Benannte laufende App oder – ohne Namen – das vorderste Fenster, das nicht OSKAR gehört.
    static func target(_ name: String?) throws -> NSRunningApplication {
        let apps = NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular }
        if let name, !name.trimmingCharacters(in: .whitespaces).isEmpty {
            let n = norm(name)
            if let hit = apps.first(where: { norm($0.localizedName ?? "") == n || norm($0.bundleIdentifier ?? "") == n })
                ?? apps.first(where: { norm($0.localizedName ?? "").contains(n) })
                ?? MacApps.aliasBundleID(name).flatMap({ id in apps.first { $0.bundleIdentifier == id } }) {
                return hit
            }
            throw err("„\(name)“ läuft nicht. Erst mit mac_apps öffnen.")
        }
        let own = ProcessInfo.processInfo.processIdentifier
        // Die aktive App zuerst – schwebende Fenster anderer Apps (z. B. OpenVPN Connect) liegen sonst „oben“ in der Liste.
        if let front = NSWorkspace.shared.frontmostApplication, front.processIdentifier != own, front.activationPolicy == .regular {
            return front
        }
        let info = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        for w in info where (w[kCGWindowLayer as String] as? Int) == 0 {
            guard let pid = w[kCGWindowOwnerPID as String] as? pid_t, pid != own,
                  let app = NSRunningApplication(processIdentifier: pid), app.activationPolicy == .regular else { continue }
            return app
        }
        if let front = NSWorkspace.shared.frontmostApplication, front.processIdentifier != own { return front }
        throw err("Keine andere App im Vordergrund.")
    }

    #if DEBUG
    static func dumpTree(app name: String) -> String {
        guard let app = try? target(name) else { return "keine App" }
        let axApp = AXUIElementCreateApplication(app.processIdentifier)
        enableFullTree(axApp, pid: app.processIdentifier)
        var out: [String] = []
        func rec(_ e: AXUIElement, _ d: Int) {
            guard d < 120, out.count < 2000 else { return }
            let role = string(e, kAXRoleAttribute) ?? "?", sub = string(e, kAXSubroleAttribute) ?? ""
            let t = [string(e, kAXTitleAttribute), string(e, kAXDescriptionAttribute), string(e, kAXValueAttribute)].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "/")
            let f = frame(of: e).map { "(\(Int($0.minX)),\(Int($0.minY)) \(Int($0.width))x\(Int($0.height)))" } ?? ""
            let hidden = (attr(e, "AXHidden") as NSNumber?)?.boolValue == true ? " HIDDEN" : ""
            let vis = (attr(e, kAXVisibleChildrenAttribute) as [AXUIElement]?)?.count
            let kids: [AXUIElement] = attr(e, kAXChildrenAttribute) ?? []
            out.append(String(repeating: " ", count: d) + "\(role) \(sub) „\(clip(t, 50))“ \(f)\(hidden) kids=\(kids.count) vis=\(vis.map(String.init) ?? "-")")
            for c in kids { rec(c, d + 1) }
        }
        for w in (attr(axApp, kAXWindowsAttribute) as [AXUIElement]?) ?? [] { rec(w, 0) }
        return out.joined(separator: "\n")
    }
    #endif

    private static var windowFrame: CGRect?
    private static var fullTreeEnabled: Set<pid_t> = []

    /// Electron- und Chromium-Apps (OpenVPN Connect, Slack, Teams, VS Code …) liefern ihre echte Oberfläche erst,
    /// wenn eine Hilfstechnologie danach fragt. Einmal pro App einschalten und kurz warten, bis der Baum da ist.
    private static func enableFullTree(_ axApp: AXUIElement, pid: pid_t) {
        guard !fullTreeEnabled.contains(pid) else { return }
        fullTreeEnabled.insert(pid)
        let manual = AXUIElementSetAttributeValue(axApp, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        if manual == .success { usleep(600_000) }
    }

    /// Grober Fingerabdruck des vordersten Fensters der Ziel-App (Texte + Anzahl), um Änderungen zu erkennen.
    private static func fingerprint() -> String {
        let axApp = AXUIElementCreateApplication(refApp)
        AXUIElementSetMessagingTimeout(axApp, 1)
        guard let w: AXUIElement = attr(axApp, kAXFocusedWindowAttribute) ?? (attr(axApp, kAXWindowsAttribute) as [AXUIElement]?)?.first
        else { return "" }
        var texts: [String] = []
        collectText(w, depth: 0, into: &texts, limit: 120)
        // Nur sichtbare Inhalte und Fenstertitel – ein bloßer Fokuswechsel ist keine Wirkung.
        let title: String = attr(w, kAXTitleAttribute) ?? ""
        let windows = (attr(axApp, kAXWindowsAttribute) as [AXUIElement]?)?.count ?? 0
        return title + "#\(windows)#" + texts.joined(separator: "|")
    }

    private static func frame(of e: AXUIElement) -> CGRect? {
        var pv: CFTypeRef?, sv: CFTypeRef?
        guard AXUIElementCopyAttributeValue(e, kAXPositionAttribute as CFString, &pv) == .success,
              AXUIElementCopyAttributeValue(e, kAXSizeAttribute as CFString, &sv) == .success,
              let pv, let sv, CFGetTypeID(pv) == AXValueGetTypeID(), CFGetTypeID(sv) == AXValueGetTypeID() else { return nil }
        var p = CGPoint.zero, s = CGSize.zero
        AXValueGetValue(pv as! AXValue, .cgPoint, &p)
        AXValueGetValue(sv as! AXValue, .cgSize, &s)
        return CGRect(origin: p, size: s)
    }

    private static func activateTargetApp() {
        NSRunningApplication(processIdentifier: refApp)?.activate()
    }

    // MARK: - AX-Helfer

    private static func element(_ ref: Int) throws -> AXUIElement {
        try requireAX()
        guard ref >= 1, ref <= refs.count else {
            throw err(refs.isEmpty
                ? "Noch keine Fensterliste – erst mac_ui inspect aufrufen."
                : "Element \(ref) gibt es nicht – gültig sind 1 bis \(refs.count) aus der letzten Fensterliste.")
        }
        return refs[ref - 1]
    }

    private static func attr<T>(_ e: AXUIElement, _ name: String) -> T? {
        var v: CFTypeRef?
        guard AXUIElementCopyAttributeValue(e, name as CFString, &v) == .success else { return nil }
        return v as? T
    }

    private static func string(_ e: AXUIElement, _ name: String) -> String? {
        var v: CFTypeRef?
        guard AXUIElementCopyAttributeValue(e, name as CFString, &v) == .success else { return nil }
        if let s = v as? String { return s }
        if let a = v as? NSAttributedString { return a.string }
        return nil
    }

    private static func actionNames(_ e: AXUIElement) -> [String] {
        var names: CFArray?
        guard AXUIElementCopyActionNames(e, &names) == .success else { return [] }
        return (names as? [String]) ?? []
    }

    private static func isSettable(_ e: AXUIElement, _ name: String) -> Bool {
        var settable: DarwinBoolean = false
        return AXUIElementIsAttributeSettable(e, name as CFString, &settable) == .success && settable.boolValue
    }

    /// Mittelpunkt in globalen Bildschirmkoordinaten (Ursprung oben links, wie CGEvent).
    private static func center(of e: AXUIElement) -> CGPoint? {
        var pv: CFTypeRef?, sv: CFTypeRef?
        guard AXUIElementCopyAttributeValue(e, kAXPositionAttribute as CFString, &pv) == .success,
              AXUIElementCopyAttributeValue(e, kAXSizeAttribute as CFString, &sv) == .success,
              let pv, let sv, CFGetTypeID(pv) == AXValueGetTypeID(), CFGetTypeID(sv) == AXValueGetTypeID() else { return nil }
        var p = CGPoint.zero, s = CGSize.zero
        AXValueGetValue(pv as! AXValue, .cgPoint, &p)
        AXValueGetValue(sv as! AXValue, .cgSize, &s)
        guard s.width > 0, s.height > 0 else { return nil }
        return CGPoint(x: p.x + s.width / 2, y: p.y + s.height / 2)
    }

    private static func requireAX() throws {
        guard MacControl.hasAccessibility else {
            MacControl.requestPermissions(force: false)
            throw err(MacControl.permissionHint)
        }
    }

    static func norm(_ s: String) -> String {
        s.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
            .replacingOccurrences(of: "…", with: "").replacingOccurrences(of: "...", with: "")
            .trimmingCharacters(in: .whitespaces)
    }

    private static func clip(_ s: String, _ n: Int) -> String {
        let flat = s.replacingOccurrences(of: "\n", with: " ⏎ ")
        return flat.count > n ? String(flat.prefix(n)) + " …" : flat
    }

    private static func err(_ m: String) -> NSError {
        NSError(domain: "OSKAR.MacUI", code: 1, userInfo: [NSLocalizedDescriptionKey: m])
    }
}
#endif
