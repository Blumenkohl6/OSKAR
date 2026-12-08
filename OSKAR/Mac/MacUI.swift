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
    private static let maxDepth = 40

    // MARK: - Lesen

    /// Beschreibt das vorderste Fenster einer App (oder der vordersten fremden App) als nummerierte Liste.
    static func inspect(app name: String?) throws -> String {
        try requireAX()
        let app = try target(name)
        let axApp = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(axApp, 2)

        refs = []; refApp = app.processIdentifier
        var lines: [String] = []
        var windows: [AXUIElement] = attr(axApp, kAXWindowsAttribute) ?? []
        if let focused: AXUIElement = attr(axApp, kAXFocusedWindowAttribute) {
            windows.removeAll { CFEqual($0, focused) }
            windows.insert(focused, at: 0)
        }
        // Mehr als zwei Fenster überfluten nur die Liste.
        for (i, w) in windows.prefix(2).enumerated() {
            let title: String = attr(w, kAXTitleAttribute) ?? ""
            lines.append(i == 0 ? "Fenster „\(title)“ (vorne):" : "Weiteres Fenster „\(title)“:")
            walk(w, depth: 0, into: &lines)
        }
        // Offene Dialoge/Sheets auf App-Ebene (z. B. Sichern-Dialog) stecken bereits im Fenster.
        if windows.isEmpty { lines.append("(Kein offenes Fenster – ggf. über das Menü oder mac_apps open ein Fenster öffnen.)") }
        if refs.count >= maxElements { lines.append("… (Liste gekürzt)") }

        let header = "App: \(app.localizedName ?? "?")\(app.isActive ? "" : " (im Hintergrund)")"
        return ([header] + lines).joined(separator: "\n")
    }

    /// Vollständiger Text eines Elements (z. B. Inhalt eines Textfelds oder einer Notiz).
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

    static func press(_ ref: Int) throws -> String {
        let e = try element(ref)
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
    static func setText(_ ref: Int, _ text: String, submit: Bool) async throws -> String {
        let e = try element(ref)
        activateTargetApp()
        AXUIElementSetAttributeValue(e, kAXFocusedAttribute as CFString, kCFBooleanTrue)
        var ok = false
        if isSettable(e, kAXValueAttribute) {
            ok = AXUIElementSetAttributeValue(e, kAXValueAttribute as CFString, text as CFString) == .success
            // Manche Apps übernehmen den gesetzten Wert nicht – dann wie ein Mensch tippen.
            if ok, let now = string(e, kAXValueAttribute), now != text { ok = false }
        }
        if !ok {
            if let c = center(of: e) { try MacControl.click(screenPoint: c) }
            try await Task.sleep(for: .milliseconds(150))
            try MacControl.key("cmd+a")
            try MacControl.type(text)
        }
        if submit {
            try await Task.sleep(for: .milliseconds(150))
            try MacControl.key("return")
        }
        return "Text in Element \(ref) eingetragen\(submit ? " und abgeschickt" : "")."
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
        let info = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        for w in info where (w[kCGWindowLayer as String] as? Int) == 0 {
            guard let pid = w[kCGWindowOwnerPID as String] as? pid_t, pid != own,
                  let app = NSRunningApplication(processIdentifier: pid), app.activationPolicy == .regular else { continue }
            return app
        }
        if let front = NSWorkspace.shared.frontmostApplication, front.processIdentifier != own { return front }
        throw err("Keine andere App im Vordergrund.")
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
